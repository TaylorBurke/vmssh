#!/usr/bin/env bash
# Offline tests: unit tests plus install/uninstall in a fake HOME.
# Needs no VM and does not touch the real ~/.ssh.
# shellcheck disable=SC2016,SC2034  # checks are eval'd later on purpose
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

python3 -m unittest discover -s "$repo/tests" -q

fake="$(mktemp -d)"
trap 'rm -rf "$fake"' EXIT
# Every path vmssh, install.sh and uninstall.sh can touch points into $fake,
# whatever the caller's environment says (XDG_STATE_HOME is often set to the
# real ~/.local/state; a fake HOME alone does not cover it).
export HOME="$fake" XDG_STATE_HOME="$fake/.local/state"
unset VMSSH_STATE_DIR VMSSH_SSH_DIR VMSSH_URI
mkdir -p "$fake/.ssh" "$fake/stub"
# CI runners have no libvirt; install.sh only checks that virsh exists.
command -v virsh >/dev/null || { printf '#!/bin/sh\nexit 0\n' > "$fake/stub/virsh"; chmod +x "$fake/stub/virsh"; }
export PATH="$fake/stub:$PATH"
printf 'Host example\n    User me\n' > "$fake/.ssh/config"
chmod 644 "$fake/.ssh/config"
orig="$(cat "$fake/.ssh/config")"

HOME="$fake" PATH="$fake/.local/bin:$PATH" bash "$repo/install.sh" >/dev/null
check "Include line is first" '[[ "$(sed -n 2p "$fake/.ssh/config")" == "Include ~/.ssh/vmssh/hosts/*.conf" ]]'
check "existing config kept" 'grep -q "^Host example" "$fake/.ssh/config"'
check "config mode kept" '[[ "$(stat -c %a "$fake/.ssh/config")" == 644 ]]'
check "backup written" '[[ -f "$fake/.ssh/config.vmssh-backup" ]]'
check "symlink" '[[ "$(readlink "$fake/.local/bin/vmssh")" == "$repo/bin/vmssh" ]]'
check "own dir is 700" '[[ "$(stat -c %a "$fake/.ssh/vmssh")" == 700 ]]'

HOME="$fake" PATH="$fake/.local/bin:$PATH" bash "$repo/install.sh" >/dev/null
check "re-run adds no second Include" '[[ "$(grep -c "^Include ~/.ssh/vmssh" "$fake/.ssh/config")" == 1 ]]'

touch "$fake/.ssh/vmssh/somekey"
HOME="$fake" bash "$repo/uninstall.sh" >/dev/null
check "uninstall restores config exactly" '[[ "$(cat "$fake/.ssh/config")" == "$orig" ]]'
check "symlink removed" '[[ ! -e "$fake/.local/bin/vmssh" ]]'
check "keys kept without --purge" '[[ -f "$fake/.ssh/vmssh/somekey" ]]'

rm "$fake/.ssh/config"
HOME="$fake" bash "$repo/install.sh" >/dev/null
check "new config is 600" '[[ "$(stat -c %a "$fake/.ssh/config")" == 600 ]]'
HOME="$fake" bash "$repo/uninstall.sh" >/dev/null

# A symlinked config (dotfile managers) stays a symlink; its target is edited.
mkdir -p "$fake/dots"; printf 'Host dot\n' > "$fake/dots/config"; rm -f "$fake/.ssh/config"
ln -s "$fake/dots/config" "$fake/.ssh/config"
HOME="$fake" bash "$repo/install.sh" >/dev/null
check "symlinked config: still a link, target has Include" '[[ -L "$fake/.ssh/config" ]] && grep -qxF "Include ~/.ssh/vmssh/hosts/*.conf" "$fake/dots/config"'
HOME="$fake" bash "$repo/uninstall.sh" >/dev/null
check "symlinked config: uninstall restores target, link kept" '[[ -L "$fake/.ssh/config" && "$(cat "$fake/dots/config")" == "Host dot" ]]'

# A user's own Include line and a leading blank line are not ours to remove.
rm "$fake/.ssh/config"; own=$'\nInclude ~/.ssh/vmssh/hosts/*.conf\nHost mine'
printf '%s\n' "$own" > "$fake/.ssh/config"
HOME="$fake" bash "$repo/install.sh" >/dev/null
HOME="$fake" bash "$repo/uninstall.sh" >/dev/null
check "user's own Include and leading blank line kept" '[[ "$(cat "$fake/.ssh/config")" == "$own" ]]'

