# Security

vmssh edits libvirt domain XML, adds a line to `~/.ssh/config`, and types
shell commands into a guest's keyboard, so its bugs matter. Please report them
privately.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting: the **Security** tab of this
repository, then **Report a vulnerability**. Please do not open a public issue
for anything in scope below.

Useful to include: the commit, your distribution, libvirt version, the guest
OS, and the smallest steps that reproduce it.

## In scope

- Text from a key file, VM name, path or option reaching a typed guest command
  or an ssh_config entry in a form the shell or ssh would interpret
  (`safe_pubkey_line`, `keystrokes`, `conf_path` and the name/host checks are
  meant to stop this).
- `install.sh`, `uninstall.sh` or `vmssh remove` changing or deleting files
  they did not create.
- Domain XML changes beyond what is documented, or an undo that leaves a VM
  more exposed than before setup (for example a port forward on a non-loopback
  address).
- The vsock units or the `--enable-sshd` line enabling more in the guest than
  the README's Install table says.

## Out of scope

- Anyone who can already run commands as your user on the host: they can use
  `virsh` directly.
- `--legacy-rsa` allowing SHA-1 for the one Host entry that asks for it.
- Keystrokes landing in the wrong guest window: run `vmssh shot` first.
