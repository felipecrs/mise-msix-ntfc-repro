# Counts the NtFC kernel pool blocks that mise commands leave behind, from wherever this runs.
# logon.ps1 runs it outside any package, and in two ways inside one.
param(
    [string] $Label,
    [string] $MiseBin,
    [string] $Out,
    [int] $Runs = 10,
    # Only print this process's package and whether it is in a job.
    [switch] $Identity
)

Add-Type -Namespace Repro -Name Native -MemberDefinition @'
[DllImport("ntdll.dll")] public static extern int NtQuerySystemInformation(int c, System.IntPtr b, int l, out int r);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern int GetCurrentPackageFullName(ref uint len, System.Text.StringBuilder name);
[DllImport("kernel32.dll")] public static extern bool IsProcessInJob(System.IntPtr process, System.IntPtr job, out bool result);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern System.IntPtr CreateFileW(string name, uint access, uint share, System.IntPtr sa, uint disposition, uint flags, System.IntPtr template);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);
'@

if ($Identity) {
    $sb = [Text.StringBuilder]::new(256); $len = [uint32]256
    $package = if ([Repro.Native]::GetCurrentPackageFullName([ref]$len, $sb) -eq 0) { "package $($sb.ToString())" } else { 'no package identity' }
    $inJob = $false; [void][Repro.Native]::IsProcessInJob([Diagnostics.Process]::GetCurrentProcess().Handle, [IntPtr]::Zero, [ref]$inJob)
    "$package, $(if ($inJob) { 'in a job' } else { 'in no job' })"
    exit
}

$buf = [Runtime.InteropServices.Marshal]::AllocHGlobal(2MB)
# Outstanding NtFC nonpaged blocks (allocations minus frees), the counters poolmon shows.
function Get-NtFC {
    $r = 0; [void][Repro.Native]::NtQuerySystemInformation(22, $buf, 2MB, [ref]$r)  # SystemPoolTagInformation
    $n = [Runtime.InteropServices.Marshal]::ReadInt32($buf, 0)
    for ($i = 0; $i -lt $n; $i++) {
        $o = 8 + $i * 40  # x64 SYSTEM_POOLTAG
        if ([Runtime.InteropServices.Marshal]::ReadInt32($buf, $o) -eq 0x4346744E) {  # 'NtFC'
            $allocs = [long][Runtime.InteropServices.Marshal]::ReadInt32($buf, $o + 24) -band 0xFFFFFFFFL
            $frees = [long][Runtime.InteropServices.Marshal]::ReadInt32($buf, $o + 28) -band 0xFFFFFFFFL
            return $allocs - $frees
        }
    }
    return 0
}

$env:PATH = "$MiseBin;$env:PATH"  # mise's shims run the first mise on PATH
$env:MISE_AUTO_INSTALL = '0'
Set-Location $HOME  # only the global config, where logon.ps1 put the tools

$dataDirs = [ordered]@{
    '`%LOCALAPPDATA%\mise` (default)' = "$env:LOCALAPPDATA\mise"
    '`C:\mise-data`'                  = 'C:\mise-data'
}
$steps = [ordered]@{
    'idle, 1 s'                         = { Start-Sleep 1 }
    'open the `node\lts` junction'      = { $h = [Repro.Native]::CreateFileW("$env:MISE_DATA_DIR\installs\node\lts", 0x80, 7, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero); [void][Repro.Native]::CloseHandle($h) }
    '`mise hook-env -s pwsh`'           = { mise hook-env -s pwsh 2>$null | Out-Null }
    '`mise bin-paths`'                  = { mise bin-paths 2>$null | Out-Null }
    '`node --version` through the shim' = { & "$env:MISE_DATA_DIR\shims\node.exe" --version 2>$null | Out-Null }
}

$rows = foreach ($dir in $dataDirs.Keys) {
    $env:MISE_DATA_DIR = $dataDirs[$dir]
    foreach ($step in $steps.Keys) {
        & $steps[$step]  # warm up
        $before = Get-NtFC
        foreach ($i in 1..$Runs) { & $steps[$step] }
        $after = Get-NtFC
        "| $Label | $dir | $step | $((($after - $before) / $Runs).ToString('0.#', [cultureinfo]::InvariantCulture)) |"
    }
}

$env:MISE_DATA_DIR = $dataDirs[0]
$binPaths = mise bin-paths 2>$null
# Identity is per process, so ask one that this process starts, as mise is.
$child = powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Identity
$paths = ($binPaths | ForEach-Object { '`' + $_ + '`' }) -join ', '
@("- $Label`: mise has $child. ``mise bin-paths``: $paths") + $rows | Set-Content -Path "$Out.partial" -Encoding utf8
Move-Item "$Out.partial" $Out -Force  # written whole, so logon.ps1 never reads half of it