# --purge stops, keeping all state, when a VM's changes cannot be undone.
st="$fake/.local/state/vmssh"; mkdir -p "$st"
echo '{"vm": "x1", "uri": "qemu:///elsewhere"}' > "$st/x1.json"
HOME="$fake" bash "$repo/install.sh" >/dev/null
if bash "$repo/uninstall.sh" --purge >/dev/null 2>&1; then rc=0; else rc=$?; fi
check "purge aborts when remove fails, state and install kept" '[[ $rc != 0 && -f "$st/x1.json" && -L "$fake/.local/bin/vmssh" ]]'

# VMSSH_*_DIR overrides never widen what purge deletes.
mkdir -p "$fake/.ssh/keep"; touch "$fake/.ssh/id_test" "$fake/precious"
bash "$repo/uninstall.sh" --purge --force >/dev/null 2>&1 || true
check "purge --force goes ahead after a failed remove" '[[ ! -e "$st" && ! -e "$fake/.ssh/vmssh" && ! -L "$fake/.local/bin/vmssh" ]]'
HOME="$fake" bash "$repo/install.sh" >/dev/null
VMSSH_SSH_DIR="$fake/.ssh" VMSSH_STATE_DIR="$fake" bash "$repo/uninstall.sh" --purge >/dev/null 2>&1 || true
check "purge ignores VMSSH_SSH_DIR / VMSSH_STATE_DIR" '[[ -f "$fake/.ssh/id_test" && -d "$fake/.ssh/keep" && -f "$fake/precious" && ! -e "$fake/.ssh/vmssh" ]]'
XDG_STATE_HOME="" HOME="$fake" bash "$repo/install.sh" >/dev/null
mkdir -p "$st"; touch "$st/audit.log"
XDG_STATE_HOME="" bash "$repo/uninstall.sh" --purge >/dev/null
check "empty XDG_STATE_HOME: purge uses ~/.local/state/vmssh" '[[ ! -e "$st" && -f "$fake/precious" ]]'

