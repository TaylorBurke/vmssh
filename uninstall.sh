#!/usr/bin/env bash
# Remove what install.sh created. Keys, host entries, VM changes and the audit
# log are kept unless --purge is given.
set -euo pipefail

purge=0 force=0
for arg in "$@"; do
  case "$arg" in
    --purge) purge=1 ;;
    --force) force=1 ;;
    *) echo "usage: uninstall.sh [--purge [--force]]" >&2; exit 2 ;;
  esac
done

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="$HOME/.local/bin/vmssh"
cfg="$HOME/.ssh/config"
include_line='Include ~/.ssh/vmssh/hosts/*.conf'
marker='# added by vmssh install.sh (uninstall.sh removes these two lines)'
# The directories install.sh and vmssh use by default. VMSSH_SSH_DIR and
# VMSSH_STATE_DIR are ignored here on purpose: purge deletes these two
# fixed paths only, and passes them to vmssh so both act on the same ones.
state="${XDG_STATE_HOME:-$HOME/.local/state}/vmssh"
own_dir="$HOME/.ssh/vmssh"

if (( purge )); then
  # Undo per-VM changes first (port forwards, passt switches, keys, host entries).
  # If any VM could not be undone, stop: its state and XML backups are the
  # only record of what to restore.
  if ! VMSSH_SSH_DIR="$own_dir" VMSSH_STATE_DIR="$state" "$repo/bin/vmssh" remove --all; then
    if (( force )); then
      echo "warning: some VM changes were not undone (see above); --force: purging anyway" >&2
    else
      echo "uninstall: vmssh remove --all failed for some VMs (see above); nothing" >&2
      echo "           else was removed. Fix those, or re-run without --purge, or with" >&2
      echo "           --purge --force to delete the state and backups anyway." >&2
      exit 1
    fi
  fi
fi

if [[ -L "$target" && "$(readlink "$target")" == "$repo/bin/vmssh" ]]; then
  rm "$target"
  echo "removed  $target"
fi

[[ -L "$cfg" ]] && cfg="$(readlink -f "$cfg")"
if [[ -f "$cfg" ]] && grep -qxF "$marker" "$cfg"; then
  tmp="$(mktemp "$(dirname "$cfg")/.config.vmssh.XXXXXX")"
  # Drop only what install.sh wrote: the marker, the Include line right after
  # it, and the blank separator after that pair. A user's own Include stays.
  awk -v m="$marker" -v inc="$include_line" '
    pending { pending = 0; if ($0 == inc) { skip = 1; next } print held }
    skip    { skip = 0; if ($0 == "") next }
    $0 == m { pending = 1; held = $0; next }
            { print }
    END     { if (pending) print held }' "$cfg" > "$tmp"
  chmod --reference="$cfg" "$tmp"
  mv "$tmp" "$cfg"
  echo "removed  Include line from $cfg"
fi

if (( purge )); then
  for d in "$own_dir" "$state"; do
    [[ "$(basename "$d")" == vmssh ]] || { echo "uninstall: refusing to delete $d" >&2; exit 1; }
    rm -rf "$d"
  done
  echo "purged   $own_dir and $state"
else
  echo "kept     $own_dir (keys, host entries) and $state (state, XML backups, audit.log)"
  echo "         VM port forwards stay; use 'vmssh remove --all' first or --purge to undo them"
fi
