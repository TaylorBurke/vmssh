# vmssh: notes for coding agents

Read README.md first. `bin/vmssh` is one stdlib-only Python file (Python ≥ 3.10). `bash tests/run.sh` must pass, and `shellcheck *.sh tests/run.sh` must be clean, before any commit.

- To reach a VM: `vmssh status`, then `ssh vm-<name>`. If it is not set up, run `vmssh setup <vm> ...` (README lists the methods).
- `--method type` sends keystrokes to whatever has focus inside the guest. Run `vmssh shot <vm>` and look at the image first. Ask the human to log in; tell them the sudo prompt appears in the VM right after typing.
- Never `setup --restart`, `restart` or `remove` a VM the human has not named; they change or cycle it.
- After a typed setup that needs sudo, run `vmssh restart` only once `vmssh shot` shows `vmssh-key-ok`.
- `vmssh paste` reads the human's real clipboard; don't run it unless asked.
- Keep the README Install table and Uninstall section in sync with anything that creates files or changes VMs.
- Anything typed into a guest must go through `safe_pubkey_line` / `keystrokes`; never put unvalidated text into a typed shell command.
- End-to-end tests use a throwaway domain, never a real VM. Debian "nocloud" images are small:
  - Answer their first-boot prompts over the serial console (`virsh ttyconsole`).
  - Set credentials offline with `virt-customize --root-password` / `--password`.
  - They ship without openssh-server.