# The typed --enable-sshd line, run against fake sudo/systemctl/ufw.
fb="$fake/fakebin"; mkdir -p "$fb"
printf '#!/bin/bash\necho "sudo $*" >> "$LOGF"; [[ $SUDO_FAIL == 1 ]] && { echo "sudo: 3 incorrect password attempts" >&2; exit 1; }; [[ $1 == -v ]] && exit 0; exec "$@"\n' > "$fb/sudo"
printf '#!/bin/bash\necho "systemctl $*" >> "$LOGF"; [[ "$*" == *"$HAVE_UNIT"* ]]\n' > "$fb/systemctl"
printf '#!/bin/bash\necho "ufw $*" >> "$LOGF"; [[ $1 == status && $UFW_ACTIVE == 1 ]] && echo "Status: active"; exit 0\n' > "$fb/ufw"
chmod +x "$fb"/*
line="$(python3 - "$repo/bin/vmssh" <<'PY'
import importlib.machinery, importlib.util, sys
l = importlib.machinery.SourceFileLoader("v", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("v", l)); l.exec_module(m)
print(m.type_line("ssh-ed25519 AAAAC3Nz vmssh-x", True), end="")
PY
)"
sim() { # name unit ufw_active [sudo_fail] -> sets rc, out; log in $fake/log-$1
  mkdir -p "$fake/h-$1"; : > "$fake/log-$1"
  out="$(env -i PATH="$fb:/usr/bin" HOME="$fake/h-$1" LOGF="$fake/log-$1" HAVE_UNIT="$2" UFW_ACTIVE="$3" SUDO_FAIL="${4:-0}" bash -c "$line" 2>&1)" && rc=0 || rc=$?
}
sim arch sshd.service 1
check "arch+ufw: key added, sshd enabled, port opened" '[[ $rc == 0 && $out == *vmssh-key-ok* ]] && grep -q "ufw allow 22/tcp" "$fake/log-arch" && grep -q "AAAAC3Nz" "$fake/h-arch/.ssh/authorized_keys"'
check "authorized_keys is 600, .ssh is 700" '[[ "$(stat -c %a "$fake/h-arch/.ssh")" == 700 && "$(stat -c %a "$fake/h-arch/.ssh/authorized_keys")" == 600 ]]'
sim debian ssh.service 0
check "debian, no ufw: falls back to ssh.service, no ufw change" '[[ $rc == 0 ]] && grep -q "enable --now ssh.service" "$fake/log-debian" && ! grep -q "ufw allow" "$fake/log-debian"'
sim none nothing 1
check "no ssh server: clear error, non-zero, no ok marker" '[[ $rc != 0 && $out == *"install openssh"* && $out != *vmssh-key-ok* ]]'
mkdir -p "$fake/h-nonl/.ssh"; printf 'ssh-ed25519 OLDKEY me@laptop' > "$fake/h-nonl/.ssh/authorized_keys"
sim nonl sshd.service 0
check "existing key without trailing newline stays intact" '[[ $rc == 0 && "$(sed -n 1p "$fake/h-nonl/.ssh/authorized_keys")" == "ssh-ed25519 OLDKEY me@laptop" && "$(sed -n 2p "$fake/h-nonl/.ssh/authorized_keys")" == "ssh-ed25519 AAAAC3Nz vmssh-x" ]]'
sim arch sshd.service 1
check "re-run does not duplicate the key line" '[[ $rc == 0 && "$(grep -c AAAAC3Nz "$fake/h-arch/.ssh/authorized_keys")" == 1 ]]'
check "password asked once (sudo -v first)" '[[ "$(head -1 "$fake/log-arch")" == "sudo -v" ]]'
sim badpw sshd.service 1 1
check "sudo failure: sudo error shown, no misleading openssh message, nothing enabled" '[[ $rc != 0 && $out == *"incorrect password"* && $out != *openssh* ]] && ! grep -q "enable" "$fake/log-badpw"'
check "sudo failure: key still added" 'grep -q AAAAC3Nz "$fake/h-badpw/.ssh/authorized_keys"'

# The typed vsock line: units land in a fake unit dir, no network port touched.
printf '#!/bin/bash\necho "tee $*" >> "$LOGF"; cat > "$UNITDIR/$(basename "$1")"\n' > "$fb/tee"
printf '#!/bin/sh\nexit 0\n' > "$fb/sshd"
chmod +x "$fb"/*
vline="$(python3 - "$repo/bin/vmssh" <<'PY'
import importlib.machinery, importlib.util, sys
l = importlib.machinery.SourceFileLoader("v", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("v", l)); l.exec_module(m)
print(m.type_line("ssh-ed25519 AAAAC3Nz vmssh-x", True, 22, vsock=True), end="")
PY
)"
vsim() { # name sshd_path: runs the line with /usr/sbin/sshd swapped for sshd_path
  mkdir -p "$fake/h-$1" "$fake/u-$1"; : > "$fake/log-$1"
  out="$(env -i PATH="$fb:/usr/bin" HOME="$fake/h-$1" LOGF="$fake/log-$1" UNITDIR="$fake/u-$1" HAVE_UNIT=vmssh-vsock \
         bash -c "${vline//\/usr\/sbin\/sshd/$2}" 2>&1)" && rc=0 || rc=$?
}
vsim vsock "$fb/sshd"
check "vsock: key added, units written, socket enabled, no ufw" '[[ $rc == 0 && $out == *vmssh-key-ok* ]] && grep -q AAAAC3Nz "$fake/h-vsock/.ssh/authorized_keys" && grep -qx "ListenStream=vsock::22" "$fake/u-vsock/vmssh-vsock.socket" && grep -qx "StandardInput=socket" "$fake/u-vsock/vmssh-vsock@.service" && grep -q "systemctl enable vmssh-vsock.socket" "$fake/log-vsock" && ! grep -q ufw "$fake/log-vsock"'
check "vsock: password asked once, first" '[[ "$(head -1 "$fake/log-vsock")" == "sudo -v" && "$(grep -c "sudo -v" "$fake/log-vsock")" == 1 ]]'
vsim vsocknone "$fake/missing/sshd"
check "vsock, no sshd: clear error, no units written" '[[ $rc != 0 && $out == *"install openssh"* && $out != *vmssh-key-ok* && -z "$(ls "$fake/u-vsocknone")" ]]'

exit $fail
