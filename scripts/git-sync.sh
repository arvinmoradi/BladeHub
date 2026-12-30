#!/usr/bin/env bash

bladehub_git_sync_fail() {
  printf 'BladeHub Git sync: %s\n' "$*" >&2
  return 1
}

bladehub_install_staged_checkout() {
  local root_dir="$1" app_dir="$2" repo_url="$3" config_file="$4"
  local stamp stage recovery clone_output
  stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  stage="$root_dir/.app-stage-$stamp"
  recovery="$root_dir/data/recovery/app-checkout-$stamp"

  if [[ -e "$stage" ]]; then
    bladehub_git_sync_fail "staging path already exists: $stage"
    return 1
  fi
  if ! clone_output="$(git clone --depth 1 --branch main "$repo_url" "$stage" 2>&1)"; then
    printf 'BladeHub Git sync: could not stage official main from %s. Existing checkout was not moved.\n%s\n' "$repo_url" "$clone_output" >&2
    return 1
  fi

  if [[ -e "$app_dir" || -L "$app_dir" ]]; then
    if [[ -L "$app_dir" ]]; then
      bladehub_git_sync_fail "refusing to replace symbolic-link application path: $app_dir"
      return 1
    fi
    if [[ -f "$app_dir/.env" && ! -e "$config_file" ]]; then
      if ! cp -p -- "$app_dir/.env" "$config_file"; then
        bladehub_git_sync_fail "could not preserve the existing app .env at $config_file; checkout was not moved"
        return 1
      fi
      chmod 0600 "$config_file" || {
        bladehub_git_sync_fail "copied configuration to $config_file but could not secure its permissions; checkout was not moved"
        return 1
      }
    fi
    if [[ -L "$root_dir/data/recovery" ]]; then
      bladehub_git_sync_fail "recovery path is a symbolic link: $root_dir/data/recovery"
      return 1
    fi
    if ! mkdir -p "$root_dir/data/recovery"; then
      bladehub_git_sync_fail "could not create recovery directory; checkout was not moved"
      return 1
    fi
    chmod 0700 "$root_dir/data/recovery" 2>/dev/null || true
    if [[ -e "$recovery" ]]; then
      bladehub_git_sync_fail "recovery destination already exists: $recovery"
      return 1
    fi
    if ! mv -- "$app_dir" "$recovery"; then
      bladehub_git_sync_fail "could not preserve existing checkout at $recovery; no checkout replacement was attempted"
      return 1
    fi
    if ! mv -- "$stage" "$app_dir"; then
      if mv -- "$recovery" "$app_dir"; then
        bladehub_git_sync_fail "could not install staged checkout; restored existing checkout. Staged files remain at $stage"
      else
        bladehub_git_sync_fail "could not install staged checkout or restore existing checkout. Existing files remain at $recovery and staged files at $stage"
      fi
      return 1
    fi
    printf 'BladeHub Git sync: installed official main and preserved the previous application tree at %s\n' "$recovery"
  else
    if ! mv -- "$stage" "$app_dir"; then
      bladehub_git_sync_fail "could not install staged checkout at $app_dir; staged files remain at $stage"
      return 1
    fi
    printf 'BladeHub Git sync: installed official main at %s\n' "$app_dir"
  fi
}

bladehub_sync_checkout() {
  local root_dir="$1" app_dir="$2" repo_url="$3" config_file="$4"
  local branch head status origin_url shallow=false remote_ref fetch_output merge_output reason
  remote_ref='refs/remotes/bladehub-official/main'

  if [[ -L "$app_dir" ]]; then
    bladehub_git_sync_fail "application path is a symbolic link: $app_dir"
    return 1
  fi

  if [[ -d "$app_dir/.git" ]] && git -C "$app_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    branch="$(git -C "$app_dir" branch --show-current 2>/dev/null || true)"
    head="$(git -C "$app_dir" rev-parse --verify HEAD 2>/dev/null || true)"
    origin_url="$(git -C "$app_dir" remote get-url origin 2>/dev/null || echo '(no origin remote)')"
    status="$(git -C "$app_dir" status --porcelain=v1 --untracked-files=all 2>&1)" || {
      bladehub_git_sync_fail "could not inspect existing checkout at $app_dir: $status"
      return 1
    }

    if [[ "$branch" == main && -n "$head" && -z "$status" ]]; then
      shallow="$(git -C "$app_dir" rev-parse --is-shallow-repository 2>/dev/null || echo false)"
      if [[ "$shallow" == true ]]; then
        if ! fetch_output="$(git -C "$app_dir" fetch --no-tags --unshallow "$repo_url" "+refs/heads/main:$remote_ref" 2>&1)"; then
          printf 'BladeHub Git sync: could not establish ancestry from the shallow checkout; will stage a fresh official clone.\n%s\n' "$fetch_output" >&2
          reason='shallow history could not be expanded; ancestry is unknown'
          shallow=unknown
        fi
      fi
      if [[ "$shallow" != unknown ]] && ! fetch_output="$(git -C "$app_dir" fetch --no-tags "$repo_url" "+refs/heads/main:$remote_ref" 2>&1)"; then
        printf 'BladeHub Git sync: fetch of official main failed. Existing checkout remains in place.\nOrigin: %s\n%s\n' "$origin_url" "$fetch_output" >&2
        return 1
      fi

      if [[ "$shallow" == unknown ]]; then
        printf 'BladeHub Git sync: %s; staging official main before preserving the existing tree.\nCurrent commit: %s\nConfigured origin: %s\n' "$reason" "${head:-unknown}" "$origin_url"
      else
        head="$(git -C "$app_dir" rev-parse --verify HEAD 2>/dev/null || true)"
        if [[ "$head" == "$(git -C "$app_dir" rev-parse --verify "$remote_ref" 2>/dev/null || true)" ]]; then
          echo "BladeHub Git sync: checkout already matches official main ($head)."
          return 0
        fi
        if git -C "$app_dir" merge-base --is-ancestor HEAD "$remote_ref" >/dev/null 2>&1; then
          if merge_output="$(git -C "$app_dir" merge --ff-only "$remote_ref" 2>&1)"; then
            printf 'BladeHub Git sync: fast-forwarded main to official commit %s\n' "$(git -C "$app_dir" rev-parse --short HEAD)"
            return 0
          fi
          printf 'BladeHub Git sync: safe fast-forward failed; existing checkout remains in place.\n%s\n' "$merge_output" >&2
          return 1
        fi
        reason='official main no longer descends from the local commit (history was rewritten or diverged)'
      fi
    else
      if [[ -n "$status" ]]; then
        printf 'BladeHub Git sync: local changes or untracked files were found and will be preserved in recovery.\n%s\n' "$status" >&2
        reason='existing checkout has local or untracked changes'
      elif [[ "$branch" != main ]]; then
        reason="existing checkout is on branch '${branch:-detached HEAD}'"
      else
        reason='existing Git metadata or HEAD could not be validated'
      fi
    fi
    if [[ "$shallow" != unknown ]]; then
      printf 'BladeHub Git sync: %s; staging official main before preserving the existing tree.\nCurrent commit: %s\nConfigured origin: %s\n' "$reason" "${head:-unknown}" "$origin_url"
    fi
  elif [[ -e "$app_dir" ]]; then
    reason='existing application directory is incomplete or is not a valid Git repository'
    printf 'BladeHub Git sync: %s; preserving it before installing official main.\n' "$reason" >&2
  else
    echo 'BladeHub Git sync: no existing checkout; staging a fresh official main clone.'
  fi

  bladehub_install_staged_checkout "$root_dir" "$app_dir" "$repo_url" "$config_file"
}
