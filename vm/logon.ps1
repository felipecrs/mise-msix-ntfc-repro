# Windows runs this from the shared folder at every logon (repro.sh registers it while installing Windows).
# Without mise-version in the folder, this is the install boot: power off. Otherwise run the repro, write
# results.md and exit-code back, and power off.
$share = '\\host.lan\Data'
if (-not (Test-Path "$share\mise-version")) {
    Set-Content "$share\provisioned" 'provisioned'
    Stop-Computer -Force
    exit
}

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest is slow with a progress bar
Start-Transcript "$share\logon.log" | Out-Null
$code = 1
try {
    $work = 'C:\repro'
    New-Item -ItemType Directory $work -Force | Out-Null
    Copy-Item "$share\measure.ps1", "$share\AppxManifest.xml" $work

    function Get-File([string] $Url, [string] $Path) {
        foreach ($attempt in 1..5) {
            try { Invoke-WebRequest $Url -OutFile $Path -UseBasicParsing; return } catch { Start-Sleep 10 }
        }
        throw "Could not download $Url"
    }

    # mise, from its GitHub release.
    $version = (Get-Content "$share\mise-version" -TotalCount 1).Trim().TrimStart('v')
    if ($version -eq 'latest') {
        $version = (Invoke-RestMethod https://api.github.com/repos/jdx/mise/releases/latest).tag_name.TrimStart('v')
    }
    Get-File "https://github.com/jdx/mise/releases/download/v$version/mise-v$version-windows-x64.zip" "$work\mise.zip"
    Expand-Archive "$work\mise.zip" "$work\mise" -Force
    $miseBin = (Get-ChildItem "$work\mise" -Recurse -Filter mise.exe | Select-Object -First 1).DirectoryName
    $env:PATH = "$miseBin;$env:PATH"

    # node and gh, into the default data dir (%LOCALAPPDATA%\mise) and into one outside AppData. Installing
    # creates the alias junctions (latest, lts, 24, ...) next to each version directory, and gh@latest puts
    # one of them on PATH.
    mise use --global node@lts gh@latest
    if ($LASTEXITCODE) { throw "mise use failed: $LASTEXITCODE" }
    mise reshim
    $env:MISE_DATA_DIR = 'C:\mise-data'
    mise install
    if ($LASTEXITCODE) { throw "mise install failed: $LASTEXITCODE" }
    mise reshim
    Remove-Item Env:MISE_DATA_DIR

    $measure = "-NoProfile -ExecutionPolicy Bypass -File $work\measure.ps1 -MiseBin $miseBin"
    function Wait-Measurement([string] $File) {
        $deadline = (Get-Date).AddMinutes(15)
        while (-not (Test-Path $File)) {
            if ((Get-Date) -gt $deadline) { throw "$File was not written in 15 minutes" }
            Start-Sleep 5
        }
    }

    # A minimal MSIX package, registered from its folder, which needs developer mode. Its two apps only start
    # measure.ps1, one with .NET and one with Node, which is how the Claude desktop app starts Claude Code.
    reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock /v AllowDevelopmentWithoutDevLicense /t REG_DWORD /d 1 /f | Out-Null
    $package = "$work\package"
    New-Item -ItemType Directory $package -Force | Out-Null
    Move-Item "$work\AppxManifest.xml" $package -Force
    Copy-Item (mise which node) "$package\node.exe"
    $nodeArgs = ($measure -split ' ') + '-Label', 'child of a packaged Node app', '-Out', "$work\node.md" | ConvertTo-Json -Compress
    Set-Content "$work\spawn.js" "require('child_process').spawn('powershell.exe', $nodeArgs, { stdio: 'ignore', windowsHide: true });"
    $launch = "$measure -Label ""child of a packaged .NET app"" -Out $work\app.md".Replace('"', '""')
    Add-Type -OutputAssembly "$package\app.exe" -OutputType WindowsApplication -TypeDefinition @"
public static class App {
    public static void Main() {
        var start = new System.Diagnostics.ProcessStartInfo("powershell.exe", @"$launch") { UseShellExecute = false, CreateNoWindow = true };
        System.Diagnostics.Process.Start(start).WaitForExit();
    }
}
"@
    Add-Type -AssemblyName System.Drawing
    $logo = [Drawing.Bitmap]::new(44, 44); $logo.Save("$package\logo.png"); $logo.Dispose()
    Add-AppxPackage -Register "$package\AppxManifest.xml"
    $family = (Get-AppxPackage MiseNtfcRepro).PackageFamilyName

    & powershell.exe ($measure -split ' ') -Label 'outside a package' -Out "$work\outside.md"
    # Started from the Start menu, like any packaged app.
    Start-Process "shell:AppsFolder\$family!App"
    Wait-Measurement "$work\app.md"
    Start-Process "shell:AppsFolder\$family!Node"
    Wait-Measurement "$work\node.md"
    # In the package itself. Without -PreventBreakaway, what measure.ps1 starts would leave the package.
    Invoke-CommandInDesktopPackage -PackageFamilyName $family -AppId App -PreventBreakaway -Command powershell.exe `
        -Args "$measure -Label ""in the package"" -Out $work\inside.md"
    Wait-Measurement "$work\inside.md"

    # One column for each place mise ran, in the order it ran.
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $parts = Get-ChildItem "$work\*.md" | Sort-Object LastWriteTime | Get-Content
    $rows = $parts | Where-Object { $_ -like '|*' } | ForEach-Object {
        $cell = $_.Trim('|').Split('|').Trim()
        [pscustomobject]@{ Place = $cell[0]; Dir = $cell[1]; Step = $cell[2]; Blocks = $cell[3] }
    }
    $places = $rows.Place | Select-Object -Unique
    $lines = @(
        "mise $(mise --version), $((Get-CimInstance Win32_OperatingSystem).Caption) $($os.DisplayVersion), build $($os.CurrentBuild).$($os.UBR)"
        ''
        ($parts | Where-Object { $_ -notlike '|*' })
        ''
        'NtFC blocks that each run left behind:'
        ''
        "| Data dir | Step | $($places -join ' | ') |"
        "|---|---|$('---:|' * $places.Count)"
        ($rows | Group-Object Dir, Step | ForEach-Object { "| $($_.Group[0].Dir) | $($_.Group[0].Step) | $($_.Group.Blocks -join ' | ') |" })
    )
    [IO.File]::WriteAllLines("$share\results.md", [string[]] $lines)  # UTF-8 without a BOM
    $code = 0
} catch {
    Write-Output "FAILED: $_"
    $_ | Out-String | Set-Content "$share\error.txt"
} finally {
    Stop-Transcript | Out-Null
    Set-Content "$share\exit-code.partial" $code
    Move-Item "$share\exit-code.partial" "$share\exit-code" -Force  # repro.sh waits for this name
    Stop-Computer -Force
}
