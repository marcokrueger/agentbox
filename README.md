# Agentbox: isolated per-project VMs for coding agents

One **microsandbox** microVM per project (libkrun/KVM, dedicated guest kernel), created from an
immutable template snapshot and run by the unprivileged host user `sandbox`. Remote clients reach
a project over SSH through the host (locked to a single forced command). Claude Code, Codex and
Google Antigravity CLI run inside as the unprivileged guest user `agent` (no `sudo`).

```mermaid
flowchart LR
    Client["Client (SSH / Orca)"]

    subgraph Host["Host (Linux + KVM)"]
        SSHD["sshd · user: sandbox · msb-ssh-gate"]
        VM["microVM NAME · guest user: agent (no sudo)"]
        Guard["nftables: inet sandbox_guard (uid sandbox)"]
        Storage["/data/agent-sandbox/msb (disks & templates)"]
    end

    Internet(("Public Internet"))
    Private["LAN / Tailnet / Host / IPv6"]

    Client -->|"SSH / Tailscale"| SSHD
    SSHD -->|"msb ssh serve NAME --stdio"| VM
    VM --- Storage
    VM -->|"egress (online VMs)"| Guard
    Guard -->|"allow"| Internet
    Guard -.->|"drop"| Private
```

## Paths and components

| What | Where |
|---|---|
| CLI & menu (run as host operator) | `~/agent-sandbox/bin/agentbox`, `~/agent-sandbox/bin/agentbox-menu` |
| Template builder | `~/agent-sandbox/bin/build-template.sh`, guest scripts in `guest/` |
| Active template selector | `/data/agent-sandbox/templates/current` (for example `tmpl-ubuntu-dev-v3`) |
| Template archive backups | `/data/agent-sandbox/templates/GROUP.msb` (+ `.sha256`, read-only) |
| Sandbox storage | Dedicated `/data` mount (optionally encrypted): `/data/agent-sandbox/msb` (`~sandbox/.microsandbox` symlinks to it) |
| microsandbox runtime | v0.8.5, `/data/agent-sandbox/msb/{bin/msb,lib/libkrunfw.so.5.6.1}` |
| Sandboxes (disks, host keys) | `/data/agent-sandbox/msb/sandboxes/NAME/` |
| Host user | `sandbox`, groups `sandbox,kvm`, lingering enabled, locked password, sudo limited to the guard check |
| Installation record | `/var/lib/agentbox/installation.json`, root-only operator, account, storage and file ownership record |
| Operator sudo rule | `/etc/sudoers.d/` rule allowing the operator user to run commands as `sandbox` |
| Guard check | `/etc/sudoers.d/agentbox-guard` allowing only the zero-argument `/usr/local/lib/agentbox-guard` check as root |
| Egress guard | `/etc/agent-sandbox/sandbox-guard.nft`, `sandbox-guard.service` (table `inet sandbox_guard`) |
| Autostart list & unit | `/data/agent-sandbox/msb/autostart`, started via user unit `agentbox-autostart.service` once `/data` is mounted (not enabled at boot) |
| Remote access (stage 2) | `/usr/local/bin/msb-ssh-gate`, `/etc/ssh/sshd_config.d/20-agent-sandbox.conf`, `~sandbox/.ssh/authorized_keys` |
| Host setup & rollback scripts | `host/setup-stage1.sh`, `host/setup-stage2.sh`, `host/setup-stage3-data.sh`, `host/setup-folders.sh`, `host/rollback.sh` |

Tip: `alias agentbox=~/agent-sandbox/bin/agentbox` in `~/.bashrc`.

## New host setup

Use an x86-64 Linux host with KVM, systemd, nftables, sudo, Python 3.11+ and a dedicated
`/data` mount. Run all stages from the checkout as the same sudo-capable operator.

1. Run `sudo bash host/setup-stage1.sh` to create the dedicated account and install the guard.
   Setup refuses to adopt an existing `sandbox` user or home automatically.
2. Install microsandbox 0.8.5 under `/home/sandbox/.microsandbox` as `sandbox`.
   Stage 3 verifies the pinned runtime and firmware hashes before using them.
3. Mount `/data`, close remote clients, stop all VMs and keep the runtime idle throughout
   `sudo bash host/setup-stage3-data.sh`. Allow space for a full copy including disks,
   snapshots, database and SSH keys. The script compares file contents and metadata, switches
   the home link, checks the VM inventory and removes the unchanged original. Add
   `--keep-source` to retain the original in a private directory under `/home/sandbox`.
   **That copy can contain credentials outside the encrypted mount.**
