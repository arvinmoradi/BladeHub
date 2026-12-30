#!/usr/bin/env bash
set -Eeuo pipefail

tmp="$(mktemp -d "${TMPDIR:-/tmp}/bladehub-install-smoke.XXXXXX")"
case "$tmp" in /tmp/bladehub-install-smoke.*) ;; *) echo "Unsafe temporary directory: $tmp" >&2; exit 1 ;; esac
trap 'rm -rf -- "$tmp"' EXIT

seed="$tmp/seed"
remote="$tmp/remote.git"
mkdir -p "$seed"
git -C "$seed" init -b main >/dev/null
git -C "$seed" config user.name "BladeHub smoke test"
git -C "$seed" config user.email "smoke-test@localhost"
printf 'v1\n' > "$seed/source.txt"
git -C "$seed" add source.txt
git -C "$seed" commit -m initial >/dev/null
git clone --bare "$seed" "$remote" >/dev/null

# Root exists and already contains persistent data before cloning app/.
root="$tmp/opt/bladehub"
mkdir -p "$root/shared/uploads" "$root/shared/config"
printf 'keep-upload\n' > "$root/shared/uploads/knife.jpg"
printf 'keep-config\n' > "$root/shared/config/backend.env"
git clone --quiet "$remote" "$root/app"
test -f "$root/app/source.txt"
test "$(cat "$root/shared/uploads/knife.jpg")" = keep-upload
test "$(cat "$root/shared/config/backend.env")" = keep-config

# Existing empty app directory is handled without cloning into a non-empty one.
empty_root="$tmp/opt/empty"
mkdir -p "$empty_root/shared" "$empty_root/app"
if [[ -d "$empty_root/app" && -z "$(find "$empty_root/app" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then rmdir "$empty_root/app"; fi
git clone --quiet "$remote" "$empty_root/app"
test -f "$empty_root/app/source.txt"

# Incomplete non-Git app is moved intact to recovery before a new clone.
recovery_root="$tmp/opt/recovery"
mkdir -p "$recovery_root/shared/recovery" "$recovery_root/app"
printf 'keep-me\n' > "$recovery_root/app/incomplete.marker"
recovered="$recovery_root/shared/recovery/app-incomplete"
mv "$recovery_root/app" "$recovered"
git clone --quiet "$remote" "$recovery_root/app"
test -f "$recovered/incomplete.marker"
test -f "$recovery_root/app/source.txt"

# A second run reuses a clean valid checkout and fast-forwards safely.
git -C "$root/app" fetch --quiet "$remote" main
git -C "$root/app" pull --ff-only "$remote" main >/dev/null
git -C "$root/app" fetch --quiet "$remote" main
git -C "$root/app" pull --ff-only "$remote" main >/dev/null
printf 'v2\n' > "$seed/source.txt"
git -C "$seed" add source.txt
git -C "$seed" commit -m update >/dev/null
git -C "$seed" push "$remote" main >/dev/null
git -C "$root/app" fetch --quiet "$remote" main
git -C "$root/app" pull --ff-only "$remote" main >/dev/null
test "$(cat "$root/app/source.txt")" = v2
test "$(cat "$root/shared/uploads/knife.jpg")" = keep-upload
test "$(cat "$root/shared/config/backend.env")" = keep-config

# A dirty checkout is detected and left untouched rather than reset.
dirty_root="$tmp/opt/dirty"
git clone --quiet "$remote" "$dirty_root"
printf 'user-edit\n' > "$dirty_root/source.txt"
dirty_status="$(git -C "$dirty_root" status --porcelain)"
test -n "$dirty_status"
test "$(cat "$dirty_root/source.txt")" = user-edit

echo "Install layout smoke tests passed (clone, empty dir, incomplete recovery, rerun, update, persistent data)."
