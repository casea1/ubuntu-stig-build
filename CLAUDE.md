# Project context for Claude Code

Ansible baseline that builds and STIG-hardens Ubuntu 24.04 boxes. Two deployment
profiles matter most: `development` (engineering workstation) and `ai` (a
two-node self-hosted AI stack). Boxes provision themselves via `ansible-pull`
from this repo — there is no control node.

Start with `README.md`, then `docs/`. Do not duplicate those here.

## Layout

| Path | What |
|---|---|
| `local.yml` | the playbook `ansible-pull` runs -- **24.04 only** (asserts `noble`) |
| `legacy.yml` | the `legacy` profile: Ubuntu **22.04** VMs being decommissioned. Audit rules (add-only, `it-audit`), DCSA banner, the check scripts, weekly scan, and code-server where a VM opts in (`dev_code_server_enabled`; it runs dev_tools' own code-server task files, so those must stay Ansible-2.10-safe and spell paths from `playbook_dir`; extensions only if a 24.04 box's `/opt/vscode-extensions` is copied in, linked `--code-server-only`), RDP + XFCE where a VM opts in (`it-xrdp check` names what the jammy mirror lacks first; never edits sesman.ini/PAM, and in xrdp.ini only the login screen's ls_* keys -- no restart), and hand-run admin commands (`legacy_scripts`; never it-domain or it-set-classification; `it-repair fix` limited to codeserver/rdp/units there) -- and nothing else. `it-pull` picks it from the profile; first run is `tools/legacy/bootstrap.sh` (procedures §4.4e). Written for 22.04's Ansible **2.10**. Never touches PowerStrux |
| `bootstrap.sh` | what an operator runs on a fresh box |
| `it-pull` (`roles/it_scripts/files/pull.sh`) | what an operator runs on an EXISTING box. `it-pull` = light (no apt, no scan, no container touched), `full`, `scripts`, `ai`, `status` (incoming commits + files), `log`, `load` (adopt a baseline carried in on media; air-gapped boxes). `check` exists but Ansible check mode skips command probes and can report the OPPOSITE of the truth (it decided ASP-2 was not Pro-attached); `status` is the reliable preview |
| `group_vars/all.yml` | nearly all configuration and profile gating |
| `roles/` | one role per concern (`ai_compose`, `ai_stack`, `usg_harden`, `local_accounts`, …) |
| `roles/ai_compose/files/stacks/<stack>/compose.yaml` | the per-service Docker stacks, deployed to `/opt/stacks/<stack>/` |
| `/opt/docker` (`docker_assets_dir`) | build contexts + the dormant consolidated compose. Was `/opt/it/docker`, which no non-admin could traverse (`/opt/it` is `root:sudo 2770`); not `/opt/stacks`, which Dockge presents one-stack-per-subdirectory. Nothing LIVE is served from here -- every stack's `fips_off`, `.env`, `nginx.conf` and `prometheus.yml` sit in its own `/opt/stacks/<stack>/` and are mounted relatively |
| `docs/` | operator + IA documentation |

## Working conventions

- **Push to `main` immediately** unless there's a real reason not to. That is the
  owner's standing instruction, not an assumption.
- **Never commit secrets.** Passwords are auto-generated per box into
  `/etc/stig-build/*.pw` and rendered into each stack's root-only `.env`. Compose
  files use `${VAR:?set in .env}` so a missing value fails loudly. This repo was
  public until recently — treat anything ever committed as compromised.
- **Docs are three files, and that is deliberate.** `procedures.md` is steps,
  `reference.md` is tables, `compliance.md` is for assessors. Eight overlapping
  documents drifted (build.md still described the retired `stig_harden` role and
  the wrong report path). Add to the right one of the three rather than starting
  a fourth.
- **Comments earn their place.** Compose files were deliberately trimmed to ~9%
  comments. Keep a comment only if removing it would let someone break something
  (the FIPS carve-out, the docling mount trap, PersistentConfig). Do not restate
  the YAML or narrate history.
- **A routine pull no longer scans.** It used to run three full benchmark
  evaluations (`usg audit` in `usg_harden`, again in `usg_remediate`, and
  `oscap xccdf eval` in `scap_scan`) plus a checklist build, every time.
  `usg_audit_on_pull` / `scap_scan_on_pull` (both `build`) hold those to a box's
  first build; evidence otherwise comes from the weekly `oscap-scan.timer` and
  `it-stig run`. The `usg_harden`-stage audit is skipped whenever
  `usg_remediate` will re-audit. Role tags `packages` and `scripts` exist
  alongside `ai-runtime`/`ai-gpu`; `it-pull` is the only place the skip-tag
  strings are written down. `scripts` covers `it_scripts` AND `powerstrux`, so
  `it-pull scripts` ships `it-powerstrux` and its offload too.
- **The deployment profile is persisted in `/opt/it/site.yml`**, loaded above
  `group_vars` by `local.yml`'s pre_tasks. It has to be: `group_vars` defaults
  to `development`, so any `ansible-pull` without `-e deployment_profile=` used
  to rebuild an EMI laptop as a development box -- silently turning off USB
  storage, the dta carve-out and the camera/mic lockdown. ASP-2 was found that
  way. `bootstrap.sh` writes it; `it-pull --profile <name>` sets and persists
  it, and refuses to run when it cannot determine one.
- **CI runs the repo's own checks** (`.github/workflows/checks.yml`): the
  `tools/check-*` scripts -- including two roles installing one command and an
  unquoted `when:` that YAML turns into an always-true mapping -- YAML parsing,
  `local.yml` under ansible-core 2.16 (noble's) and `legacy.yml` under Ansible
  2.10, and shellcheck errors. Run them locally before pushing.
- **Verify before asserting.** Several bugs here came from plausible-sounding
  assumptions. Check the actual file, the actual package, the actual box.
- **Profile gating** is computed in `group_vars` (`is_ai`, `is_emi`,
  `emi_classified`, …). "All profiles except emi-unclass" is a real pattern — see
  `local_auto_audit_enabled`.

## Gotchas that have already caused outages

1. **Docker bypasses ufw.** Published container ports are DNAT'd before ufw's
   INPUT chain, so ufw rules do **not** filter them. Confirmed on dev-ai2:
   port 5000 was absent from ufw and still reachable from the LAN. `DOCKER-USER`
   is empty. MLflow is protected by an nginx allow-list instead; every other
   published port is still effectively open on the LAN.
2. **Ansible overwrites on-box edits.** Every file `ai_compose` places is a plain
   `copy`/`template` — `compose.yaml`, `.env`, `fips_off`, dashboards. Only
   `.oikb.yaml` is preserved (`force: false`). A hand-edit on a box is lost on the
   next pull, and if `ai_compose_deploy` is true the container is recreated too.
   For a genuine per-box exception use `compose.override.yaml`, which nothing
   manages.
3. **The FIPS carve-out.** The host runs a FIPS kernel; vLLM and Docling images
   have no FIPS OpenSSL provider and abort at startup. They bind-mount a
   `fips_off` file over `/proc/sys/crypto/fips_enabled`. The host stays FIPS.
4. **Docling's models are baked into its image**, with runtime downloads
   disabled. Mounting a volume over its model cache **hides** them and docling
   crash-loops. To add a model, mount its own subdirectory, never the parent.
5. **Image tags are pinned**, so `docker compose pull` is not an update. Patching
   a container means editing the tag in this repo. See `docs/procedures.md` §4.
6. **Volumes are external**, so `docker compose down -v` cannot delete model
   weights or databases. Also means Postgres keeps its original password on an
   existing volume regardless of the env var.
7. **Open WebUI RAG settings are `PersistentConfig`** — env seeds a *fresh*
   database only. On an existing box they must be changed in the UI.
8. **Stacks behind a `profiles:` tag read "n/a" in Dockge.** That is correct
   behaviour for the run-and-exit tools, not a fault.

- **Two offloads, deliberately.** `/etc/cron.weekly/audit-offload` (`it-offload`)
  carries the **auditd** trail and nothing else -- that is the AU-4 artifact an
  assessor opens. The PowerStrux reports go out through `it-powerstrux offload`,
  which builds one folder per ISO week (`/opt/ia/powerstrux-offload/<YYYY>-W<nn>/`:
  report + run logs + `PowerStruxLAConfig.txt` + a sha256 `MANIFEST.txt` naming
  host/profile/baseline) and copies it to an SMB share. Do NOT merge them by
  adding `/opt/_AuditFiles` to `usg_audit_offload_extra`: that stage copies
  files with `cp -p` in a glob loop, so a directory logs "unreadable", and the
  two schedules are unrelated so it can run before the week's report exists.
  The new one is ordered instead -- `powerstrux-audit.service` has
  `Wants=powerstrux-offload.service` and the offload is `After=` it, so it
  starts when the audit FINISHES however long that took, and still runs when
  the audit failed. Its settings are written to BOTH
  `/etc/stig-build/powerstrux-offload.conf` (immediate) and `/opt/it/site.yml`
  (survives the pull); the share password only ever reaches the 0600
  `powerstrux-offload.cred`. Windows auth is a three-way choice because
  `mount.cifs` wants different things: `domain=<AD domain>`, `domain=<the file
  server's own name>` for a LOCAL account, or guest.

- **The FPGA toolchains are scaffolding-only, deliberately.** `fpga_tools`
  (development profile only) installs the 24.04-correct deps, i386 multiarch,
  the ncurses-5 symlinks, `/usr/tmp` 1777, the RHEL CA path, udev rules and the
  `/etc/profile.d` environment. It NEVER installs or writes into Vivado or
  Libero: they are interactive, authenticated, ~150 GB, and baked into the
  image. The tree-touching fixes are `it-fpga fixup`, a command run once after
  an install, not a pull task. Four things not to undo:
  1. `vivado_env` / `libero_env` use UNDERSCORES. `/etc/profile.d/*.sh` is
     sourced by **dash** for `sh` logins and dash rejects a hyphen in a function
     name -- it passes an interactive bash test and breaks every `sh -l`.
  2. Licences come from a FlexLM **server**; `it-fpga license --server` writes
     both `/etc/profile.d/*.sh` and `site.yml`. A LOCAL daemon is a systemd unit,
     never a line in an env script -- that starts one daemon per shell, which is
     the "stale lmgrd on the port" the vendor guides work around instead of fix.
  3. udev is `MODE="0660"` + group, not the vendors' `0666`. And **USBGuard
     blocks the cable before udev names it** -- `it-usb enroll` is the step
     people miss.
  4. `dialout`/`plugdev` are in BOTH `local_groups` and
     `local_users_common_groups`. They must be created in `local_groups`
     because `local_accounts` runs long before `fpga_tools` and
     `user: append:false` FAILS on a group that does not exist yet.
  5. The STIG's `umask 077` means a sudo-run vendor installer builds a
     ROOT-ONLY tree (0700/0600), so engineers get "Permission denied" on
     settings64.sh and it looks like a failed install. `it-fpga fixup` does
     `chmod -R a+rX`; `it-fpga status` detects it. Never launch the tools with
     sudo to work around it -- root has no Xauthority cookie for the user's
     RDP session and the GUI then fails on X11 instead. See trap 29.
     Access is by GROUP (`fpga_tools_access_group`, `sentry`): root owns the
     trees, the group reads and executes, nobody else reads them, nobody
     modifies them. The pull enforces it with ONE stat per tree and only
     recurses when wrong. Nothing needs to be writable inside a tree.
  6. **Libero versions sit SIDE BY SIDE** (`fpga_libero_versions`), each in
     `Libero_SoC_<v>`; `libero` is the default, `libero-<v>` each one. Every
     "the Libero tree" assumption in the role and `it-fpga` is a loop now --
     a new one must be too. Trap 46.
  7. The i386 list is a WISH. Ubuntu publishes only a curated i386 subset on
     24.04, several vendor-listed libraries cannot be installed, and ONE
     unresolvable name fails the whole apt transaction -- that stopped a pull
     on dev-14 and took the 64-bit half with it. The role probes with
     `apt-get -s install` and installs what resolves; the 64-bit list stays
     strict. Use `apt-get -s`, NOT `apt-cache policy`: policy answers "has a
     candidate", which is not "can be installed", and that mistake cost a
     second failed pull on dev-13. See traps 26 and 27.
  i386 multiarch is written up as an approved deviation in `compliance.md`.

- **VS Code extensions are shared, not copied.** One store in
  `/opt/vscode-extensions`; users hold symlinks, `/etc/skel` holds the same so
  `useradd` stays instant. The old `/etc/skel` seeding was a real 3.0 GB /
  27,395-file copy per account (65 s per `useradd`) and is off. A user's own
  real directory is never replaced by a link. VS Code loads from
  `extensions.json`, NOT by scanning, so the shared manifest travels with the
  links -- `it-vscode verify` asks the editor rather than the filesystem, and
  `it-vscode copy <user>` is the fallback if a version rejects it.
- **Engineers use Remote-SSH from Microsoft's desktop VS Code; code-server is
  OPT-IN PER BOX** (`dev_code_server_enabled`, off by default). Coder's build,
  not Microsoft's -- Open VSX only, so no Pylance/C++/C# Dev Kit. `.deb` from
  the offline repo. main.yml imports `code_server.yml` when on and
  `code_server_retire.yml` when off, EVERY pull -- never "remove only on the
  pull that turned it off". The firewall vars are `_csfw_*` because dev_tools
  set_facts a per-user `_cs_port` that outranks task vars (it opened the range
  at one user's port).
  `it-vscode-server stage <folder>` installs one read-only server per version in
  `/opt/vscode-server/<commit>` and links each `sentry` member's `~/.vscode-server`
  (the pull re-links, so new members are covered). Five things not to undo:
  1. **Links are made AS THE USER** (`runuser`). Root creating or deleting paths
     in a home the user controls follows any symlink they planted there.
  2. **`code-<commit>` must be a FILE** (the CLI). The guide that circulates
     unpacks the server into a folder by that name; Microsoft's installer tests
     it with `[ -f ]`, so that fails and tries to download. Trap 12af.
  3. **Do not build a browser version.** `serve-web` loads every webview from
     `*.vscode-cdn.net`, compiled in, and the webview page enforces a hashed
     hostname. Tested to the end in a real browser; trap 12af has the proof.
  4. **Every PC must run exactly the staged version** (`update.mode: none`).
  5. **`~/.vscode-server/bin/<commit>` is a real folder of per-entry links,
     never a link to `/opt`.** Microsoft's installer creates its lock file
     inside it; in the read-only copy that fails as `AlreadyInProgress` on
     every connection. Found by running the installer itself -- trap 12af.
     And never tell anyone to "Kill VS Code Server on Host" after linking: on
     Linux it is `rm -rf ~/.vscode-server/bin`. Kill first, then link.
  A started IDE outlives its owner's session (`dev_code_server_linger_all`, on
  for everyone who claims a port) and stops itself after
  `dev_code_server_idle_timeout_minutes` (60) -- written only if the installed
  code-server lists `--idle-timeout-seconds`, because an unknown config key stops
  it starting. compliance.md "code-server after logout" is the AC-12 note. And
  never put a still-installed command in `it_scripts_retired_links`: it_scripts
  runs after dev_tools, so `it-codeserver` was deleted on every pull for weeks.
  The removal had to be written as its own always-on task: the old install file
  was imported only WHEN ENABLED, so its "remove when disabled" tasks -- and the
  ufw range -- could never run. Watch for that shape elsewhere.

- **`aiops` access is `it-aiops`, run by hand; the pull only mirrors it.** The
  group MANAGES the AI stack: the owner has accepted read + write on EVERYTHING
  under `/opt/stacks` and `/opt/docker`, `.env` included, plus default ACLs so
  new files are covered. Their edits to managed files still only last until
  the next `it-pull ai` (gotcha 2). The one exception is private keys, and it is
  not a policy choice: an ACL entry shows in the mode as `0640`, and OpenSSH
  then refuses the key -- a grant on magpie's `./ssh` would break its git sync
  live, with no container restarted. The rule lives in `aiops.sh`, which
  `ai_ops_access.yml` runs from the checkout so the two cannot drift.

- **`it-ai-backup` is read-only against the stack, and must stay so.** It finds
  every running Postgres container by image name and `pg_dump`s each database
  over the container's own socket (not pgbouncer), tars the data volumes in its
  `VOLUMES` list, and REFUSES to start if that could leave under 20 GB free --
  a full disk is the one way a backup can take Docker down. `verify` restores
  into a throwaway `--network none` container of the same image (`--pull
  never`). Nothing stops a container; restoring INTO a live one is a documented
  manual step (procedures.md §5.12), never a command. Weekly runs are OPT-IN per node (`it-ai-backup schedule on`); a scheduled run sends over SFTP only when `dest` is set up.

- **XFCE is an RDP-only option (`rdp_desktop: xfce`, `it-desktop`).** Four
  things not to undo (trap 12aj): the ONE panel sits on the LEFT edge because the
  classification banner owns top and bottom; the screen lock is
  `xfce4-screensaver` locked with `unlocked="root"` -- `locked="*"` is NOT a
  wildcard in xfconf and silently locks nothing; `52it-rdp-desktop` names the
  session program outright because `startxfce4` and `gnome-session` tie at
  x-session-manager priority 50; and `56it-session-env` must not give an XFCE
  session GNOME's identity. The scan reads only GNOME's lock keys, so it passes
  either way -- compliance.md "XFCE sessions and AC-11" is the evidence.

- **Never restart `xrdp-sesman` on a live box.** Every session it is managing is
  orphaned by the restart: the per-session processes are reparented to init and
  keep running, and the new sesman comes back with an empty table. The next RDP
  login by any of those users then dies a second after authentication --
  `gnome-session-binary: WARNING: Session manager already running!`, because ONE
  GNOME session per user is a hard limit and the orphan still owns
  `org.gnome.SessionManager` on that user's bus. A pull changing `sesman.ini`
  used to do exactly this to a room full of people. The handler now defers while
  sessions are live and leaves `/run/xrdp-sesman-restart-pending`; sesman reaps
  orphans on start (`it-rdp sweep` as `ExecStartPre`); `it-rdp status/sweep/reset`
  is the operator side. **needrestart does it too**: after any `apt install` that
  upgrades a library sesman uses, Ubuntu restarts it -- a hand-run install of the
  AD join packages logged a test box off. `/etc/needrestart/conf.d/50-it-no-session-restart.conf`
  (remote_desktop and legacy) exempts `xrdp*` and `accounts-daemon`. `DisconnectedTimeLimit` is **ignored** unless
  `KillDisconnected` is true -- the timeout alone does nothing, and it only ever
  reaches sessions sesman still knows about.

- **On a FIPS box, an SMB mount with NTLM cannot work.** NTLMv2 is built on
  HMAC-MD5; FIPS removes MD5 from the kernel crypto API, so the cifs client
  cannot allocate the transform. Confirmed on dev-14 against a share that
  exists with correct credentials: `Could not allocate shash TFM 'hmac(md5)'`
  then `Error -2 during NTLMSSP authentication`. The session setup fails with
  **ENOENT -- the same errno a MISSING SHARE returns** -- so it presents as a
  wrong share name or a bad password and is neither. `it-smb test` warns before
  it tries and names it if it happens. **Both offloads are affected**
  (`it-offload` carries the AU-4 auditd trail; `it-powerstrux offload` carries
  the reports), because both mount with a credentials file. The remedy is
  `sec=krb5` after an AD join -- and for an unattended job with nobody logged
  in, a machine keytab and `kinit -k`, not a credentials file. Not built yet.
  **GUEST IS NOT A WAY ROUND IT EITHER, and that belief cost a week.** `guest`
  alone only means "send no username or password" -- the client still performs
  whatever session setup `sec=` asks for, and every default here said
  `sec=ntlmssp`, so guest failed for the same reason a credentials mount did.
  Forcing `sec=none` (which both offloads and `it-smb` now do for guest) looked
  like the fix and is not: **SMB2/3 carry even an anonymous session over
  NTLMSSP.** Tested at every dialect against the deployed server on 2026-09-16.
  **The transport that works today is SFTP**, on both offloads --
  `powerstrux_offload_transport: sftp` and `usg_audit_offload_sftp_enabled` --
  with a per-box ECDSA P-384 key (NOT ed25519: FIPS-mode OpenSSH refuses it,
  and FIPS is on for every profile but emi-unclass), a pinned host key, and a CREATE-ONLY service
  account on the far side. `docs/procedures.md` "Getting the PowerStrux reports
  to the auditors" has the Windows ACLs. `sec=krb5` after the AD join remains
  the SMB answer, if SMB is ever wanted again.

## Open threads

- **Both offloads now travel over SFTP, and SMB is effectively dead here until
  the AD join.** Guest + `sec=none` was the plan and it does not work on FIPS
  (see above, tested 2026-09-16), so `it-offload` and `it-powerstrux offload`
  both grew an sftp transport instead. What that leaves open is operational,
  not architectural: each box needs its own key generated and its public half
  installed on the drop box, the far-side ACLs have to be create-only or the
  boxes can read each other's evidence, and **nothing rotates those keys**.
  `sec=krb5` after the AD join is still the better answer if the site would
  rather have a share; the unattended half of that is unbuilt (`kinit -k` from
  a machine keytab before the mount, `sec=krb5,cruid=0`, and a keytab refresh
  that survives a machine-password rotation). `it-smb test --krb5` already
  covers the interactive case.

- **RDP has no fast path on this fleet, and it is a version problem, not a
  settings problem.** `xrdp_encoder_create()` builds no encoder unless the
  client offers RemoteFX/H.264 **and** says connection type LAN (0x06) **and**
  bpp >= 24; Windows 11's mstsc stopped advertising RemoteFX, and noble ships
  xrdp 0.9.24, which has no GFX/H.264 to replace it. So every session runs the
  legacy bitmap path single-threaded, and lowering the client's "quality" makes
  it worse -- that byte IS the gate. Trap 12i has the whole chain. Two real
  fixes, both non-trivial: build xrdp 0.10.x (GFX + H.264) for the offline
  repo, or move to `gnome-remote-desktop` (already in noble at 46.3, Wayland,
  AVC444) -- which replaces the whole xrdp login path this repo hardens, PAM
  stack, banner and session reaping included. Not started.

- **Rotate the leaked credentials.** The old pgvector password, Open WebUI
  session key, and MLflow password were committed while the repo was public.
  Scrubbed from the working tree, still in history. An `it-rotate-secrets`
  script (new password + `ALTER USER` on the live DB + `.env` + recreate) was
  proposed and not written.
- **`DOCKER-USER` firewall rules** in `ai_firewall`, so the ufw policy actually
  applies to published ports. This is the systemic fix for gotcha 1.
- **Unpinned custom images.** `hfcli` (pip `--upgrade`), `repomix` (npm latest)
  and `oikb` (`git clone` with no ref, plus `sed` patches against specific
  upstream lines) are not reproducible. `openwiki` is pinned via
  `ARG OPENWIKI_VERSION` and is the pattern to follow.
- **Models track HF `main`** with no revision pin; a re-fetch can change weights
  silently. An incomplete gpt-oss download already caused a garbage-output bug.
- **`auto_audit` has no job.** The scheduled OpenSCAP scan runs as **root** (via
  `it-oscap` + a systemd timer) precisely because `auto_audit` is locked and
  cannot sudo unattended. If nothing else needs the account, dropping it from
  `sudo` is the least-privilege end state.
- **USBGuard is on for every profile including EMI.** The initial policy is
  generated from attached devices, so the built-in keyboard is always
  authorised; peripherals are enrolled with `it-usb enroll`.
- **GRUB password is inert until a hash is vaulted** — `grub_password_pbkdf2` is
  still the CHANGEME sentinel, so the role skips. Activate with `it-grub hash`
  (fleet) or `it-grub set` (one box); check with `it-grub status`. This matters
  more here than usual: LUKS is TPM-sealed to PCR 7 only, which does not measure
  the kernel command line, so without the GRUB password physical access → root
  shell on decrypted data.
- **openwiki generation** is wired to System 1's vLLM but has never produced a
  real wiki. Getting the repo into `/work` and publishing output where the viewer
  reads it is still a manual three-step.
- **granite-docling VLM** is not deployed; it needs a custom docling image with
  the weights baked in. `external_granite_vision` is not a valid preset name.
- **The AI nodes were adopted AS-BUILT on 2026-09-21; the repo's compose files
  now match them.** Captured with `it-baseline` + `it-stack-diff --full` while
  both boxes were at `05d3096` (22 commits behind main). All 15 shared stacks
  were rewritten from the boxes and verified semantically identical, and two
  stacks that existed only on dev-ai2 were added: **`vllm-reranker`** (:8004,
  wired into Open WebUI as `RAG_RERANKING_ENGINE=external`) and **`magpie`**
  (git-repo harvesting that feeds oikb through the shared `magpie_artifacts`
  volume). `open-webui` gained an **nginx sidecar** that is now the only thing
  publishing :3000 and :8050.
  **What the adoption did NOT resolve, and must not be forgotten:**
  1. **CLOSED.** The two sidecar configs are now templated:
     `openwebui-nginx.conf.j2` (allow-list from `ai_openwebui_allow_cidrs`) and
     `magpie-config.yaml.j2` (force:false, like `.oikb.yaml`). `env.j2` also
     renders magpie's seven variables, which it did not before -- so a pull
     would have overwritten dev-ai2's `.env` and silently dropped magpie's
     entire configuration (gotcha 2). Verified: every variable both boxes carry
     is now rendered.
     **STILL OPEN here: `mlflow/nginx.conf` DIVERGES and the pull overwrites the
     box's copy.** The repo's template resolves the upstream through Docker DNS
     (`resolver 127.0.0.11` + a variable) precisely because mlflow runs 5
     replicas; the box replaced it with a literal `upstream` block, which nginx
     resolves ONCE at startup and never again -- so a recreated replica becomes
     a black hole rather than being re-resolved. The repo's version is the
     better one, but the next `it-pull ai` changes that box's behaviour without
     anyone asking for it. Decide deliberately.
  2. **Images.** magpie's Dockerfile EXISTS -- in the architects' deployment
     repo (`docker/deployed/system-2/magpie/Dockerfile`, per their 2026-09-08
     image audit), just not vendored here, so THIS repo cannot rebuild it.
     Their audit builds `magpie:latest` / `oikb:latest` while the boxes pin
     `magpie:9.19.26` / `oikb:0.3.6-RG`, so its build commands produce tags the
     stacks do not ask for. oikb IS
     buildable and its BASE is pinned (`FROM ghcr.io/open-webui/oikb:0.3.6`);
     what is unpinned is the `git clone` of the patch source layered on it, and
     the repo tags the result `oikb:latest` while the stacks ask for
     `oikb:0.3.6-RG`. The exited container on dev-ai2 is running `oikb:latest`,
     so the pinned tag has never actually been used -- recreating oikb fails
     outright unless that tag exists locally.
     Note what "local" means: `oikb`, `magpie`, `mlflow`, `hfcli`, `openwiki`
     and `openwiki-view` have NO registry prefix, so Docker resolves them as
     Docker Hub official images, which do not exist. They are not pointing at
     the internet -- they resolve from that box's local image store or fail.
  3. **`oikb` and `magpie` both publish 8082.** They cannot both run.
  4. **`docling` lost `restart: unless-stopped`** -- it does not survive a
     reboot -- and also lost `DOCLING_SERVE_ENABLE_REMOTE_SERVICES` /
     `ALLOW_CUSTOM_VLM_CONFIG`.
  5. **`prometheus` writes to an anonymous volume** (metrics discarded on
     recreate) -- STILL OPEN. The config half is **CLOSED (2026-09-22)**: the
     mount is now the relative `./prometheus.yml`, so the file ansible renders
     is the file prometheus reads, and the asset root moved off
     `/opt/it/docker` to `/opt/docker`. Applying it needs
     `docker compose up -d` on that stack -- a reboot does not. See
     procedures.md §5.9.
  6. **`vllm-gptoss` hardcodes `192.168.1.110`** in two places, so `it-set-ip`
     cannot renumber it -- `it-set-ip` now REPORTS this rather than silently
     missing it (trap 12y). It also dropped `--override-generation-config`.
  7. **Postgres is on the LAN twice**: System 1's `pgbouncer` and System 2's
     mlflow `pg-bouncer` both publish `5432:5432`, and a published port cannot
     be filtered by ufw (gotcha 1). mlflow's DB password also lost its
     `:?set in .env` guard, so an unset var is now an EMPTY password.
  8. **`vllm-vision` is stopped** while Open WebUI still lists
     `192.168.1.110:8003` as a chat endpoint, and its `logging:` block is
     nested under `deploy:`, where compose ignores it.
  9. **`openwiki` / `openwiki-view` are in the repo and on NEITHER box**, though
     they predate the boxes' baseline. A pull will create them.
  10. `/opt/stacks/ai` and `ai-system1`/`ai-system2` are stale pre-split dirs.
      `/opt/stacks/ai` is a symlink to the retired `/opt/it/docker`; both are
      removed by hand in procedures.md §5.9, not by the pull -- the live
      `grafana/prometheus.yml` in there was hand-made and is the one file this
      repo cannot regenerate.
  11. **CLOSED -- `vllm-gpt-oss-20b` is now in the repo** (:8005, alias
      `chat-llm-20b`, gptq-quantised, its own external `gpt-oss-20b` volume).
      It was running on dev-ai2 and absent from the capture taken minutes
      earlier, so it was created in between. Two things it brought with it:
      - **RESOLVED 2026-09-21.** The live container was labelled
        `vllm-gptoss-20b` while the file said `vllm-gpt-oss-20b`, so compose in
        that directory could not see what it had created. It has since been
        recreated and the label now matches the directory; a project/directory
        sweep across every container on both nodes comes back clean.
      - **System 2's GPU: the arithmetic says full, the card says 64%.**
        MEASURED 2026-09-21: 31,666 of 49,140 MiB in use on dev-ai2 with the
        20B, reranker, embed and docling all running -- about 17.5 GB free.
        The caps sum to 1.00 (0.45 + 0.10 + 0.45) yet nothing is near its
        share, so vLLM is not reserving the full fraction of total memory
        here. An earlier version of this file called the card "fully booked"
        on the arithmetic alone; the measurement disproves it, and the
        start-order worry that followed from it was overstated.
        What remains true: docling still has NO cap, so its share is whatever
        is left rather than something reserved; and `vllm-vision` (exited,
        stored cap 0.35) would take a third of the card if anyone started it.
        `restart: unless-stopped` will NOT bring it back on reboot -- that
        policy skips containers stopped deliberately -- so the risk is a
        person, not a power cycle. dev-ai1 for comparison: 2 GPUs at
        42,128 / 49,140 MiB each, matching vllm-server's 0.85.
  13. **THE DOCUMENTED LLM ROUTING IS NOT WHAT THE BOX DOES.** The architects'
      DEPLOYMENT_SUMMARY / DEPLOYMENT_DIAGRAM (2026-09-21) describe MLflow as a
      MANDATORY gateway -- every chat request going Open WebUI -> MLflow
      (S2:5000, 5 replicas behind nginx) -> vLLM. Open WebUI's actual config is:
      `OPENAI_API_BASE_URLS: http://chat-llm:8000/v1;http://${SYSTEM2_ADDR}:8003/v1`
      No :5000 anywhere, so **MLflow is not in the chat path at all** -- and
      their own older IMPLEMENTATION_SUMMARY (2026-09-15) agrees, calling vLLM
      a "direct connection" and MLflow "available but not in LLM request path".
      The three documents contradict each other; the box matches the older one.
      Two things follow:
      - **`vllm-gpt-oss-20b` is unreachable.** It is documented as the
        light-task model behind MLflow, it is running, it holds 45% of a
        contended GPU, and nothing is configured to send it a request.
      - **The second chat endpoint is a stopped service.** `:8003` is
        vllm-vision, which is deliberately down -- so Open WebUI offers a model
        that cannot answer.
      Do not "fix" either by editing compose until the architects say which
      architecture is the real one; it is a design question, not a typo.
  14. **Some findings were answered by the architects' docs, and the answers
      change them:**
      - prometheus reading `/opt/it/docker/grafana/prometheus.yml` is
        DELIBERATE and documented on their side. **Settled 2026-09-22 in favour
        of the managed file** -- the mount is now `./prometheus.yml` and the
        asset root moved to `/opt/docker`, because the absolute path meant a
        renumber updated a file nothing read and prometheus kept scraping the
        old address. This goes AGAINST their documented design, so tell them;
        it is a reversible one-line mount change if they object. The ANONYMOUS
        VOLUME is a separate fault, still open, and appears in none of their
        docs.
      - The 8082 collision is box drift from their own design, which puts oikb
        on **8081** and magpie on 8082. Putting oikb back is the fix.
      - The GPU rebalance was DESIGNED but never applied: their docs say embed
        should drop to ~40% and docling sit at ~5%, while the box still has
        embed at 0.45 and docling with no cap at all.
      - docling's `docling-models` volume being declared and NOT mounted is
        CORRECT (gotcha 4), even though their docs describe it as mounted.
        Do not "fix" it.
  12. **CONFIRMED CLEAR, do not re-raise:** both `oikb:0.3.6-RG` and
      `oikb:latest` exist on dev-ai2, so recreating oikb works. And the audit
      rules are fine -- `it-checklist` item 6 PASSES on both nodes at 60 of 65
      loaded. The "68" in an earlier version of this file was stale.
  The per-stack detail is in `docs/reference.md` -> "AI nodes -- as-built".

- **The audit-rule gap WAS fleet-wide, and the cause is found (2026-08-28).**
  This was recorded here as ASP-2-specific on the strength of dev-ai1 loading
  60 of 68 rules; that reading was wrong. dev-13 showed the same 1-of-68 with
  auditd NOT immutable, and `augenrules --load` named it:
  `Syscall name unknown: kexec_load` / `error in line 6`. Line 6 was this
  repo's own `71-reboot.rules` b32 line. **Syscall names are per-architecture**
  -- the i386 table calls entry 283 `sys_kexec_load`, only x86_64 calls it
  `kexec_load` -- and **auditctl stops at the first rule it cannot apply**, so
  one bad name left the other 67 rules unloaded while every file-based OVAL
  still passed. A box showing more than 1 loaded was running rules from an
  earlier boot under `-e 2`, not succeeding.
  Fixed: names are now resolved against the box's own tables before the rule is
  written. Two things to know if you touch this:
  1. `ausyscall <arch> <name>` is NOT a valid oracle -- it fuzzy-matches and
     exits 0 for `b32 kexec_load`, which auditctl rejects. Test for an EXACT
     match in `ausyscall <arch> --dump`.
  2. The same abort happens for a watch on a path that does not exist. USG
     watches `/var/log/sudo.log` (UBTU-24-500010) and nothing created it, so it
     was the next line the load would have died on. `usg_remediate` now creates
     it and points sudo at it.
  `it-checklist` item 6 checks for both faults read-only and names them.
- **Offline apt is half-solved.** The main archive is covered: `offline_repo` +
  `it-repo` carry a repo tree in on media and point apt at
  `/srv/repo` over `file://` (standalone/EMI only -- the dev/ai fleet uses the
  ADM-Toolkit's HTTP repo server). `it-repo load` auto-detects the media,
  mirrors only the box's own release (the ADM media carries jammy AND noble),
  copies packages additively on name+size and the `dists/` indexes last with
  `--checksum --delete`, and both it and the role now list every pocket the tree
  carries -- `noble-security` is a separate suite, and listing only `noble` meant
  a box could hold every security `.deb` and still report "0 to upgrade". Two
  things remain: the carried repo is **unsigned** (`Trusted: yes`; set
  `offline_repo_signed_by` if the builder ever signs it), and **Ubuntu Pro / ESM
  packages are still not reachable** offline. The BASELINE half is solved
  separately by `it-pull load`, which adopts a `git clone --mirror` carried in
  on the same media (`/srv/baseline.git` + `REPO_URL` in `pull.conf`). It is
  admin-only on purpose -- the baseline runs as root on the next pull -- so on
  EMI the DTA copies it off the media and the admin loads it.

## Docs

| Doc | For |
|---|---|
| `docs/procedures.md` | **the takeover doc.** Every task as numbered steps: build, deploy, patch, scan, recover |
| `docs/reference.md` | lookup: traps, `it-*` commands, paths, config vars, AI ports/volumes, software inventory |
| `docs/compliance.md` | IA / DCSA posture, the org checklist, POA&M, STIG-checklist generation |