4. Run `sudo bash host/setup-folders.sh`, then build a template with `./bin/build-template.sh v3`.
   For remote access, follow [Client SSH setup](#client-ssh-setup-once).

## Upgrading an existing host

Use a checkout tracking the current `main` history with `/data` mounted. If the checkout
predates a history reset, start from a fresh clone in a separate directory.

**Once per legacy installation**, if there is no `/var/lib/agentbox/installation.json`,
use `sudo bash host/setup-folders.sh --register-existing` in place of the setup command below.
Only register a host where the account, home and `/data/agent-sandbox` are dedicated to Agentbox.
Registration checks the old configuration and authorizes rollback to delete those resources.
There is no need to rerun storage migration or rebuild existing VMs.

The setup script installs or upgrades the guard check,
SSH gate, autostart helper and user unit, folder policy and `unlock-data` hook. It preserves SSH
keys, backs up the hook before changing it, and migrates a legacy `/data/agent-sandbox/autostart`
file into the private `msb` directory (refusing to overwrite a conflicting list).

```bash
cd ~/agent-sandbox
git pull --ff-only origin main
sudo bash host/setup-folders.sh
./bin/agentbox secure-path NAME
```

Repeat `secure-path NAME` for every existing VM (and after restoring older backups). It replaces
legacy CLI symlinks with root-safe wrappers without restarting the VM or touching agent logins or
binaries. New VMs receive wrappers at creation. Build a new template version (`v3`, etc.) to use
the latest verified installers for future VMs.

## Quick reference

Run on the host as the operator user. Replace `NAME` with the project name. The interactive menu
uses the same commands and deletion confirmation as the CLI.

```bash
cd ~/agent-sandbox
./bin/agentbox-menu
./bin/agentbox list
./bin/agentbox info NAME
./bin/agentbox start NAME
./bin/agentbox stop NAME
./bin/agentbox autostart NAME on
./bin/agentbox autostart NAME off
./bin/agentbox backup NAME /path/to/private/backups
./bin/agentbox delete NAME
```

## Create a project

```bash
agentbox new myproj --repo https://github.com/OWNER/REPO          # or git@github.com:OWNER/REPO.git
agentbox new big    --repo URL --cpus 6 --ram 8 --disk 100 --autostart yes
```

The default is up to 4 vCPUs (reserving two host CPUs, with at least 1 vCPU allowed on small hosts),
4 GiB RAM and 60 GiB sparse disk.

1. Validates the name and options, refuses existing names or storage, and verifies the live egress guard.
2. Creates the sandbox from the active template with a unique `machine-id`, hostname, SSH host key
   and UUID, and installs root-safe CLI wrappers.
3. Prompts whether to add the sandbox to autostart (`agentbox autostart NAME on|off`).
4. Clones the repository into `~agent/REPO` as `agent`:
   - **Public HTTPS repos** clone without SSH access. GitHub SSH clones and the private-repo
     fallback pin [GitHub's published Ed25519 host key](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).
     If GitHub rotates the key, update it in `bin/agentbox` and `tests/autostart.sh` together.
   - **Private repos:** generates a dedicated deploy key *inside the sandbox* (the private half
     never leaves the VM) and prints the public key with the GitHub deploy-key URL. Grant write
     access only if agents should push, then press Enter (or resume later with `agentbox clone NAME URL`).
   - Credentials in URLs (`https://...@...`) are refused.
5. Prints SSH, editor and agent-login instructions (`agentbox info NAME` shows them again).

### Client SSH setup (once)

On the host, `host/setup-stage2.sh /path/to/key.pub` expects a single bare public key, strips blank
lines and comments, verifies the operator user remains permitted in effective `AllowUsers` and all
`sandbox` SSH restrictions are active, and restores the previous drop-in if validation fails.
Run `sudo bash host/setup-stage2.sh /path/to/key.pub` to replace **both** the host and
microsandbox authorization lists with this one client key. Rerun it once to clear any older keys
left by previous rotations. Routine folder upgrades preserve the lists. To disable new client
connections run `sudo bash host/setup-stage2.sh --revoke`. If storage is locked, revocation
clears the host list and reports a failure. Mount `/data` and repeat to clear the inner list.
Neither operation disconnects established sessions.

```bash
ssh-keygen -t ecdsa -b 384 -f ~/.ssh/sandboxes     # dedicated key; pass its .pub to setup-stage2.sh
```

Both OpenSSH 10.2 and microsandbox's inner SSH server accept ECDSA P-384, Ed25519 and RSA, with
post-quantum hybrid key exchange (`mlkem768x25519-sha256`).

Add to `~/.ssh/config` on your client machine (replacing `<host>` with your host's hostname or IP):

```
Host sandbox-host
  HostName <host>
  User sandbox
  IdentityFile ~/.ssh/sandboxes
  IdentitiesOnly yes
Host *.sbx
  User agent
  IdentityFile ~/.ssh/sandboxes
  IdentitiesOnly yes
  ProxyCommand ssh -q sandbox-host serve %h
  UserKnownHostsFile ~/.ssh/known_hosts_sbx
  ServerAliveInterval 30
```

`ssh myproj.sbx` logs into the VM as `agent`. The outer hop allows only `serve NAME` or `list`
(`ssh sandbox-host list`), with no shell, TTY or port forwarding on the host.

**Orca can start a stopped project VM.** Add `myproj.sbx` as an SSH target with user `agent`.
Once `/data` is mounted and the guard passes, connecting or reconnecting in Orca starts the
VM on demand, even with `agentbox autostart myproj off`. A regular `ssh myproj.sbx` connection
does the same. See [Reboot and autostart](#reboot-and-autostart).

The template includes `git`, `build-essential` and `python3`. Remote editors install their
own server inside the VM as needed.

### Log the agents in (inside the sandbox)

```bash
ssh myproj.sbx
claude                    # follow /login in your browser, paste the code back
codex                     # "Sign in with ChatGPT" or device-code login
agy login --no-browser    # open the Google URL on your client, paste the code back
tmux new -s agents        # keep long sessions alive across disconnects
```

Sign in separately inside each online VM. Keep OAuth credentials, CLI state (`~/.gemini`,
`~/.claude`, `~/.codex`) and `.env` secrets out of Git and template builds.

### Add Antigravity to an older project

Run on the host for a running online project. Keeps any existing installation, ensures root-safe
wrappers are installed, and prints the version without restarting the VM (refused for local jobs):

```bash
./bin/agentbox install-antigravity NAME
```

**Git transfers committed code only.** Live sessions, uncommitted/ignored files and secrets
(`.env`, tokens) are not transferred by `git clone`/`push`. Start with a read-only deploy key when
in doubt, and keep host secrets and runtime data on the host.

## Offline jobs with local folders

Use this for datasets already on the host. The guest sees two host directories directly. Local
jobs have no Git repository, remote SSH access, autostart or Agentbox backups. Install any needed
local tools or models in a clean template before attaching data.

### Install and verify on the host

With `/data` mounted, run from the checkout:

```bash
sudo bash host/setup-folders.sh
./tests/validate-folders
```

**Use synthetic files until `./tests/validate-folders` passes on your host.** It verifies guest
access, read-only input, sibling isolation, output quota, blocked public/private TCP and DNS,
refused SSH and backup, directory-substitution refusal, restart with quota accounting, and host
file retention after VM deletion. It deletes its test VM on success and leaves it for inspection on
failure.

### Run a job

Stage only the selected files in a dedicated private job directory owned by `sandbox`. Keep
unrelated data outside it, and inspect results via `sudo -u sandbox`.

```bash
sudo mkdir -m 700 /data/jobs/example
sudo chown sandbox:sandbox /data/jobs/example
sudo -u sandbox mkdir -m 700 /data/jobs/example/{input,output}
printf 'sample\n' | sudo -u sandbox tee /data/jobs/example/input/sample.txt >/dev/null

agentbox new example-job --input /data/jobs/example/input --output /data/jobs/example/output --offline
agentbox info example-job
agentbox run example-job bash -c 'wc -c /mnt/input/sample.txt > /mnt/output/count.txt'
agentbox stop example-job
sudo -u sandbox cat /data/jobs/example/output/count.txt
agentbox delete example-job
```

The menu action `local` prompts for both paths. Folder jobs always enforce offline mode, even if
`--offline` is omitted. Use `agentbox run NAME` for an interactive shell as `agent` on the host,
and `agentbox start NAME` to resume a stopped job.

### What gets checked

- Only `/data/jobs/JOB/input` and `/data/jobs/JOB/output` on mounted `/data` are accepted (`JOB`
  starts with a letter or digit and may contain letters, digits, `_` and `-`). Every directory from
  `/data/jobs` down (including nested input/output subdirectories) must be owned by `root` or
  `sandbox`, deny all `other` access, and restrict group access to read/traverse for `root` or
  `sandbox` (use mode `0700` and `umask 077`; a `0755` subdirectory blocks the next start). Only
  directories and readable, single-link regular files on the same device as `/data` are allowed;
  symlinks, hard links, special files and nested mounts are refused. Output must start empty.
- First boot uses `host/agentbox-offline.yaml` with no host folders attached (deny-all ingress and
  egress, local HTTP 403 denial responder disabled). Agentbox verifies the saved and active policy,
  probes DNS and TCP, and reads the unprivileged `agent` UID/GID before stopping the VM, attaching
  mounts and starting it. Every subsequent start re-checks policy, directory identities (filesystem
  ID, inode and birth time), file trees and guest mount permissions. Always manage local jobs
  through `agentbox` rather than raw `msb`.
- Input is read-only. Output is capped at 4 GiB of logical file content across restarts (existing
  output counts toward the limit, rounded up to MiB).
- Each VM requires exclusive ownership of its folder pair. Directory identity checks catch replaced
  folders, not modified file contents—keep job directories unchanged while starting or running a
  VM, and treat guest output as untrusted.
- Deleting a job leaves both host directories intact. Keep confidential datasets outside Git, avoid
  taking/restoring snapshots of confidential jobs, and keep cloud tools or terminal-forwarding
  clients away from them.

## Reboot and autostart

VM disks live on `/data`. After a reboot, mount the volume first (for example, with
`sudo unlock-data`). Both startup paths require the live firewall guard to pass.

| What triggers startup | Project with autostart on | Project with autostart off |
|---|---|---|
| Autostart service runs after unlock | Starts the VM | Skips the VM |
| Orca or SSH connects to a stopped VM | Starts the VM | Starts the VM |

The [SSH gate](host/msb-ssh-gate) runs `msb ssh serve`, which starts a stopped project
on demand. To keep a project stopped, turn off autostart and disconnect clients that
automatically reconnect before running `agentbox stop NAME`. Offline local jobs use
neither startup path. Start them manually with `agentbox start NAME`.

### Check what started a VM

On the host, compare the autostart list with the current boot's journal.

```bash
./bin/agentbox list
sudo /usr/local/lib/agentbox-guard && echo "Firewall OK"
sudo journalctl -b --utc --no-pager \
  _SYSTEMD_USER_UNIT=agentbox-autostart.service \
  + SYSLOG_IDENTIFIER=msb-ssh-gate
```

`start succeeded for NAME` confirms the service started that VM. A `serve NAME` line
records an SSH request and also appears for running VMs. To verify on-demand startup,
leave Orca disconnected until `agentbox list` shows the project stopped, connect once,
then check that it is running.

### How the host starts projects

Stage 3 and `host/setup-folders.sh` install `~sandbox/.local/bin/agentbox-autostart` and
`~sandbox/.config/systemd/user/agentbox-autostart.service` without enabling boot-time startup.
Once `/data` is mounted and `/usr/local/lib/agentbox-guard` passes, the unlock hook (or a manual
`systemctl --user -M sandbox@ start agentbox-autostart.service`) starts the project names in
`/data/agent-sandbox/msb/autostart`. If `/usr/local/sbin/unlock-data` is absent, setup enables
`agentbox-after-mount.service` for systemd-managed starts of `data.mount`. For manual mounts,
use the manual start command below. Setup refuses to overwrite an unrecognized unlock script.
Running projects are skipped; a failed guard check aborts immediately; an invalid entry or failed
start marks the service failed after attempting remaining entries.

If autostart fails, inspect `agentbox list` and `sudo journalctl _UID="$(id -u sandbox)" -n 30`,
fix the issue, and retry:
```bash
sudo systemctl --user -M sandbox@ start agentbox-autostart.service
```

Agentbox checks both `sandbox-guard.service` and the live nftables JSON (output hook, `sandbox`
UID jump, blocked CIDR set, DNS exceptions, rule order and IPv4/IPv6 drops) before VM creation, starts, exec, copies and
SSH access. If a firewall reload clears the table, run:
```bash
sudo systemctl restart sandbox-guard.service
sudo -n /usr/local/lib/agentbox-guard
```
These entry-point checks do not monitor already-open sessions or direct raw `msb` calls. Listing,
stopping and deleting VMs remain available even if the guard is inactive.

### Optional public DNS for online projects

By default, `sandbox_guard` permits DNS to the host's `systemd-resolved` stub (`127.0.0.53:53`).
This can allow an online VM to resolve internal LAN/tailnet hostnames (connections to private IPs
remain blocked; offline jobs block DNS completely).

To block the host stub for new online projects and template builds, configure a public IPv4
resolver. **Existing VMs that rely on the host stub will lose DNS when the rules reload** until
reconfigured or recreated.

```bash
read -r -p 'Public DNS IPv4 address: ' resolver
printf '%s\n' "$resolver" | sudo tee /etc/agent-sandbox/public-dns >/dev/null
sudo bash host/install-guard-rules.sh &&
  sudo systemctl reload sandbox-guard.service &&
  sudo -n /usr/local/lib/agentbox-guard
```

To restore the default stub exception:
```bash
sudo rm -f /etc/agent-sandbox/public-dns
sudo bash host/install-guard-rules.sh &&
  sudo systemctl reload sandbox-guard.service &&
  sudo -n /usr/local/lib/agentbox-guard
```

## Managing

```bash
agentbox list                      # sandboxes + autostart list
agentbox info NAME
agentbox start|stop NAME
agentbox autostart NAME on|off
agentbox run NAME [cmd...]         # local shell/command as guest user agent
agentbox root NAME [cmd...]        # admin root shell inside (host-only; agents have no sudo)
agentbox root NAME bash -c 'apt-get update && apt-get -y upgrade'   # OS updates inside
sudo -u sandbox -H env MSB_BACKEND=local ~sandbox/.microsandbox/bin/msb ...   # raw msb CLI
```

Guest root is reachable only from the host (`agentbox root`). Remote SSH lands as `agent`, and
root-owned wrappers in `/usr/local/bin` refuse to run `claude`, `codex` or `agy` as `root`
(exit `126`). Use `agentbox run NAME ...` to invoke agent CLIs locally.

There is no unattended-upgrades service inside sandboxes; update existing VMs manually or rebuild
the template regularly for new VMs.

## Backup, restore, delete

```bash
agentbox backup NAME /path/to/backups     # stops briefly, snapshots, exports NAME-<stamp>.msb (+.sha256)
```

Archives include parent template layers (~3 GB self-contained) and **contain agent logins and
deploy keys—store them as secrets.** Requires Python 3.11+ and a private destination directory.
Both archive and checksum are created at mode `0600` before any bytes are written, concurrent
backups of the same VM are prevented via `flock`, and failures clean up staging and restore the
prior running state when safe. The filesystem must enforce private file permissions and support
hard links or Linux `renameat2(RENAME_NOREPLACE)`. Publication refuses to overwrite existing files.

Keep the `.sha256` file alongside the archive when moving it. To restore from the backup directory:

```bash
(
  set -e
  sha256sum -c NAME-DATE.msb.sha256
  stage=$(sudo -u sandbox mktemp /home/sandbox/.microsandbox/restore.XXXXXXXX)
  trap 'sudo -u sandbox rm -f -- "$stage"' EXIT
  sudo -u sandbox tee "$stage" < NAME-DATE.msb >/dev/null
  M="sudo -u sandbox -H env MSB_BACKEND=local /home/sandbox/.microsandbox/bin/msb"
  $M snapshot import restored-NAME --set-head --file "$stage"
  sudo -n /usr/local/lib/agentbox-guard
  $M create --from-snapshot restored-NAME --name NAME --cpus 4 --memory 4G
  agentbox secure-path NAME
)
```

A restored VM keeps the original identity (`hostname`, `machine-id`); do not run the original and
restored copy at the same time.

Delete: `agentbox delete NAME` (requires typing the name). Removes the VM disk and drops it from
autostart; revoke any GitHub deploy key separately. Backup snapshot groups
(`backup-NAME-<creation-hash>`) survive deletion so name reuse starts a separate history; remove
old groups explicitly with `msb snapshot rm --all GROUP`.

## Template builds

Run `./bin/build-template.sh v3` (or a fresh version tag) on the host with `/data` mounted.
New projects continue using the previous template until snapshot verification and atomic archive
export succeed. Existing VMs keep their own independent root disks. To roll back the active
template selector, write the previous group name to `/data/agent-sandbox/templates/current`.

Build steps:
1. Pulls `ubuntu:26.04` and provisions base tooling + unprivileged user `agent` (purging `sudo`).
2. Installs **Claude Code** directly from release artifacts after verifying Anthropic's GPG-signed
   manifest (primary key `31DD DE24 DDFA B679 F42D 7BD2 BAA9 29FF 1A7E CACE`) and binary SHA-256
   before installation or execution.
3. Stages **Codex CLI** with `--ignore-scripts` using a SHA-512-pinned npm verifier, checks npm
   registry signatures, SLSA v1 provenance (OpenAI repo + release tag + digests) and lockfile
   entries for the installed CLI and Linux x64 package. Other platforms may appear in the lockfile.
   Extra installed packages fail verification.
4. Installs **Antigravity CLI** as `agent` in `~/.local/bin/agy` after verifying the pinned
   archive's SHA-512 before extraction.
5. Cleans caches, histories, credentials and SSH material, empties `/etc/machine-id`, installs and
   verifies the root-safe CLI wrappers, creates and verifies the immutable snapshot, exports a
   read-only `.msb` + `.sha256` copy, and atomically updates `current`.

Template names (`tmpl-*`) are reserved and refused as project names.
The builder reserves two host CPUs when possible and uses one to four vCPUs. On failure it
attempts to remove its build VM and staging files. Check any snapshot already created before retrying.

## Security model

| Layer | Enforced by | Covers |
|---|---|---|
| microVM | KVM + libkrun (dedicated guest kernel) | Process and kernel isolation from the host |
| microsandbox network policy | `msb` userspace VMM | Default "public internet only" (LAN, host, private, metadata denied; DNS rebinding protection; no IPv6 route); offline jobs enforce `policy: none` |
| `sandbox_guard` nftables | Host kernel (`meta skuid "sandbox"`) | Independent second fence dropping RFC1918, CGNAT/tailnet, loopback, link-local/metadata, multicast/reserved IPv4 and all IPv6 even if a guest escapes into the VMM |
| Host user `sandbox` | Unix permissions | Unprivileged account, locked password, not in `docker`/`libvirt`/admin groups, sudo restricted to zero-arg `agentbox-guard` |
| Guest user `agent` | Guest kernel | No `sudo`, no privileged groups, root-owned CLI wrappers refuse root execution |
| Remote access | `sshd` `Match User sandbox` + `authorized_keys` `restrict,command=` | Allows only `serve NAME` / `list`; no shell, TTY or forwarding on the host |

Sandboxes never join the tailnet. If your tailnet is shared, restrict who can reach SSH port 22 on
the host.

## Findings and limitations

- **Direct private-IP DNS escapes layer 1; `sandbox_guard` blocks it.** Never run sandboxes without
  the active host nftables guard (enforced at all `agentbox` entry points).
- **Guest root can write into its runtime directory** (`/.msb` →
  `~sandbox/.microsandbox/sandboxes/NAME/guest-state`) without a built-in size limit. It is
  isolated per sandbox, but could fill `/data` if abused.
- **Subscription logins live inside each VM.** A compromised agent inside a project VM can read
  that VM's logins; this is the trade-off for subscription auth over API-key placeholders.
- **No unattended OS upgrades inside VMs** (no `systemd` in guest). Update manually or rebuild the
  template periodically.
- **microsandbox is beta** (v0.8.5, verified via GitHub release attestations). Update deliberately
  and re-run the validation suites after upgrades.
- **Lingered user services:** enabling linger for `sandbox` may start harmless desktop user units
  (e.g. `pipewire`) under `sandbox`; they can be masked if undesired.
- **Socket-less packets in nftables:** `sandbox_guard` matches positively on `meta skuid "sandbox"`
  so kernel-generated socket-less packets (TIME_WAIT ACKs, RSTs, ICMP errors) belonging to other
  host services are never touched.

## Rollback

```bash
sudo bash ~/agent-sandbox/host/rollback.sh   # prompts for DELETE
```

Run as the registered operator. Rollback checks the installation record, account and home identity,
registered files and storage before deletion. If storage was registered, mount `/data` first.
Confirmation deletes the dedicated account and home, registered VM storage **including templates
and credentials**, sudo rules, guard, managed SSH configuration and autostart integration.
Rollback preserves `/data/jobs`, operator-provided `public-dns` and unrelated configuration files.

Stopping `sandbox-guard.service` blocks new starts and access while deliberately keeping the live
nftables table loaded for already-running VMs; disabling it prevents loading at next boot.

## Testing

- **Isolated checks (no sudo, KVM or `/data` needed):**
  ```bash
  ./tests/check
  ```
  Runs ShellCheck plus all isolated shell and Python regression suites (`tests/*.sh`, `tests/*.py`;
  requires `shellcheck`, `jq`, `ssh-keygen`, `util-linux`, and Python 3.11+).
- **Real installer validation** with network access runs via `./tests/validate-installers`
  as an unprivileged user in a provisioned Linux x64 guest. It uses a disposable home and
  verifies all three agents before running their version commands.
- **Live host validation** (on a configured host with `/data` mounted):
  - `./tests/validate-agentbox --restore` tests creation, clone, root-safe wrappers, restart,
    private backup and restore. It leaves two stopped VMs, snapshot groups and a backup archive
    for inspection. Follow the [cleanup steps](#restore-test-cleanup) after a successful run.
  - `./tests/validate-folders` — tests offline local-folder isolation, quota accounting, refusals
    and cleanup using synthetic data.

### Verified on a live host

| Date | What passed with microsandbox 0.8.5 |
|---|---|
| 2026-12-12 | An offline job enforced read-only input, the output quota and network isolation. It refused SSH and backup, rejected a replaced directory on restart and preserved host files after VM deletion. |
| 2026-12-13 | A project created from template v3 cloned a repository and survived restart. Claude Code, Codex and Antigravity ran as `agent`. Their wrappers refused root execution. |
| 2026-12-13 | The backup passed SHA-256 verification. A separate VM restored from the archive contained the unique test file and repository, and all three CLIs ran. Template v3 passed full integrity verification after cleanup. |
| 2026-12-17 | After reboot and volume unlock, the guard passed and the service started the one listed project. A second project with autostart off booted when Orca reconnected over SSH. |

### Restore test cleanup

1. Use `agentbox delete NAME` for each of the two test VMs printed by the test. Keep the
   archive until template verification succeeds.
2. As `sandbox` with `MSB_BACKEND=local`, run `msb snapshot rm --all GROUP` for the
   **backup group first**, then for the **restored group**. Use only the exact
   `backup-check-…` and `restored-check-…` names from this run. The imported group includes
   the parent layer, so removing it first can trigger a dependency error.
3. Run `msb snapshot verify TEMPLATE` as the same user for the template named at creation.
   Check for `Verification: verified` and `Coverage: complete` before deleting the test
   archive and its checksum. If a dependency check fails, keep the archive and inspect the
   groups before continuing.

## Related projects and alternatives

Agentbox is a thin, opinionated host wrapper for **long-lived per-project dev VMs** accessed over
SSH/remote editors and offline local-folder jobs. Depending on your workflow, consider:

- **[microsandbox](https://github.com/superradcompany/microsandbox)** — the `libkrun`/KVM microVM
  runtime Agentbox builds on. Use it directly if you want OCI-based microVMs, SDKs or MCP tools
  without Agentbox's host guard, SSH gate and lifecycle policies.
- **[Firecracker](https://firecracker-microvm.github.io/)** — AWS's lightweight KVM microVM VMM,
  widely used as the low-level building block for multi-tenant sandbox platforms.
- **[Celesto](https://github.com/CelestoAI/celesto)** — Firecracker-based microVM sandbox manager
  with HTTP API/keys, Python/TypeScript SDKs, snapshots and GitHub Actions runner support; well
  suited for ephemeral, API-driven sandboxes and CI workloads.
- **[E2B](https://github.com/e2b-dev/e2b)** — open-source Firecracker sandbox runtime and hosted
  cloud built for programmatic, ephemeral AI code execution.
- **[Incus](https://linuxcontainers.org/incus/) / [libvirt](https://libvirt.org/)** — full VM and
  system-container managers if you prefer standard `systemd` guests, unattended OS upgrades and
  traditional VM tooling over lightweight microVMs.
