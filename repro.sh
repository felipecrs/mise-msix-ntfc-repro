#!/usr/bin/env bash
# Reproduces https://github.com/jdx/mise/issues/16387 in a Windows 11 VM run by dockur/windows.
# Needs Docker and KVM (/dev/kvm). The first run installs Windows into $REPRO_CACHE, which takes 10 to
# 30 minutes; later runs boot a throwaway snapshot of it. Prints results.md to stdout at the end.
#
#   MISE_VERSION=2026.12.0 ./repro.sh   # a mise release, or "latest" (the default)
set -euo pipefail

image='docker.io/dockurr/windows:6.06@sha256:16fd7c39a3e48bb946d29c59dc6015942e5b900a1fa5d7e5552053bfc48ee2ea'
name=mise-msix-ntfc-repro
cache="${REPRO_CACHE:-$HOME/.cache/mise-msix-ntfc-repro}"
storage="$cache/storage"
shared="$cache/shared"
here="$(cd "$(dirname "$0")" && pwd)"

boot() {
  docker rm --force "$name" >/dev/null 2>&1 || true
  # Every boot must pass the same VERSION, or dockur moves the image aside and installs again.
  docker run --detach --name "$name" \
    --env VERSION=11l --env RAM_SIZE=4G --env CPU_CORES=4 --env DISK_SIZE=32G \
    --publish "127.0.0.1:${PORT:-8006}:8006" \
    --device /dev/kvm --device /dev/net/tun --cap-add NET_ADMIN \
    --volume "$storage:/storage" --volume "$shared:/shared" \
    --stop-timeout 120 "$@" "$image" >/dev/null
}

running() { [ "$(docker inspect --format '{{.State.Running}}' "$name" 2>/dev/null)" = true ]; }

# Waits for the VM to write $1 to the shared folder, for at most $2 seconds.
wait_for() {
  local deadline=$((SECONDS + $2))
  until [ -e "$shared/$1" ]; do
    if ! running; then
      docker logs --tail 30 "$name" >&2 || true
      echo "The VM stopped before writing $1." >&2
      exit 1
    fi
    if [ "$SECONDS" -gt "$deadline" ]; then
      echo "Timed out waiting for the VM to write $1. Look at http://localhost:${PORT:-8006}" >&2
      exit 1
    fi
    sleep 5
  done
}

wait_stopped() { while running; do sleep 5; done; }

mkdir -p "$storage"
rm -rf "$shared"
mkdir -p "$shared"
cp "$here"/vm/* "$shared"/
# The VM's Samba server reads and writes the folder as another user.
chmod -R a+rwX "$shared"

if [ ! -e "$storage/repro-image-ready" ]; then
  echo "Installing Windows 11 into $storage, which takes 10 to 30 minutes. Watch it at http://localhost:${PORT:-8006}" >&2
  # dockur runs COMMAND at the end of setup: it makes Windows run logon.ps1 from the shared folder at every logon.
  boot --env 'COMMAND=reg add HKLM\Software\Microsoft\Windows\CurrentVersion\Run /v MiseNtfcRepro /t REG_SZ /f /d "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command while (-not (Test-Path \\host.lan\Data\logon.ps1)) { Start-Sleep 2 }; & \\host.lan\Data\logon.ps1"'
  wait_for provisioned 5400
  wait_stopped
  rm "$shared/provisioned"
  touch "$storage/repro-image-ready"
fi

echo "${MISE_VERSION:-latest}" >"$shared/mise-version"
chmod a+rw "$shared/mise-version"
echo "Running the repro in a snapshot of the VM. Watch it at http://localhost:${PORT:-8006}" >&2
# -snapshot discards everything the VM writes to its disk, so every run starts from a clean install.
boot --env ARGUMENTS=-snapshot
wait_for exit-code 3600
wait_stopped
docker rm --force "$name" >/dev/null
if [ "$(tr -d '\r\n' <"$shared/exit-code")" != 0 ]; then
  cat "$shared/error.txt" >&2 || true
  echo "The repro failed. Its log is $shared/logon.log" >&2
  exit 1
fi
cat "$shared/results.md"
