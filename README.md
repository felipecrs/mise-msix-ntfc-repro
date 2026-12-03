# mise MSIX NtFC repro

Reproduces [jdx/mise#16387](https://github.com/jdx/mise/issues/16387) in a throwaway Windows 11 VM.

mise leaks kernel memory on Windows when it runs under an MSIX app package's file-system virtualization. Every command that goes through the alias junctions under `%LOCALAPPDATA%\mise\installs` (`latest`, `lts`, `24`, ...) leaves nonpaged pool blocks tagged `NtFC` behind, and only a reboot frees them. The same mise data outside `%LOCALAPPDATA%` leaks nothing.

The process doesn't need package identity to leak. When a packaged Node or Electron app starts a shell with `child_process.spawn`, `GetCurrentPackageFullName` in that shell reports no package, yet the shell sits in a job and leaks as much as a process inside the package. The Claude desktop app starts Claude Code that way, so a day of agent work there can pin gigabytes of commit memory.

## Run it

You need Linux or WSL2 with Docker and KVM (`/dev/kvm`).

```sh
git clone https://github.com/felipecrs/mise-msix-ntfc-repro
cd mise-msix-ntfc-repro
./repro.sh
```

The first run installs Windows 11 into `~/.cache/mise-msix-ntfc-repro`, which takes 10 to 30 minutes and about 7 GB. Later runs boot a throwaway snapshot of that install and take under 10 minutes. The results print at the end, and you can watch the VM at <http://localhost:8006>.

To test another mise release, set `MISE_VERSION` (the default is `latest`):

```sh
MISE_VERSION=2026.12.0 ./repro.sh
```

Without Linux, fork this repository and run the `repro` workflow from the Actions tab. It runs the same script on a GitHub-hosted runner, installing Windows every time, and writes the results to the job summary in about 20 minutes.

## What it does

[`repro.sh`](repro.sh) boots Windows 11 with [dockur/windows](https://github.com/dockur/windows), which runs [`vm/logon.ps1`](vm/logon.ps1) at logon. That script installs mise with `node@lts` and `gh@latest` twice, into the default data dir and into `C:\mise-data`. Then it registers a minimal MSIX package ([`vm/AppxManifest.xml`](vm/AppxManifest.xml)) from a folder, which needs developer mode, and runs [`vm/measure.ps1`](vm/measure.ps1) in four places:

| Place | Started by | Package identity | In a job |
|---|---|---|---|
| outside a package | `logon.ps1` | no | no |
| child of a packaged .NET app | the package's `app.exe`, with `Process.Start` | no | no |
| child of a packaged Node app | the package's `node.exe`, with `child_process.spawn` | no | yes |
| in the package | `Invoke-CommandInDesktopPackage -PreventBreakaway` | yes | yes |

The packaged apps start from the Start menu, like any other app. The last two columns describe the processes `measure.ps1` starts, which is where mise runs.

`measure.ps1` reads the `NtFC` pool counters (the ones `poolmon` shows) through `NtQuerySystemInformation`, runs each step 10 times, and reports how many blocks each run left behind.

## Results

A run on 2026-12-03, in WSL2 on Windows 11. [GitHub Actions](https://github.com/felipecrs/mise-msix-ntfc-repro/actions/runs/47042927160) got the same numbers from a fresh install.

mise 2026.12.1 windows-x64 (2026-12-02), Microsoft Windows 11 Enterprise LTSC Evaluation 24H2, build 26100.1742

- outside a package: mise has no package identity, in no job. `mise bin-paths`: `C:\Users\Docker\AppData\Local\mise\installs\gh\latest\bin`, `C:\Users\Docker\AppData\Local\mise\installs\node\26.14.0`
- child of a packaged .NET app: mise has no package identity, in no job. `mise bin-paths`: `C:\Users\Docker\AppData\Local\mise\installs\gh\latest\bin`, `C:\Users\Docker\AppData\Local\mise\installs\node\26.14.0`
- child of a packaged Node app: mise has no package identity, in a job. `mise bin-paths`: `C:\Users\Docker\AppData\Local\mise\installs\gh\latest\bin`, `C:\Users\Docker\AppData\Local\mise\installs\node\26.14.0`
- in the package: mise has package MiseNtfcRepro_1.0.0.0_x64__2s85vkcbx9ck4, in a job. `mise bin-paths`: `C:\Users\Docker\AppData\Local\mise\installs\gh\latest\bin`, `C:\Users\Docker\AppData\Local\mise\installs\node\26.14.0`

NtFC blocks that each run left behind:

| Data dir | Step | outside a package | child of a packaged .NET app | child of a packaged Node app | in the package |
|---|---|---:|---:|---:|---:|
| `%LOCALAPPDATA%\mise` (default) | idle, 1 s | 0 | 0 | 0 | 0 |
| `%LOCALAPPDATA%\mise` (default) | open the `node\lts` junction | 0 | 0 | 1 | 1 |
| `%LOCALAPPDATA%\mise` (default) | `mise hook-env -s pwsh` | 0 | 0 | 89 | 89 |
| `%LOCALAPPDATA%\mise` (default) | `mise bin-paths` | 0 | 0 | 78 | 78 |
| `%LOCALAPPDATA%\mise` (default) | `node --version` through the shim | 0 | 0 | 114 | 114 |
| `C:\mise-data` | idle, 1 s | 0 | 0 | 0 | 0 |
| `C:\mise-data` | open the `node\lts` junction | 0 | 0 | 0 | 0 |
| `C:\mise-data` | `mise hook-env -s pwsh` | 0 | 0 | 0 | 0 |
| `C:\mise-data` | `mise bin-paths` | 0 | 0 | 0 | 0 |
| `C:\mise-data` | `node --version` through the shim | 0 | 0 | 0 | 0 |
