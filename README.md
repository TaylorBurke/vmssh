# vmssh

Make a libvirt VM reachable as `ssh vm-<name>` with one command, without copy/paste between host and guest. vmssh also types your host clipboard into a VM, for when the SPICE clipboard does not work (for example, Wayland guests).

```
vmssh setup <vm> [--user alice]   # get a key in, add a port forward, write the Host entry
ssh vm-<vm>                       # done
vmssh paste <vm>                  # type the host clipboard into the VM's focused window
```

- One Python 3 file, standard library only. It drives `virsh`, `virt-customize` (optional) and `ssh-keygen`.
- Uses session libvirt (`qemu:///session`) by default; set `VMSSH_URI` to change it.
- Each VM gets its own key and its own known_hosts file, so re-creating a VM on the same port never trips "host key changed" for another one.

## Why

A fresh VM needs sshd enabled, a key in `authorized_keys`, a port forward, and an ssh config entry before you (or a coding agent) can work in it. When the host and guest share no clipboard, getting the public key in means retyping it or serving it over HTTP. vmssh does all of that, and it never needs a copy/paste bridge.

## When you don't need vmssh

Use the standard tools when they fit. They are better known, and coding agents already know how to use them.

- **A new VM from a cloud image:** let cloud-init put the key in at first boot, and libvirt can do this directly:
  ```
  virt-install ... --cloud-init clouduser-ssh-key="$HOME/.ssh/id_ed25519.pub"
  ```
  Terraform/OpenTofu (with a libvirt provider) and Incus profiles can do the same for many VMs.
