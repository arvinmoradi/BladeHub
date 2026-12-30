#!/usr/bin/env bash
set -Eeuo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source <(sed -n -e '/^fail(){.*}$/p' -e '/^disk_space_check() {/,/^}/p' "$repo_root/install.sh")

test_root="$(mktemp -d "${TMPDIR:-/tmp}/bladehub-disk-space.XXXXXX")"
mock_install_path="$test_root/path with spaces/bladehub"

df() {
  [[ "$1" == -Pk && "$2" == -- && "$3" == "$test_root" ]] || return 2
  case "${DF_SCENARIO:-}" in
    sda) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/sda1 40000000 10000000 25700000 29%% /opt\n' ;;
    vda) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/vda1 40000000 10000000 25700000 29%% /opt\n' ;;
    nvme) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/nvme0n1p1 40000000 10000000 25700000 29%% /opt\n' ;;
    lvm) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/mapper/ubuntu--vg-ubuntu--lv 40000000 10000000 25700000 29%% /\n' ;;
    insufficient) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/vda1 40000000 39000000 1048576 98%% /opt\n' ;;
    invalid) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/vda1 40000000 39000000 unavailable 98%% /opt\n' ;;
    empty) : ;;
    *) return 2 ;;
  esac
}

for scenario in sda vda nvme lvm; do
  output="$(DF_SCENARIO="$scenario" disk_space_check "$mock_install_path")"
  grep -Fq 'Disk space check: PASSED' <<<"$output"
  grep -Fq "Installation path: $mock_install_path" <<<"$output"
  grep -Fq 'Available space: 24.5 GiB' <<<"$output"
  case "$scenario" in
    sda) grep -Fq 'Filesystem: /dev/sda1' <<<"$output" ;;
    vda) grep -Fq 'Filesystem: /dev/vda1' <<<"$output" ;;
    nvme) grep -Fq 'Filesystem: /dev/nvme0n1p1' <<<"$output" ;;
    lvm) grep -Fq 'Filesystem: /dev/mapper/ubuntu--vg-ubuntu--lv' <<<"$output" ;;
  esac
done

if output="$(DF_SCENARIO=insufficient disk_space_check "$mock_install_path" 2>&1)"; then
  echo 'Insufficient-space scenario unexpectedly passed.' >&2; exit 1
fi
grep -Fq '1.0 GiB available; 5 GiB required' <<<"$output"

for scenario in invalid empty; do
  if output="$(DF_SCENARIO="$scenario" disk_space_check "$mock_install_path" 2>&1)"; then
    echo "Invalid df scenario '$scenario' unexpectedly passed." >&2; exit 1
  fi
  grep -Fq 'Could not parse numeric available disk space' <<<"$output"
done

rmdir -- "$test_root"
echo 'Disk-space detection smoke checks passed.'
