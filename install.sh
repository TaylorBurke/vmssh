#!/usr/bin/env bash
# Install vmssh for the current user. Safe to re-run; never overwrites config.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bin_dir="$HOME/.local/bin"
ssh_dir="$HOME/.ssh"
own_dir="$ssh_dir/vmssh"
include_line='Include ~/.ssh/vmssh/hosts/*.conf'
marker='# added by vmssh install.sh (uninstall.sh removes these two lines)'

for cmd in virsh python3 ssh ssh-keygen; do
  command -v "$cmd" >/dev/null || { echo "install: $cmd not found" >&2; exit 1; }
done
for opt in virt-customize wl-paste; do
  command -v "$opt" >/dev/null || echo "note: $opt not found; the related vmssh feature will not work"
done

# 1. command
mkdir -p "$bin_dir"
target="$bin_dir/vmssh"
if [[ -e "$target" && ! -L "$target" ]]; then
  echo "install: $target exists and is not our symlink; leaving it alone" >&2
  exit 1
fi
ln -sfn "$repo/bin/vmssh" "$target"
echo "linked   $target -> $repo/bin/vmssh"

# 2. the tool's own ssh directory
mkdir -p "$own_dir/hosts"
chmod 700 "$ssh_dir" "$own_dir" "$own_dir/hosts"
echo "ready    $own_dir (keys, known_hosts, host entries)"

# 3. one Include line at the top of ~/.ssh/config
cfg="$ssh_dir/config"
# A symlinked config (stow, chezmoi, home-manager) is edited at its target,
# so the link stays a link.
[[ -L "$cfg" ]] && cfg="$(readlink -f "$cfg")"
if [[ -f "$cfg" ]] && grep -qxF "$include_line" "$cfg"; then
  echo "ok       $cfg already includes vmssh hosts"
else
  tmp="$(mktemp "$(dirname "$cfg")/.config.vmssh.XXXXXX")"
  { printf '%s\n%s\n' "$marker" "$include_line"
    [[ -f "$cfg" ]] && { echo; cat "$cfg"; }
  } > "$tmp"
  if [[ -f "$cfg" ]]; then
    cp -p "$cfg" "$ssh_dir/config.vmssh-backup"
    chmod --reference="$cfg" "$tmp"
    echo "backup   $ssh_dir/config.vmssh-backup"
  else
    chmod 600 "$tmp"
  fi
  mv "$tmp" "$cfg"
  echo "added    Include line at the top of $cfg"
fi

case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) echo "note: $bin_dir is not on your PATH" ;;
esac
echo "Done. Try: vmssh status"