- **Starting fresh:** [Incus](https://linuxcontainers.org/incus/) gives you `incus exec` and `incus file push` into its VMs and containers without SSH. A guest installed from an ISO still needs the Incus agent installed inside it first.
- **Many hosts:** an SSH certificate authority (see [Security model](#security-model)).

vmssh is for the VMs those tools don't reach: ones that already exist, or were installed from an installer ISO (desktop guests, encrypted disks, no cloud-init, no guest agent), on plain libvirt. `vmssh paste`, which types your clipboard into a guest, is useful whichever way the VM was made.

## How the key gets in

`vmssh setup` picks a method (`--method auto`), or you choose one:

| Method | When | What it does |
|---|---|---|
| `disk` | VM shut off, disk **not** encrypted (most cloud and prebuilt images) | `virt-customize` checks that an ssh server is installed, enables it, then writes the key into `~user/.ssh/authorized_keys`. If there is no ssh server, nothing in the guest is changed. |
| `agent` | VM running with qemu-guest-agent and an agent channel | `virsh set-user-sshkeys`, then enables sshd (and opens the port if ufw is active) through the agent. `--add-agent-channel` adds the channel (next cold boot). |
| `type` | VM running, logged in, a terminal focused | Types a one-line command on the guest keyboard with `virsh send-key`: it creates `~/.ssh`, appends the key (if it is not already there) and sets permissions. With `--enable-sshd` it also runs `sudo -v` (the password is asked once, right after typing), enables the `sshd`/`ssh` unit, and runs `ufw allow 22/tcp` if ufw is active. With `--transport vsock` it installs the vsock units instead (also after one `sudo -v`). **Use this for guests with encrypted disks**, such as default Omarchy installs. |
| `adopt` | The key is already in the guest | Writes only the Host entry for an existing key (`--key ~/.ssh/<key>`). Changes nothing on the VM. |

`auto` picks `disk` when the VM is shut off and `agent` when the agent answers. Otherwise it stops and tells you to use `type`.

Before typing, run `vmssh shot <vm>` and look at the screen. Keys go to whatever has focus in the guest, and an empty desktop or a screensaver swallows them.

The public key is checked to be a single OpenSSH key line. A comment with anything outside `[A-Za-z0-9@._+:=-]` is replaced with `vmssh`, so the typed command never contains text from the key file that the shell would interpret.

## Security model

vmssh is for a handful of VMs on your own machine. What it does and does not protect:

- **Only a public key goes into the guest.** Nothing secret is typed, copied or sent there. Typed commands are built only from a validated key line (see above), and the audit log records how many characters were typed, never the text.
- **Private keys have no passphrase.** Each VM gets its own ed25519 key in `~/.ssh/vmssh/` (directory 700, files 600), so any process running as your user can read it. To use a passphrase-protected key, or one held in `ssh-agent`, pass `--key ~/.ssh/<key>` (it works with every method). An option to passphrase-protect generated keys is [#9](https://github.com/TaylorBurke/vmssh/issues/9).
- **Host keys are trusted on first use.** Each Host entry sets `StrictHostKeyChecking accept-new` with a per-VM known_hosts file: the first connection is not verified, and a changed key is refused after that. Pinning the host key during setup is [#8](https://github.com/TaylorBurke/vmssh/issues/8).
- **What can reach the guest:** a port forward that vmssh adds listens on 127.0.0.1 only (an existing forward it reuses keeps its own address), and vsock has no network path. With `--host` on a bridge, anything that can reach that address can reach the guest's sshd, so the guest's own sshd settings decide who gets in. vmssh does not edit the guest's `sshd_config` (the vsock units run the stock sshd).
- **Why not SSH certificates?** A user or host CA is the better tool for a fleet. Each guest still has to be told to trust the CA, which is the same first step vmssh automates: a fresh VM, often with no shared clipboard and an encrypted disk. Installing a CA instead of a key line is [#10](https://github.com/TaylorBurke/vmssh/issues/10).

## Networking

- **passt user-mode NIC:** vmssh adds `<portForward>` 127.0.0.1:`<port>` → guest :22. The port is the first free one from 2222 (it checks every domain's XML and the live listeners). An existing forward to port 22 is reused.
- **SLIRP user-mode NIC:** libvirt cannot forward ports on it. `--passt` switches that NIC to passt first. It is still user-mode NAT through the host, but the guest then sees the host's own address and gateway instead of 10.0.2.x.
- **Bridge only:** no forward. Use `--host <guest-ip>` if the host can reach the guest. vmssh never adds a NIC, so an isolated lab VM never gains internet access.
- **vsock (`--transport vsock`):** no network path at all. vmssh adds a `<vsock>` device and points the Host entry at libvirt's ssh proxy (`libvirt-ssh-proxy`, libvirt ≥ 10.10), so ssh works with any NIC, or none, and needs no port forward or firewall rule. In the guest it installs a socket-activated sshd on vsock port 22 (`vmssh-vsock.socket` and `vmssh-vsock@.service` in `/etc/systemd/system`); the network sshd can stay disabled. systemd ≥ 256 has its own generator for this, but on Debian 13 it starts before the vsock module loads and never listens; the vmssh socket skips itself when the generator did work. The guest needs systemd and OpenSSH at `/usr/sbin/sshd`.
- XML changes apply on the next **cold** boot (shutdown + start; a reboot inside the guest is not enough). `--restart` or `vmssh restart <vm>` does a graceful shutdown and start, and never forces it. When the typed command needs sudo, setup waits for you to press Enter before restarting (without a terminal it does not restart; run `vmssh restart <vm>` once the VM prints `vmssh-key-ok`).
- The inactive XML is backed up to `~/.local/state/vmssh/backups/` before every `virsh define`. vmssh warns if a domain ends up with an empty `<backingStore/>`, which hides an overlay's base image.

## Commands

| Command | Does |
|---|---|
| `vmssh setup <vm> [options]` | See above. `vmssh setup -h` lists every option |
| `vmssh status [--check]` | Lists VMs, their ssh entries, and (`--check`) whether ssh works |
| `vmssh restart <vm>` | Graceful shutdown, then start, so XML changes take effect |
| `vmssh test <vm> [--wait N]` | `ssh -o BatchMode=yes vm-<vm> true` |
| `vmssh shot <vm> [file]` | Saves a screenshot of the guest screen (default `$XDG_RUNTIME_DIR/vmssh/<vm>.png`) |
| `vmssh forget-hostkey <vm>` | Drops the saved host key after you reset a VM (setup does this too) |
| `vmssh type <vm> "<text>" [--enter]` | Types text into the VM (`-` reads stdin) |
| `vmssh paste <vm> [--enter]` | Types the clipboard (`wl-paste`) |
| `vmssh remove <vm> \| --all [--keep-key]` | Undoes setup: the forward/passt/channel/vsock device it added, the Host entry, the key and known_hosts |

Typing limits:
- US keyboard layout in the guest.
- Printable ASCII, tab and newline only, up to 4096 characters.
- Text with newlines is refused unless `--allow-newlines`, since each line would run as a command.
- A 3 s countdown runs first (`--yes` skips it).
- The audit log records how many characters were typed, never the text.

Examples:

```
vmssh setup lab --user debian --passt                  # shut off, unencrypted: disk method
vmssh setup desk --method type --enable-sshd --restart # encrypted guest, logged in at a terminal
vmssh setup box --transport vsock                      # shut off: disk method, ssh over vsock
vmssh setup old --method adopt --key ~/.ssh/old_vm --user alice
vmssh setup legacy --user admin --host 10.0.5.20 --legacy-rsa --method type
```

`--legacy-rsa` makes an RSA key and allows `ssh-rsa` and SHA-1 key exchange **for that one Host entry only**, for very old sshd versions.

## Install

Requires: `libvirt` (`virsh`; ≥ 10.10 for `--transport vsock`), `python3` ≥ 3.10 and OpenSSH. Optional: `guestfs-tools` (`virt-customize`, for the disk method), `wl-clipboard` (`paste`), ImageMagick (PNG screenshots).

```
git clone https://github.com/TaylorBurke/vmssh && cd vmssh && ./install.sh
```

| What | Where | Notes |
|---|---|---|
| `vmssh` command | `~/.local/bin/vmssh` | symlink to `bin/vmssh` in the checkout |
| Tool's ssh directory | `~/.ssh/vmssh/` (700) | per-VM keys `<vm>`, `<vm>.pub`, `<vm>.known_hosts`; Host entries in `hosts/<vm>.conf` (600) |
| One Include line | top of `~/.ssh/config` | `Include ~/.ssh/vmssh/hosts/*.conf` plus a marker comment. The old file is first copied to `~/.ssh/config.vmssh-backup`; with no config, a new one is created (600) |
| State and audit log | `~/.local/state/vmssh/` | `<vm>.json` (what was changed, for undo), `backups/*.xml`, `audit.log` |
| VM changes (per `setup`) | libvirt domain XML | passt `<portForward>`, the passt backend (`--passt`), the agent channel (`--add-agent-channel`), a `<vsock>` device (`--transport vsock`) |
| Guest changes (per `setup`) | inside the VM | a key line in `authorized_keys`; sshd enabled; with `--enable-sshd` or the agent, `ufw allow <port>/tcp comment vmssh` if ufw is active. With `--transport vsock` instead: `/etc/systemd/system/vmssh-vsock.socket` and `vmssh-vsock@.service`, socket enabled; no network sshd or ufw change |

The installer needs no root, is safe to re-run, and changes nothing outside `~/.local/bin`, `~/.ssh/vmssh` and that one Include line. File-integrity monitors will flag the new files under `~/.ssh` and `~/.local`.

## Uninstall

```
./uninstall.sh            # removes the symlink and the Include line; keeps keys, state, audit log, VM changes
./uninstall.sh --purge    # first runs `vmssh remove --all` (undoes VM XML changes), then deletes ~/.ssh/vmssh and ~/.local/state/vmssh
```

If any VM's changes cannot be undone (for example it was set up with another `VMSSH_URI`, or libvirt is already gone), `--purge` stops before removing anything, since the state and XML backups are the record of what to restore. `--purge --force` deletes them anyway. Purge only ever deletes those two fixed directories (`$XDG_STATE_HOME/vmssh` if that is set); the `VMSSH_SSH_DIR` / `VMSSH_STATE_DIR` overrides, meant for tests, are ignored. A symlinked `~/.ssh/config` is edited at its target and stays a symlink.

Neither touches the inside of a guest. The key line stays in each guest's `~/.ssh/authorized_keys` until you delete it there. Any ufw rule stays until you run `sudo ufw delete allow 22/tcp` in the guest. To drop the vsock units, in the guest:

```
sudo systemctl disable --now vmssh-vsock.socket
sudo rm /etc/systemd/system/vmssh-vsock.socket '/etc/systemd/system/vmssh-vsock@.service'
```

Manually, if the checkout is gone:

1. For each VM in `~/.local/state/vmssh/*.json`:
   - If it has `forward_added`, run `virsh -c qemu:///session edit <vm>` and delete the `<portForward>` for that port.
   - If `passt_added` is true, also delete `<backend type='passt'/>`.
   - If `agent_channel_added` is true, delete the `org.qemu.guest_agent.0` channel.
   - If `vsock_added` is true, delete the `<vsock>` device.

   Pre-change XML is in `~/.local/state/vmssh/backups/`.
2. `rm ~/.local/bin/vmssh`
3. Delete the two vmssh lines at the top of `~/.ssh/config`.
4. `rm -r ~/.ssh/vmssh ~/.local/state/vmssh`

## Tests

```
bash tests/run.sh
```

This needs no VM. It runs the unit tests (keymap, XML edits, key validation), installs and uninstalls into a fake `HOME`, and runs the typed `--enable-sshd` and vsock lines against fake `sudo`/`systemctl`/`ufw`/`tee`.

Checked by hand:

- **Debian 13 guest** (SLIRP NIC, sshd installed but disabled):
  - `disk` with no ssh server changes nothing and says why.
  - `disk --passt` gives a working ssh.
  - `type --enable-sshd --restart` gives a working ssh, with sshd enabled and `~/.ssh` at 700/600.
  - `remove` restores the XML.
  - `--transport vsock` with `disk`, and with `type` (one sudo prompt, then `vmssh restart`): ssh works over vsock with the network sshd disabled and nothing listening on TCP 22, also after a cold boot.
- **Omarchy guest** (Arch, LUKS disk, ufw on): `type --enable-sshd` gives a working ssh.

- **Port path re-check after the review fixes:** `setup --passt` (disk), re-run with `adopt`, then `remove` gives back byte-identical XML.

Not tested yet: `agent` (with or without vsock), vsock on Omarchy/Arch guests, `--legacy-rsa`, system libvirt (`qemu:///system`), Fedora/Ubuntu guests, and the LUKS passphrase prompt in the `disk` method.

Typing note: `virsh send-key` returns before QEMU releases the keys, so unpaced keystrokes overlap and can leave Shift held in the guest. vmssh paces each keystroke (~20 chars/s) and taps Shift before and after.

## License

MIT
