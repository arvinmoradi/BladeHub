#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../scripts/git-sync.sh"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

new_remote() {
  local name="$1" seed="$TMP_ROOT/$1-seed" remote="$TMP_ROOT/$1.git"
  git init -q --bare "$remote"
  git init -q -b main "$seed"
  git -C "$seed" config user.name 'BladeHub test'
  git -C "$seed" config user.email 'bladehub-test@example.invalid'
  printf 'official v1\n' >"$seed/release.txt"
  git -C "$seed" add release.txt
  git -C "$seed" commit -qm 'initial official release'
  git -C "$seed" remote add origin "$remote"
  git -C "$seed" push -q -u origin main
  printf '%s\n%s\n' "$seed" "$remote"
}

assert() { "$@" || { echo "FAILED: $*" >&2; exit 1; }; }

# Fresh installation.
mapfile -t pair < <(new_remote fresh)
seed="${pair[0]}"; remote="${pair[1]}"; root="$TMP_ROOT/fresh-root"
mkdir -p "$root/data/backups"
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
assert test -f "$root/app/release.txt"
fresh_head="$(git -C "$root/app" rev-parse HEAD)"
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
assert test "$(git -C "$root/app" rev-parse HEAD)" = "$fresh_head"
echo 'PASS: fresh installation'

# Existing valid history fast-forwards cleanly.
mapfile -t pair < <(new_remote fast-forward)
seed="${pair[0]}"; remote="${pair[1]}"; root="$TMP_ROOT/ff-root"
mkdir -p "$root/data/backups"
git clone -q --depth 1 --branch main "$remote" "$root/app"
printf 'official v2\n' >"$seed/release.txt"
git -C "$seed" add release.txt; git -C "$seed" commit -qm 'second official release'; git -C "$seed" push -q origin main
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
assert grep -q 'official v2' "$root/app/release.txt"
echo 'PASS: existing valid history fast-forward'

# Force-pushed unrelated main; old tree and persistent data survive.
mapfile -t pair < <(new_remote rewritten)
seed="${pair[0]}"; remote="${pair[1]}"; root="$TMP_ROOT/rewrite-root"
mkdir -p "$root/data/uploads" "$root/data/backups"
printf 'persistent upload\n' >"$root/data/uploads/keep.bin"
printf 'APP_SECRET=keep-this\n' >"$root/.env"
git clone -q --depth 1 --branch main "$remote" "$root/app"
old_commit="$(git -C "$root/app" rev-parse HEAD)"
rewritten="$TMP_ROOT/forced-main"
git init -q -b main "$rewritten"
git -C "$rewritten" config user.name 'BladeHub test'
git -C "$rewritten" config user.email 'bladehub-test@example.invalid'
printf 'official rewritten\n' >"$rewritten/release.txt"
git -C "$rewritten" add release.txt; git -C "$rewritten" commit -qm 'rewritten unrelated official root'
git -C "$rewritten" remote add origin "$remote"
git -C "$rewritten" push -q --force origin main
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
assert grep -q 'official rewritten' "$root/app/release.txt"
recovered="$(find "$root/data/recovery" -mindepth 1 -maxdepth 1 -type d -name 'app-checkout-*' -print -quit)"
assert test -n "$recovered"
assert test "$(git -C "$recovered" rev-parse HEAD)" = "$old_commit"
assert grep -q 'APP_SECRET=keep-this' "$root/.env"
assert grep -q 'persistent upload' "$root/data/uploads/keep.bin"
echo 'PASS: unrelated force-push preserves prior checkout and persistent data'

# Dirty tracked and untracked files are preserved as a recovery checkout.
mapfile -t pair < <(new_remote dirty)
seed="${pair[0]}"; remote="${pair[1]}"; root="$TMP_ROOT/dirty-root"
mkdir -p "$root/data/backups"
git clone -q --depth 1 --branch main "$remote" "$root/app"
printf 'user edit\n' >>"$root/app/release.txt"
printf 'private local note\n' >"$root/app/local-note.txt"
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
recovered="$(find "$root/data/recovery" -mindepth 1 -maxdepth 1 -type d -name 'app-checkout-*' -print -quit)"
assert test -n "$recovered"
assert grep -q 'user edit' "$recovered/release.txt"
assert grep -q 'private local note' "$recovered/local-note.txt"
if grep -q 'user edit' "$root/app/release.txt"; then
  echo 'FAILED: local edit leaked into deployed official checkout' >&2
  exit 1
fi
echo 'PASS: local tracked and untracked changes preserved'

# Interrupted non-repository install; app .env is carried to root config.
mapfile -t pair < <(new_remote partial)
seed="${pair[0]}"; remote="${pair[1]}"; root="$TMP_ROOT/partial-root"
mkdir -p "$root/app" "$root/data/backups"
printf 'APP_SECRET=partial-secret\n' >"$root/app/.env"
printf 'partial payload\n' >"$root/app/partial.txt"
bladehub_sync_checkout "$root" "$root/app" "$remote" "$root/.env"
assert grep -q 'APP_SECRET=partial-secret' "$root/.env"
if [[ "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* && "$(uname -s)" != CYGWIN* ]]; then
  assert test "$(stat -c '%a' "$root/.env")" = 600
fi
assert grep -q 'partial payload' "$root/data/recovery"/app-checkout-*/partial.txt
assert test -f "$root/app/release.txt"
echo 'PASS: interrupted install preserved and configuration migrated'

echo 'All Git synchronization smoke tests passed.'
