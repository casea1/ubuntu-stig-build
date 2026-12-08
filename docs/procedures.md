# Procedures

Every task, as numbered steps. Find the scenario, follow the steps.

- Commands run **on the box** unless it says otherwise. `it-*` commands self-elevate with `sudo`.
- **Warning:** lines mark the places where skipping a step has cost us a box. There are only a few.
- Facts (ports, paths, volumes, config variables) are in [reference.md](reference.md). Assessor material is in [compliance.md](compliance.md).

---

## 0. What can this box do?

```bash
it-help                  # every it-* command on this box, one line each
it-help it-clamav        # one command's full options
it-help --all | less     # everything
```

It reads the commands from what is actually installed, so an EMI laptop lists `it-vulnscan`, an AI node lists `it-ai`, and neither shows the other's tooling. No list to keep in step.


## Contents

| | |
|---|---|
| **[1.0 Imaging checklist](#10-imaging-checklist-follow-in-order)** | the whole build as numbered steps, no background |
| **[1. Build a box](#1-build-a-box)** | fresh install → hardened, from nothing |
| **[2. Deploy a box](#2-deploy-a-box)** | passwords, GRUB, going classified, air-gapping |
| **[3. Routine operations](#3-routine-operations)** | health, checklists, scans, transfers, USB |
| **[4. Patching](#4-patching)** | connected, air-gapped, ClamAV, the local apt repo |
| **[5. AI stack](#5-ai-stack-ai-profile)** | `ai` profile only |
| **[6. Recovery](#6-recovery)** | when something is broken |

---

# 1. Build a box

## 1.0 Imaging checklist (follow in order)

Every step to take one machine from a USB stick to a working, hardened
workstation. No background — the sections after this one explain the why.

**Have ready:** the right Ubuntu 24.04 USB (**Server** for `development` and `ai`;
**Desktop** for `emi` and `emi-unclass`) · Ubuntu Pro token · a LUKS passphrase
(write it down, it is the only disk recovery key) · the hostname for this
machine · the Xilinx and Libero installers, copied in over WinSCP at step 25.

> **The technician-facing version of this checklist** — profile-split, with the
> hardening verification written out and a common-issues section — is
> `tools/kb/imaging-guide.html`, for pasting into a ServiceNow Knowledge
> article. Keep the two in step: this section is the source, that file is what
> the service desk reads.

### A. Firmware

1. Power on, enter BIOS/UEFI setup.
2. **Boot mode: UEFI** (not Legacy/CSM).
3. **Secure Boot: ON.**
4. **Disable deep sleep** (S3 / suspend-to-RAM). Vendors name it *Block Sleep*,
   *Deep Sleep Control*, or a *Sleep Mode* set to *Windows/S0ix* rather than
   *S3*. A machine that suspends to RAM keeps the disk key in memory while it
   sits there, and this build locks and unlocks at boot rather than across a
   suspend.
5. **Set a BIOS/UEFI administrator password** and record it on the build sheet.
   Without it, anyone can re-enable deep sleep, turn off Secure Boot, or boot
   the machine from their own USB.
6. Set boot order to the USB stick. Save and exit.

### B. Install Ubuntu

> **Server or Desktop?** `remote_desktop` runs `when: is_development`, and it installs
> GNOME, GDM and xrdp and switches to `graphical.target` — so a **Server** base ends up
> with a full GUI on `development`. On `emi`/`emi-unclass` that role never runs and
> nothing else installs a desktop, so those two need the **Desktop** installer. `ai` is
> headless Server. An EMI box built from the Server ISO has no desktop and no step in
> the build adds one.

7. Boot the USB and start the install. On Server take the network offer; the box needs
   it in section C.
8. Set up the disk. Different wording, same result — one encrypted LVM disk:
   - **Server:** *Guided storage configuration* → *Use an entire disk*, tick *Set up
     this disk as an LVM group* and *Encrypt the LVM group with LUKS*.
   - **Desktop:** *Installation type* → *Erase disk and use LVM*, tick *Encrypt the new
     Ubuntu installation*.
9. Enter the LUKS passphrase. Use the temporary imaging passphrase and write it
   on the build sheet. It is rotated at deployment with `sudo it-luks-passwd`,
   which asks for the current one and then the new one; LUKS keyslots are
   independent, so the TPM auto-unlock slot is untouched and the box keeps
   unlocking itself at boot. (`it-luks-rebind` is for a *stale TPM binding*
   after Secure Boot or firmware moved PCR 7, and is not needed after a
   passphrase change.) **Losing the passphrase with the TPM binding also gone
   is unrecoverable** — either one alone is survivable.
10. Admin account name: **`overlord`** — exactly this, lower case. It is
   `dev_tools_user`, the account the build treats as the OS-install admin;
   naming a person here gives that machine's tooling to an account the build
   does not expect. Do not use a personal account name.
11. Computer name: the hostname for this machine (Server calls it *your server's
    name*). Never `ubuntu`. On Server, accept the **OpenSSH server** offer — it is how
    you reach the box, and what WinSCP connects to at step 25.
12. Finish, remove the USB, reboot, log in as `overlord`. A Server build lands at a
    text console with no desktop; that is correct here, section C installs it.
13. Connect to the network and leave it connected until section D is complete.

### C. Build

14. Open a terminal. Trust the lab CA:

```bash
sudo curl -fsSLo /usr/local/share/ca-certificates/lab-root-ca.crt \
  http://git.asplab.com/lab-root-ca.crt
sudo update-ca-certificates
```

15. Start the build:

```bash
curl -fsSL https://git.asplab.com/ASPLAB/ubuntu-stig-build/raw/branch/main/bootstrap.sh \
  | sudo bash
```

16. Paste the **Ubuntu Pro token** when asked (nothing appears as you type).
17. Enter the **LUKS passphrase** when asked, to enable TPM auto-unlock.
18. Watch it. This takes a long time; a quiet log is normal.

```bash
sudo journalctl -u stig-build -f
```

19. Wait for `stig-build` to report `active (exited)`:

```bash
systemctl status stig-build
```

### D. Check before rebooting

> Do not skip. If login is broken and you reboot, recovery needs a live USB.

20. Leave your terminal **open**. Open a **second** terminal and run both:

```bash
sudo -v
sudo pam-auth-check
```

21. Both must pass. If either fails, stop and escalate — do not reboot.

22. Reboot:

```bash
sudo reboot
```

23. Log back in. You should see the DCSA banner at the login screen. Confirm:

```bash
sudo it-status
uname -r                              # ends in -fips
cat /proc/sys/crypto/fips_enabled     # 1
```

### E. Accounts

24. Set a password for each account that will be used on this machine:

```bash
sudo passwd overlord
sudo passwd adam_kabat_adm
```

Repeat for every `_adm`, `_aud` and `_dta` account this machine needs.
`sudo it-adduser` adds anyone not already listed.

### F. Xilinx (Vivado)

25. Copy the installers into `/opt/it/installers/` — WinSCP over SFTP from the
    file server, signed in as `overlord`. Use the **offline** installers; the web
    ones download during setup and will not work on a deployed machine. Then:

```bash
sudo chmod a+rx /opt/it/installers/*.bin
```
26. Generate the AMD token (needs an AMD account, and internet):

```bash
sudo /opt/it/installers/xsetup/xsetup -b AuthTokenGen
```

27. Start the install. It runs about an hour:

```bash
sudo it-fpga install xilinx
sudo journalctl -u xilinx-install -f
```

### G. Libero

28. Prepare, then follow what it prints:

```bash
sudo it-fpga install libero
```

29. Run the installer **as yourself, without sudo**, using the exact command it printed.
30. In the installer: install to `/opt/microchip/Libero_SoC_2025.1`, IP vault
    `/opt/microchip/common`, type **Full**, and **decline** the post-install script.
31. When it finishes:

```bash
sudo it-fpga fixup
```

### H. Finish

32. Point at the license server:

```bash
sudo it-fpga license --server 1702@licsrv
```

33. Plug in each programmer cable and authorize it:

```bash
sudo it-usb enroll
```

34. Record the machine on the HW/SW list. Generate the inventory, then read
    the two values off it:

```bash
sudo it-inventory
cat /opt/it/inventory-$(hostname -s).txt
```

    Copy onto the HW/SW list:

    a. **Service tag** — under *System*. The serial on the sticker; on Dell
       this is the service tag.
    b. **Disk serial numbers** — under *Storage*, the `SERIAL` column. Record
       one per drive, including the model and size beside it. On a machine
       with more than one drive, all of them.
    c. The hostname and the MAC address, if your list has columns for them.

    Re-run `sudo it-inventory` after the final reboot — it is also what
    `it-checklist` item 16 looks for, and the file it writes is what an
    assessor is shown.

35. Final check — everything should read OK:

```bash
sudo it-fpga status
sudo it-checklist
```

**If a step fails, stop and escalate. Do not skip a step to keep going.**

---

## 1.1 Decide these first — they cannot be changed later

| Decision | Why it is now-or-never |
|---|---|
| **UEFI + Secure Boot ON** | TPM auto-unlock seals to PCR 7, which is meaningless without Secure Boot. Firmware setting. |
| **LUKS full-disk encryption** | Installer-only. Cannot be added afterwards without reinstalling. |
| **Hostname** | Tied to log and audit identity. On the `ai` profile it also picks the node role (`dev-ai1` / `dev-ai2`). |
| **Admin account name** | Must match `dev_tools_user` in `group_vars/all.yml` (default `austin_case_adm`). A mismatch creates a *second*, locked account and gives it the group memberships instead of your login. |

Partition layout is **not** now-or-never for compliance — separate `/var`, `/home` etc. are a RHEL-derived org item, not an Ubuntu STIG rule (see [compliance.md](compliance.md)). Lay them out if you want them; nothing fails without them.

## 1.2 Install Ubuntu 24.04

1. Boot the 24.04.x installer in **UEFI** mode. Desktop for `development`/`emi`/`baseline`, Server for `ai`.
2. Set **Secure Boot = ON** in firmware.
3. Choose **"Erase disk and use LVM"** and tick **"Encrypt the new Ubuntu installation."** Set a strong LUKS passphrase.
4. **Record the LUKS passphrase and keep it.** It is the disk's only recovery key. TPM auto-unlock keeps it as the recovery keyslot; it never replaces it.
5. Create the admin account named **exactly** what `dev_tools_user` says (default `austin_case_adm`).
6. Set a unique hostname. Not `ubuntu`.
7. Connect to the internet and leave it connected for the whole build.

## 1.3 Trust the lab CA

Once per target, before anything can be fetched:

```bash
sudo curl -fsSLo /usr/local/share/ca-certificates/lab-root-ca.crt \
  http://git.asplab.com/lab-root-ca.crt
openssl x509 -in /usr/local/share/ca-certificates/lab-root-ca.crt -noout -fingerprint -sha1
```

Confirm the fingerprint is `03:DD:DD:55:C6:34:F5:8F:2D:1B:6B:25:D2:ED:73:93:54:A8:AE:F9`, then:

```bash
sudo update-ca-certificates
```

Skipping this gives `SSL certificate problem: unable to get local issuer certificate` on the next step.

## 1.4 Run the build

One command. Pick the profile:

```bash
B=https://git.asplab.com/ASPLAB/ubuntu-stig-build/raw/branch/main/bootstrap.sh

curl -fsSL $B | sudo bash                              # development (default)
curl -fsSL $B | sudo PROFILE=ai bash                   # AI server
curl -fsSL $B | sudo PROFILE=emi bash                  # EMI, classified-capable
curl -fsSL $B | sudo PROFILE=emi-unclass bash          # EMI, unclassified only
curl -fsSL $B | sudo PROFILE=baseline bash             # harden an already-built box
```

It prompts, hidden, for:

- the **Ubuntu Pro token** (or set `PRO_TOKEN=`, or pre-place it in `/etc/ubuntu-advantage/pro-token`);
- the **LUKS passphrase**, to bind TPM auto-unlock. Press Enter to skip.

**Every switch goes between `sudo` and `bash`**, as `NAME=value`, space-separated. A fully worked example — EMI, token supplied non-interactively, audit-only first pass, from a mirror:

```bash
curl -fsSL https://git.asplab.com/ASPLAB/ubuntu-stig-build/raw/branch/main/bootstrap.sh \
  | sudo PROFILE=emi \
         PRO_TOKEN=C1abcdEFGH23ijklMNOP \
         HARDEN=0 \
         REPO_URL=https://git.example.com/ASPLAB/ubuntu-stig-build.git \
         BRANCH=main \
         bash
```

| Switch | Values | Effect |
|---|---|---|
| `PROFILE` | `development` \| `ai` \| `emi` \| `emi-unclass` \| `baseline` | Which build. Default `development` |
| `PRO_TOKEN` | your Ubuntu Pro token | Supply it non-interactively instead of being prompted |
| `HARDEN` | `0` | Install everything, skip the disruptive `usg fix`. Omit for a normal run |
| `REPO_URL` | a git URL | Build from a mirror |
| `BRANCH` | a branch name | Default `main` |

> A token on the command line lands in your shell history. Prefer the prompt, or pre-place it in `/etc/ubuntu-advantage/pro-token` (`0600`, root-owned) and omit `PRO_TOKEN` entirely.

The build runs **detached** as the systemd unit `stig-build`, because hardening restarts GDM mid-run and would kill a foreground job.

## 1.5 Watch it

```bash
sudo journalctl -u stig-build -f
systemctl status stig-build        # "active (exited)" = success
```

Expect a long run — dozens of packages, the `/opt/eng-venv` build, a ~175 MB SCAP datastream, a full OpenSCAP evaluation. Watch the log rather than assuming a hang.

**`oscap` exit code 2 is not a failure.** It means the scan ran and some rules failed, which is expected.

## 1.6 Verify auth BEFORE you reboot

> **Warning.** Hardening rewrites PAM. A broken auth stack found *after* reboot, with no session open, needs a live USB to recover. ASP-2 lost an afternoon to exactly this.

With your current session still open, open a **second** terminal and confirm:

```bash
sudo -v                                  # sudo still works
sudo pam-auth-check                      # can common-auth authenticate at all?
```

Only reboot once both pass.

## 1.7 Collect the reports while still online

```bash
ls /opt/ia/usg/          # usg audit: HTML + XCCDF
ls /opt/ia/oscap/build/  # OpenSCAP: HTML report, ARF, STIG-Viewer XML
```

Copy them off now. The SCAP content download needs internet; afterwards scans run offline against the on-box datastream.

## 1.8 Reboot, then confirm

```bash
sudo reboot
```

After reboot:

```bash
sudo it-status            # everything at a glance
sudo it-checklist         # the org checklist, one line per item
cat /proc/sys/crypto/fips_enabled   # 1 on the profiles that enable FIPS
```

You should reach a GDM login showing the DCSA banner.

## 1.9 AIDE finishes on its own

AIDE's database is built by a one-shot timer ~5 minutes after first boot, not during the run. So the build-time scan reports "Build and Test AIDE Database" as a finding. Confirm later and re-scan:

```bash
systemctl list-timers aide-init.timer
ls -l /var/lib/aide/aide.db
sudo it-oscap
```

## 1.10 Re-running the build — `it-pull`

Safe and idempotent — Ansible applies only the delta. After changing anything in the repo:

```bash
sudo it-pull            # the light path. This is the one you want almost every time.
```

No URL, no tags, no `systemd-run`. It reads the repo and branch off the box's own
`ansible-pull` checkout (falling back to `https://git.asplab.com/ASPLAB/ubuntu-stig-build.git`),
runs detached as a transient unit so an RDP or GDM restart cannot kill it mid-run, and
follows the output. Ctrl-C stops watching, not the run.

| Command | What it runs | Reach for it when |
|---|---|---|
| `sudo it-pull` | config, `it-*` scripts, hardening re-assert. **No apt, no image builds, no scan, no container touched** | a config change, a new or fixed script — nearly always |
| `sudo it-pull scripts` | the `it_scripts` role alone | shipping a script fix, fastest path |
| `sudo it-pull full` | the above **plus** packages/images **plus** a fresh `usg audit` and SCAP scan | a package list changed, or you want evidence now |
| `sudo it-pull ai` | light **plus** the Docker/compose stacks | deliberately updating an AI node's containers (§5.8) |
| `sudo it-pull check` | `--check --diff` | rarely. See the warning below — check mode can report the **opposite** of the truth |
| `sudo it-pull status` | nothing that changes the box | "is this box behind, and what's coming?" — the commit comparison plus the **exact incoming commits and the files they touch** |
| `sudo it-pull log` | nothing | the last run's output, or follow one in progress |

**Neither `light` nor `full` touches Docker.** Both skip `ai-runtime` and `ai-gpu`, so an
AI node takes STIG, audit and script updates with its containers left alone — §5.8's
manual command is now just `sudo it-pull`. `it-pull ai` is the deliberate opt-in.

**A routine pull no longer scans.** It used to run three full benchmark evaluations —
`usg audit` in `usg_harden`, `usg audit` again in `usg_remediate`, and `oscap xccdf eval`
in `scap_scan` — plus a checklist build, every time. Evidence now comes from a box's
**first build**, the **weekly `oscap-scan.timer`**, and **`sudo it-stig run`** on demand.
That is `usg_audit_on_pull` / `scap_scan_on_pull` in `group_vars/all.yml` (`build` by
default, `always` restores the old behavior), so a plain `ansible-pull` gets the same
treatment; `it-pull full` passes `always`.

> **`it-pull check` is not a reliable preview, and `status` is.** Ansible's check
> mode does not run commands, so a task that *reads* state with a command gets no
> answer — and the play can then conclude the opposite of the truth. On ASP-2 the
> `pro status` probe was skipped, the play decided the box was not Ubuntu
> Pro-attached, and `desktop_hardening`'s safety assert stopped the run with
> "this box is NOT Pro-attached". The box was attached the whole time; nothing was
> changed. The read-only probes that gate that decision are now marked
> `check_mode: false` so they run for real, but the playbook is not check-clean
> end to end and is not claimed to be. **For "what would this pull change", use
> `sudo it-pull status`** — it lists the actual incoming commits and the files
> they touch, which is the question you were asking.

### The deployment profile, and why it has to be persisted

`group_vars` defaults `deployment_profile` to `development`. `bootstrap.sh` overrides it
with `-e` for the build and — before 2026-09-01 — **nothing carried it forward**. So *any*
later `ansible-pull` without that `-e` rebuilt an EMI laptop as a development workstation:
USB storage off, the `dta` carve-out gone, the camera/mic lockdown gone. Nothing announces
it. ASP-2 was found in exactly that state, a USB DVD reader that would not appear being the
first visible symptom.

The profile now lives in **`/opt/it/site.yml`**, which `local.yml` loads above `group_vars`,
so every path builds the box the same way — `it-pull`, a hand-typed `ansible-pull`, the
`stig-build` timer. `bootstrap.sh` writes it at build time.

```bash
sudo it-pull --profile emi      # set it and pull; persists to /opt/it/site.yml
sudo it-pull status             # shows the profile and whether it is persisted
```

| | |
|---|---|
| Precedence | `--profile` → `PROFILE=` in the environment → `/opt/it/site.yml` → what the last run recorded |
| Changing it | prints what changes and makes you **type the new profile name back**. Going to or from `emi` changes USB storage, the `dta` carve-out, the camera/mic lockdown, the firewall service set and the installed application set — treat it as a rebuild and use `it-pull full` |
| Cannot determine one | `it-pull` **refuses to run** rather than proceed on the default |

> **`--profile`, not `PROFILE=`.** The script self-elevates with `sudo -- "$0" "$@"`, and
> sudo's `env_reset` drops the variable on the way through — so `PROFILE=emi it-pull`
> silently does nothing. `sudo PROFILE=emi it-pull` does work and is still honoured, but the
> flag is the form that cannot be got wrong.

**Recovering a box that was already reprofiled by accident.** Its on-disk `it-pull` is the
old one, so it cannot fix itself. Run the long form once — it applies the right profile
*and* installs the current scripts:

```bash
sudo sh -c 'printf "\ndeployment_profile: emi\n" >> /opt/it/site.yml'
sudo systemd-run --unit=stig-reprofile --collect --wait \
  ansible-pull -U https://git.asplab.com/ASPLAB/ubuntu-stig-build.git -C main \
  -i localhost, local.yml -e deployment_profile=emi
```

No `--skip-tags`: a profile change is a rebuild, and the application set differs. Watch it
with `sudo journalctl -u stig-reprofile -f`, and reboot afterwards.

**Overrides.** `REPO_URL=... BRANCH=... sudo -E it-pull` for one run, or put `REPO_URL=` /
`BRANCH=` in `/etc/stig-build/pull.conf` permanently — a box built from a mirror keeps
using that mirror.

Reboot afterwards for anything that needs it.

The long form still works, and `bootstrap.sh` is still what a *fresh* box runs:

```bash
sudo systemd-run --unit=stig-build --collect \
  ansible-pull -U https://git.asplab.com/ASPLAB/ubuntu-stig-build.git -C main -i localhost, local.yml \
  -e deployment_profile=emi
```

---

# 2. Deploy a box

## 2.1 Set passwords on the org accounts

Accounts ship **locked** — they exist but cannot log in. Set passwords per machine at deploy, never in a gold image:

```bash
sudo passwd overlord
sudo passwd austin_case_dta
sudo passwd adam_kabat_adm      # ... and _aud, _dta
sudo passwd pj_bates_adm        # ... and _aud
sudo passwd zac_mccamant_adm    # ... and _aud, _dta
```

Ten accounts, listed in `local_users` in `group_vars/all.yml`.

## 2.1b Set the address, DNS and time source before the box moves

Stage this in the lab, so the machine is on the right subnet the moment it is
plugged in at the other site. `it-net` writes the config and applies nothing
until you say so — `netplan apply` on the interface you are connected over
drops the session.

```bash
sudo it-net                       # what is set now, and where each piece comes from

sudo it-net ip 10.0.5.11/24 --gateway 10.0.5.1 --dns 10.0.5.2,10.0.5.3 --search asplab.local
sudo it-net ntp 10.0.5.2
```

Then apply. Over SSH use `netplan try`, which rolls itself back if the link
goes away:

```bash
sudo netplan try                  # safe over SSH
sudo it-net apply                 # immediate; asks first
```

Other forms:

| Command | Effect |
|---|---|
| `it-net dns 10.0.5.2 --search asplab.local` | nameservers only; keeps the current address |
| `it-net dhcp` | back to DHCP on the default-route interface |
| `it-net ip ... --iface ens4f0np0` | a box with several NICs — pick one explicitly |

**What survives a pull.** `/etc/netplan/99-it-net.yaml` is ours and no role
touches it. NTP is different: `usg_remediate` rewrites `chrony.conf` from
`usg_chrony_servers` on every run, so `it-net ntp` writes **both** the live
`chrony.conf` and `usg_chrony_servers` in `/opt/it/site.yml`. Set the time
source any other way and the next pull reverts it.

**Resolver `options` cannot go in netplan.** Netplan has no field for them. Under
NetworkManager set them on the connection instead — `it-net status` says so when
it finds any in `resolv.conf`:

```bash
nmcli con mod <name> ipv4.dns-options 'timeout:2,attempts:3'
```

## 2.2 Set the GRUB bootloader password

Closes the only remaining `high` finding. This matters more than the severity suggests: LUKS is TPM-sealed to PCR 7, which does **not** measure the kernel command line — so without a GRUB password, physical access means a root shell on decrypted data.

**One box:**

```bash
sudo it-grub set        # prompts twice, applies immediately
sudo it-grub status     # confirm
```

**The whole fleet:**

```bash
sudo it-grub hash                                    # prints the PBKDF2 token
ansible-vault encrypt_string '<token>' --name 'grub_password_pbkdf2'
```

Paste the `!vault` block over `grub_password_pbkdf2` in `group_vars/all.yml`, push, re-run the build (§1.10), reboot.

Normal boot stays password-free — every menuentry is `--unrestricted`. The password is needed only to *edit* an entry.

## 2.3 Take a box classified (EMI)

```bash
sudo it-goclassified
```

It machine-checks Secure Boot, FIPS, the GRUB password, LUKS, base-image accounts, whether any interactive password still dates from imaging day, radios, USBGuard, and **whether antivirus actually detects** — then asks you to attest the things the OS cannot see (BIOS admin password, boot order, LUKS rotation, TPM re-seal, media removed).

The record goes to `/opt/ia/goclassified/<host>-<timestamp>.txt`. Exit 0 only when nothing failed and nothing is left open.

`sudo it-goclassified --report` runs the machine checks without the attestation prompts.

## 2.4 Air-gap the box

In this order:

1. Collect every report (§1.7).
2. Stage anything that needs the internet — SCAP content is already on disk; the ClamAV scanner image is not:
   ```bash
   sudo it-clamav image-save /mnt/usb      # on a connected box
   ```
3. Decide about the provisioning pull. `stig-build.timer`, if enabled, tries to reach the forge every run and will fail forever on an isolated network:
   ```bash
   systemctl is-enabled stig-build.timer
   sudo systemctl disable --now stig-build.timer
   ```
4. Disconnect.
5. Load what you staged, and confirm antivirus still detects:
   ```bash
   sudo it-clamav image-load /mnt/usb
   sudo it-clamav test          # must PASS
   ```

## 2.5 Install the FPGA toolchains (development)

The baseline installs **everything around** Vivado/Vitis and Libero SoC — the
24.04-correct dependencies, i386 multiarch, the compat shims, udev rules for the
programmer cables, the system-wide environment, and the license server. It does
**not** install the toolchains themselves: both are interactive, authenticate
against a vendor account, and Xilinx alone is ~150 GB. Bake them into the image.

```bash
sudo it-fpga            # what is installed, license, cables -- start here
```

> **The development profile is CPU-only.** Vivado, Vitis and Libero do not use a
> GPU, and `xorgxrdp` is a software X server — an RDP session renders on the CPU
> whatever card is fitted. A proprietary NVIDIA stack on one of these boxes is
> patch surface with no benefit, and if it was installed by hand against a
> `-generic` flavour it is not even loading (trap 39). Remove it:
> ```bash
> sudo apt purge '~nnvidia' && sudo apt autoremove
> ```
> The console falls back to nouveau, which is what was already driving it.

### What is manual, and what the pull does

Everything below the line is done for you on every `ansible-pull`. Everything
above it is a person, once per box (or once on the golden image).

| Step | Xilinx | Libero |
|---|---|---|
| Stage the installer in `/opt/it/installers` | ✔ `.bin` | ✔ `.bin` (**not** the `.sh`) |
| Build the compat libraries | — | ✔ `sudo it-fpga compat build` |
| Hand the directory over | — | ✔ `sudo it-fpga install libero` |
| Run the installer | ✔ `sudo it-fpga install xilinx` (batch, unattended) | ✔ GUI, **as yourself, no sudo** |
| Take the tree back | ✔ `sudo it-fpga fixup` | ✔ `sudo it-fpga fixup` |
| JTAG cable drivers (no cables plugged in) | ✔ path printed by `fixup` | — |
| Point at the license server | ✔ `sudo it-fpga license --server <port>@<host>` (both vendors at once) | ✔ same command |
| ─────────── | ─────────── | ─────────── |
| 24.04 dependencies, i386 multiarch | pull | pull |
| ncurses-5 symlinks, `/usr/tmp` 1777, RHEL CA path | pull | pull |
| udev rules for the programmer cables | pull | pull |
| `/etc/profile.d` environment + `vivado`/`vitis`/`libero` commands | pull | pull |
| App-grid tiles | pull | pull |
| `root:sentry`, group read+execute on the tree | pull | pull |
| Shared IP vault modes | — | pull |

Two of the manual steps are easy to skip and both fail confusingly:
`it-fpga compat build` is **per box** (the pull creates the directory empty), and
`it-fpga fixup` is what makes the install usable by anyone other than the person
who ran it. `sudo it-fpga status` reports the state of both.

```bash
sudo it-fpga status     # says which of the manual steps is still outstanding
sudo it-fpga check      # ldd on vivado + Microchip's own checker, translated
```

### Install once, image, deploy

Do this on the golden box, not on twelve workstations. The web installers pull
from AMD's and Microchip's CDNs and are the first thing a filtering proxy
breaks; the **SFD** (single-file download) installer is the reliable route.

Install to **`/tools/Xilinx`** and **`/opt/microchip`**, root-owned — the pull
creates both, empty. The vendors' guides tell you to install under `$HOME` to
dodge permission problems; that is single-machine advice. On a shared
workstation it means every engineer installs their own 30+ GB copy and the
second one to log in gets nothing.

**Xilinx runs under `sudo`; Libero must not.** Xilinx has a batch mode, so root
never needs a display and the tree lands root-owned. Libero has no response file
— its GUI has to run, and a GUI cannot run as root over RDP (see below).
`sudo it-fpga install libero` hands the directory over for the install and
`sudo it-fpga fixup` takes it back, which is how Libero still ends up
root-owned without root ever drawing a window.

> **If your versions differ from the defaults**, set them before the pull or the
> environment scripts point at paths that do not exist:
> ```yaml
> # /opt/it/site.yml  (or group_vars for the whole fleet)
> fpga_xilinx_version: "2024.2"
> fpga_libero_version: "2025.1"
> ```
> `sudo it-fpga status` tells you when a tree is not where it is expected.

**Do it once by hand, then automate the rest of the fleet.** Once a config
exists there is nothing interactive left:

```bash
# on the box you installed by hand:
sudo it-fpga install --save-config       # captures /root/.Xilinx/install_config.txt

# on every other box: stage the .bin in /opt/it/installers, then
sudo it-fpga install xilinx
journalctl -u xilinx-install -f
```

It finds the installer in `/opt/it/installers` or on attached media, extracts
it, and runs the batch install under **`systemd-run`** — so it survives a
dropped SSH session, a closed terminal and a logout, records an exit code, and
logs to the journal. A `tmux` session that vanished is exactly how the first
attempt on this fleet ended with nobody able to say whether it had finished.

Commit the saved config as `roles/fpga_tools/files/xilinx-install_config.txt`
and every box installs the same modules and device families — which is the
difference between a 40 GB install and a 150 GB one.

The by-hand path, for the first box:

```bash
# Xilinx -- needs root to write /tools/Xilinx
sudo ./FPGAs_AdaptiveSoCs_Unified_*_Lin64.bin

# scriptable, if you would rather not click through it
./FPGAs_AdaptiveSoCs_Unified_*_Lin64.bin --noexec --keep --target ~/xsetup
cd ~/xsetup && ./xsetup -b AuthTokenGen && ./xsetup -b ConfigGen
sudo ./xsetup --agree XilinxEULA,3rdPartyEULA \
     --batch Install --config ~/.Xilinx/install_config.txt --location /tools/Xilinx
```

> **Do not run Xilinx's `installLibs.sh`.** It uses 22.04 package names
> (`libasound2`, `compat-openssl10`) and fails on Noble. The role has already
> installed what it was trying to install. Same for Microchip's post-install
> script.

> **Run the installer under `sudo`, then fix the permissions.** The STIG sets
> `umask 077`, so an installer running as root creates its entire tree `0700`
> directories and `0600` files. Every engineer then gets *"Permission denied"*
> on `settings64.sh` — which looks exactly like a broken install and is not.
> `sudo it-fpga fixup` repairs it; `sudo it-fpga status` detects it, and the
> pull corrects it on its own from then on.

### Libero

Libero has no batch response file, so its GUI has to run — and it must **not**
run as root. `sudo` drops `DISPLAY` and `XAUTHORITY`, and root has no X cookie
for your session, so a `sudo`-launched installer dies with *"could not connect
to display"* however good the rest of the command is. `xhost +SI:localuser:root`
is not the answer either: it opens your display to root for everything else too.

```bash
sudo it-fpga install libero      # hands /opt/microchip to you, prints the command
```

Then run what it prints, **as yourself, no sudo**, in your desktop session:

| Installer field | Value |
|---|---|
| Installation directory | `/opt/microchip/Libero_SoC_2025.1` |
| Common IP vault | `/opt/microchip/common` |
| Installation type | **Full** — and decline the post-install script it offers |

Both fields matter. The installer defaults **both** to `~/microchip`, and the
vault is the one people leave alone: left in a home directory, every engineer
downloads their own copy of every IP core and none of them can see each other's.

> **"No write permission for the selected directory."** The pull re-asserts
> `root:root` on `/opt/microchip` every run, so an `ansible-pull` between
> `it-fpga install libero` and the installer takes the handover back. Run
> `sudo it-fpga install libero` again, then re-enter the path in the dialog so
> it re-checks — it validates when the field loses focus, not on **Continue**.

```bash
sudo it-fpga fixup               # takes the tree back
```

`fixup` **chowns** to `root:sentry` and applies `g+rX,o-rwx`, so nothing is left
owned by whoever happened to install it. Until you run it, `/opt/microchip` is
writable by you — which is the point, and also why it is not optional.

> **If the app-grid tile never appears**, the tree shape probably changed.
> 2025.1 moved the binaries from `<install dir>/Libero/bin64/` to
> `<install dir>/Libero_SoC/Designer/bin64/`, and every probe in the role used
> the old path — so a correct install read as "not installed" and no launcher
> was created. Confirm where they actually landed and set
> `fpga_libero_designer_dir` if it differs again:
> ```bash
> find /opt/microchip/Libero_SoC_2025.1 -maxdepth 5 -type f -name libero
> ```

> **Do NOT run the two post-install scripts the installer offers.**
> `check_linux_req.sh` reports in RPM names on a Debian box — `sudo it-fpga
> check` runs the same checker and translates it. `fp6_env_install` writes
> vendor udev rules at `MODE="0666"`, world-writable device nodes; the pull
> already covers those cables (`1514` FlashPro, `0403` FTDI, `03fd` Xilinx
> Platform Cable, `1443` Digilent) at `0660` with a group. Check with
> `sudo it-fpga cables` — if a programmer does not appear it is almost always
> USBGuard, not udev, and `sudo it-usb enroll` is the missing step.

> **Run the `.bin`, not the `.sh`.** The `.sh` is Microchip's OS gate — it
> prints `System OS NAME=Ubuntu` and stops, because Libero is supported on
> RHEL/CentOS only. The `.bin` is the actual installer and runs fine on 24.04.
> Nothing is wrong with the download.

> **`libpng15.so.15: cannot open shared object file`** is a different problem
> with the same shape, and there is no apt answer: noble ships libpng16, and
> libpng 1.5 → 1.6 was an **ABI break** (the structs became opaque), so a
> symlink onto libpng16 is *not* the ncurses situation — it links and then
> misbehaves, which is worse than failing at load.
>
> ```bash
> sudo it-fpga compat build      # builds libpng15 from upstream source into
>                                # /opt/microchip/compat/lib -- private to Libero
> sudo it-fpga compat            # what is built, and what is still missing
> ```
>
> **Per box, and `install libero` now does it for you.** The compat directory is
> created *empty* by the pull, so on a box that has never built them the
> installer dies at load with no window and nothing to read. Since the installer
> binary needs libpng15 itself — not just the tools it installs — `sudo it-fpga
> install libero` builds them first and only then prints the command to run.
> The two above are the manual path, and what to run if the build fails.
>
> It needs `gcc`/`make` and a download. **Air-gapped:** carry
> `libpng-1.5.30.tar.gz` in, and see `it-fpga compat build --source`.
>
> To run the **installer** with it, before the environment scripts exist:
> ```bash
> cd /opt/it/installers
> env LD_LIBRARY_PATH=/opt/microchip/compat/lib ./Libero_SoC_2025.1_online_lin.bin
> ```
> `env VAR=...`, not `sudo -E`: sudo strips `LD_*` unconditionally, so `-E`
> looks like it passes the variable and does not (trap 31). And no `sudo` at
> all here — this is the GUI installer, which needs your X cookie.
>
> It goes in a directory only Libero sees, on its `LD_LIBRARY_PATH`. **Never a
> symlink or a foreign `.deb` in `/usr/lib`** — that puts an unmaintained
> libpng in front of every program on the box. `it-fpga compat` then runs `ldd`
> against the Libero binaries and names anything still missing, so you find the
> whole set at once rather than one failed launch at a time.

> **`libxcb-cursor.so.0: cannot open shared object file`** means the pull has
> not run since that dependency was added. Libero 2025.1's installer is Qt6 and
> its xcb platform plugin needs `libxcb-cursor0` before it draws anything.
> `sudo it-pull full` fixes it for good; `sudo apt install libxcb-cursor0`
> unblocks you now.

Then the fixes that touch the vendor tree — a command, not a pull, because
Ansible never writes into a 150 GB install unattended:

```bash
sudo it-fpga fixup      # removes Libero's bundled RHEL libstdc++, and tells
                        # you where the Xilinx cable drivers are
sudo it-fpga check      # ldd on vivado + Microchip's own checker, translated
```

`fixup` **renames** the bundled `libstdc++.so.6` rather than deleting it, so it
can be put back. Without that, `libero_bin` dies with *GLIBCXX_3.4.30 not found*
— Noble's `libicuuc.so.74` needs a newer C++ runtime than the RHEL one Libero
ships.

The Xilinx JTAG cable drivers must be installed with **no cables plugged in**,
so `fixup` prints the command rather than running it.

### A second Libero version (e.g. 2026.1 beside 2025.1)

Each release gets its own tree and both stay usable: a project opened in a
newer Libero is migrated and will not open in the old one again, so engineers
need to keep the old version until their projects move (trap 46).

1. **Check the licence first.** The FlexLM server's licence must cover the new
   release, and 2024.2 onwards needs FlexLM **11.19** daemons on the server.
   A licence that is too old lets Libero start and then refuses to build.
2. List both in `/opt/it/site.yml`, then pull:
   ```yaml
   fpga_libero_version: "2025.1"              # what plain `libero` runs
   fpga_libero_versions: ["2025.1", "2026.1"]
   ```
   ```bash
   sudo it-pull
   ```
3. Copy the offline installer to `/opt/it/installers/` and hand the directory
   over. The version comes from the file name, so it installs **beside** 2025.1:
   ```bash
   sudo it-fpga install libero --bin /opt/it/installers/Libero_SoC_2026.1_offline_lin.bin
   ```
   It prints the install directory (`/opt/microchip/Libero_SoC_2026.1`) and
   says so in yellow if it would replace an existing tree. The IP vault stays
   `/opt/microchip/common` -- shared by both versions.
4. Run the command it prints **as yourself, no sudo**, exactly as in "Libero"
   above, then take the tree back and refresh everything:
   ```bash
   sudo it-fpga fixup      # permissions on every tree; libstdc++ only where too old
   sudo it-pull            # launchers + tiles for the new version
   sudo it-fpga desktop    # vendor tiles, one set per version
   sudo it-fpga status     # both trees, which one is the default
   sudo it-fpga check      # ldd on each version
   ```

What users get: `libero` (the default), `libero-2025.1`, `libero-2026.1`, an
app-grid tile per version, and `libero_env 2026.1` in a shell. To make 2026.1
the default, change `fpga_libero_version` and pull. To retire 2025.1, delete
its tree, drop it from the list and pull -- its launcher and tile go with it.

> **Program and Debug only.** The same full installer can install just the
> programming tools (FlashPro Express, SmartDebug). Do every step above except
> two: leave the version **out** of `fpga_libero_versions` (there is no Libero
> to launch, so the pull makes no `libero-<v>` and `status` would call it
> missing), and choose only Program and Debug in the installer. `fixup` still
> repairs the tree's permissions, `it-fpga desktop` gives everyone its tiles,
> and `it-fpga status` shows it as "programming only (no Libero)". No licence
> is involved in programming a device.

> **Air-gapped:** Microchip's `check_linux_req.sh` in the new tree names any
> extra packages the release wants. Run `sudo it-fpga check --vendor` on a box
> after the install; anything it lists goes into the offline repo before the
> rest of the fleet.

### The license server

Point every workstation at the FlexLM server; nothing is per-box, there is no
MAC to register and no `License.dat` on disk:

### Which license am I actually on?

```bash
sudo it-fpga license --check
```

`it-fpga license` prints what the box is **pointed at**. That is a different
question from what it is **checking out**, and the gap is where an evaluation
license hides: a trial `.lic` left in `~/.Xilinx` or beside the install is read
by the tools whether or not anything here mentions it, so a box can be
configured for the real server and still be building against a trial that
expires on a Friday.

`--check` looks at every source the tools themselves consult — the configured
servers (queried with `lmutil lmstat`, using the `lmutil` the toolchains ship),
plus every `*.lic` and `License.dat` under `/tools/Xilinx`, `/opt/microchip` and
any `~/.Xilinx` — and prints each feature with its expiry:

```
      FEATURE                        EXPIRES        DAEMON
      ACTEL_EDA                      30-sep-2026    snpslmd
      Libero_Gold                    permanent      snpslmd
      Vivado                         31-dec-2024    xilinxd
  FAIL Vivado EXPIRED 31-dec-2024
```

A **dated** feature is normally an evaluation license; a purchased one is
usually permanent. Anything already expired or expiring within 60 days is
flagged, and a license file the tools will read but that this box was never
configured to use is called out — that is how a trial keeps being used after the
real license is in place.

### Moving from a trial to the real license

```bash
sudo it-fpga license --server 1702@licsrv                    # Microchip + Xilinx
sudo it-fpga license --server 1702@licsrv --xilinx 2100@licsrv   # different port/host
sudo it-fpga license --server 1702@a,1702@b,1702@c           # redundant triad
```

Then **remove the trial file** and re-check — pointing at a server does not stop
the tools reading a `.lic` that is still on disk:

```bash
sudo it-fpga license --check     # confirm nothing dated is left
```

That writes **both** `/etc/profile.d/*.sh` (a new shell has it at once) **and**
`/opt/it/site.yml` (so the next pull renders the same thing). Set
`fpga_license_microchip` / `fpga_license_xilinx` in `group_vars` instead to make
it the fleet default and skip the per-box step entirely.

`it-fpga status` probes the port and says so when it is unreachable. **A license
variable pointing at a host nobody can talk to looks identical to a correct one
until someone builds.**

> **FlexLM needs two ports open, not one.** `lmgrd` listens on the port you
> configured; the *vendor daemon* (`snpslmd`, `xilinxd`) gets a **random** port
> unless it is pinned in the license file on the server. If the port below is
> open and checkout still fails, that is why — pin it server-side with a `PORT=`
> on the `DAEMON` line.

A box that must license standalone uses a node-locked file instead:

```bash
sudo it-fpga license --file /path/to/License.dat
```

That installs it `0600 root:root`, replaces Microchip's `<put.hostname.here>`
placeholder, and serves it from a **systemd unit** (`fpga-lmgrd.service`). The
vendor guides start `lmgrd` from a sourced environment script, which launches a
fresh daemon for every shell — that is what produces the stale daemon squatting
on the port, and the `lsof -i :1702` dance those guides then tell you to do.

### Who can use them

`root` owns the trees; **members of `sentry` may read and execute them; nobody
else can read them at all**. That gives every engineer the full toolchain —
Vivado, Vitis, Libero, Synplify, the programmers, license checkout — while
nobody can modify a shared install.

Every standing account joins `sentry` (it also owns `/home/shared`), so a new
engineer created with `it-adduser` has full use with no extra step.

The pull enforces this. It tests **one file** per tree, so a correct box does no
work; only a tree that is actually wrong gets a recursive pass. That matters
because the state it corrects is not an edge case — it is what `umask 077` plus
a `sudo` install produces every single time.

```bash
sudo it-fpga status      # who can use each tree, and why not if they cannot
sudo it-fpga fixup       # apply it now rather than waiting for a pull
```

Change the group with `fpga_tools_access_group`, or set
`fpga_tools_enforce_access: false` to manage the modes yourself.

Nothing needs to be writable inside the install trees. Vivado keeps per-user
data in `~/.Xilinx`, both write projects wherever the user puts them, and FlexLM
uses `/usr/tmp` (which the role creates `1777`, sticky, so it is shared safely).

**One exception: Libero's IP vault** (`/opt/microchip/common`, set at install
time and changeable in Libero's settings). Libero writes into it whenever anyone
downloads or imports an IP core, so it is `root:sentry` **2775** — group
writable, setgid so a core one engineer adds stays group-owned and the next
engineer can use it. It sits beside the install tree, not inside it, so the
read-only pass never touches it. It is shared on purpose: a per-user vault means
the same multi-gigabyte core downloaded once per engineer.

```yaml
fpga_libero_vault_dir: /opt/microchip/common    # defaults/main.yml
```

### Never run the tools as root

Once the permissions are fixed, run them as yourself. Two things break under
`sudo`:

- **X11.** Root does not have your `.Xauthority` cookie, so a GUI launched from
  an RDP or desktop session dies with *"Authorization required, but no
  authorization protocol specified"* and `Can't connect to X11 window server`.
  That is not a display problem — it is the wrong user.
- **Your project files.** Anything Vivado writes ends up root-owned in your
  home directory, and you will be back with `sudo` forever.

If you find yourself reaching for `sudo` to launch an FPGA tool, the tree
permissions are wrong. Fix those instead:

```bash
sudo it-fpga status      # says "ROOT-ONLY" when this is the problem
sudo it-fpga fixup
```

### Launching them

**The installers do not create working shortcuts.** They make them only when the
install config asks, and a `--batch Install` run under `sudo` writes them to
`/root/Desktop`, where no engineer will ever see them — so a correctly installed
Vivado looks, from the desktop, exactly like a missing one. No reboot changes
that; there is nothing to find.

The pull creates them instead, system-wide, once a toolchain is actually
present: **Vivado**, **Vitis** and **Libero SoC** appear in the app grid for
every user, and `vivado`, `vitis` and `libero` work as commands:

```bash
vivado          # a wrapper in /usr/local/bin; sources settings64.sh for
libero          # that one process, not for every login shell on the box
```

### The vendor's own tiles

Both installers write `.desktop` files into the **installing user's home**
(`~/.local/share/applications`). Libero has to be installed as a person rather
than root — root has no X cookie for the session — so the branded tiles for
**Libero SoC**, **FPExpress**, **SmartHLS**, **PFSoC MSS Configurator** and
**Program Debug** end up belonging to one account. Everyone else sees the single
generic tile the pull creates, and none of the sub-tools at all.

```bash
sudo it-fpga desktop     # import them system-wide (fixup does this too)
```

It is **not** a copy. The vendor's `Exec` line runs the binary with no
environment, and Libero's 32-bit components need the compat libraries and the
i386 path or they abort at load. Each import gets a wrapper that sets the
environment and then runs the vendor's own command, so what everyone gets is the
vendor's name and icon on a launcher that actually works.

Only entries whose `Exec` points inside `/tools/Xilinx` or `/opt/microchip` are
imported — that filter is what stops it hoovering up whatever else is in
somebody's home — and an import whose program later disappears is removed rather
than left in the app grid pointing at nothing.

**Duplicates in the app grid** — two *Libero SoC* tiles, or the same tool twice
after an upgrade — are what this command exists to prevent, and it used to cause
them instead. Three things overlap: the pull's own generic tile, the vendor's
copy inside the tree, and the vendor's copy in the installing user's home. All
three can point at the same binary.

```bash
sudo it-fpga desktop     # now also the way to CLEAN UP existing duplicates
```

**Icons on the desktop itself** are cleaned too. Libero's installer drops
launchers in `~/Desktop` as well as `~/.local/share/applications`, and those are
worse than untidy: GNOME will not run a `.desktop` file sitting in `~/Desktop`
until it is marked trusted, which is the *"Allow Launching"* right-click nobody
should have to know about. They are moved to the stash like the rest, leaving
the app grid as the single place the tools are launched from.

It rebuilds the imported set from scratch each run (a version bump changes the
slug, so the old tile used to sit beside the new one and nothing removed it),
imports **one** tile per program — skipping anything a pull tile already covers —
and **moves** the private copy out of the user's home to
`/var/lib/it-fpga/vendor-desktops/<user>/`. Moved, not deleted: the command
regenerates from its sources every run, so deleting them made a second run remove
tiles the first one created. To put someone's originals back, copy them from
there.

Coverage is keyed on the pull tile being *present*, not on the launcher existing
— with `fpga_desktop_entries: false` the launchers are still written, and reading
those instead would skip the vendor tile as "already covered" when it was the
only one left.

If a tile is missing after an install, the pull has not run since:

```bash
sudo it-pull full
sudo it-fpga status          # is the tree where the entries expect it?
```

A tile that is present but whose tool has been removed says so in a dialog
rather than failing silently.

For a shell with the full vendor environment — `vivado -mode tcl`, the Vitis
command-line tools, Synplify:

```bash
vivado_env      # then the whole toolchain is on PATH in that shell
libero_env
sudo it-fpga env          # exactly what a user gets, and from which file
```

`settings64.sh` is deliberately **not** sourced for every login shell — it
prepends a large `PATH` and `LD_LIBRARY_PATH` for users who never touch Vivado,
and has broken unrelated system tools that way.

### Programmer cables

```bash
sudo it-fpga cables       # what is plugged in, and whether it can be reached
```

> **The udev rule is not enough on its own.** USBGuard authorizes a device
> before udev ever names it, so a JTAG cable is blocked no matter what the rule
> says. Enrol each one once — `sudo it-usb enroll`, then re-plug. Same workflow
> as the dongles and COM adapters. `sudo it-usb blocked` shows what is being
> refused right now.

Engineers get device access through the `plugdev` (JTAG) and `dialout`
(USB-serial console) groups. Both are in `local_users_common_groups`, so every
standing account has them — there is no per-person `adduser` step.

The rules set `MODE="0660"` with a group, **not** the `MODE="0666"` both vendors
ask for: a world-writable device node is a finding and buys nothing over a group.

### The 32-bit libraries you will not get

Ubuntu ships only a **curated i386 subset** on 24.04 — the full 32-bit archive
stopped after 19.10. Several libraries every vendor guide lists cannot be
installed on noble: `libgtk2.0-0t64:i386` is published, but its dependencies
reach `libgnutls30t64:i386` and `libgcrypt20:i386`, which are not. The role asks
apt to resolve each one and installs only what actually resolves, **naming the
rest** rather than failing the pull:

```bash
sudo it-fpga check      # what is missing, and what it means
```

A vendor component that needs one of them will not start — that is the 32-bit
GUI half of Libero/Synplify and Vivado's cable drivers. **Do not pin a version
or side-load a foreign `.deb` to force one in**; find out on the pilot box
whether the component you actually need works without it.

### Before you trust it

Prove a full flow on the golden box — synthesis, license checkout, and
programming a real device — before cutting the image. **These boxes run a FIPS
kernel and both toolchains bundle their own crypto.** This fleet has been bitten
by that twice: vLLM and Docling abort at startup without a FIPS provider, and
ClamAV reported every file clean while scanning *zero bytes*, because FIPS
refuses MD5. `it-fpga check` says so when FIPS is on.

---

# 3. Routine operations

## 3.0 Capture a baseline before a box leaves

```bash
sudo it-pull scripts && sudo it-baseline
```

Writes `/opt/it/baseline-<host>-<stamp>.txt`. **Read-only** — it runs no fix,
starts nothing, changes nothing.

This answers a different question from `it-checklist` and `it-stig`. Those ask
*is this box compliant*. This asks **if the machine were rebuilt from an
`ansible-pull` tomorrow, what would be missing?** Everything a person did by
hand lives in that gap, and nothing else on the box reports it. Take one before
a box ships, and the rebuild is a comparison rather than an act of faith.

The sections that carry the weight are the ones about what is **not** managed:

| | |
|---|---|
| `apt-mark showmanual` | every package someone chose to install. Diffed against the repo's lists, the remainder is exactly what a rebuild loses |
| `dpkg --verify` | package files that differ from the package — hand-edited config |
| `/etc/systemd/system` unit names | anything the baseline did not write is drift |
| `/usr/local/{bin,sbin}` | the `it-*` commands, plus anything hand-placed |
| sysctl / modprobe / udev drop-ins | the same question for kernel and device config |

**No secrets are included.** Credential files, `*.pw`, `*.cred`, `.env`, the Pro
token and any keytab are listed by name, mode and size only. The capture is
meant to be sent to someone off the box, so that rule is absolute rather than
best-effort.

`--brief` skips the long package and file inventories; `--stdout` prints instead
of writing a file.

## 3.1 Check a box

```bash
sudo it-status        # everything
sudo it-host          # OS, kernel, FIPS, uptime, disks
sudo it-luks          # encryption + TPM binding
sudo it-checklist     # the org checklist, one line per item
sudo it-inventory     # hardware/serials/listening ports -> /opt/it/inventory-<host>.txt
```

`it-checklist --fail-only` shows just what needs attention. Exit 0 means nothing FAILed; N/A and MANUAL never count as failures.

**`sudo it-checklist --fix`** adds a section after the table telling you how to close every FAIL, and what each MANUAL item needs from a human. It **prints steps and changes nothing** — several of the remedies restart auth or the firewall, which is not a decision a status command should make on its own.

## 3.1a Is the network the problem? (`it-net check`)

The network faults that hurt a **deployed** box are all *waiting*, not failing,
and none of them show up in `it-net status`: the address is right, a resolver is
listed, and every lookup still takes five seconds because nothing answers.

```bash
it-net check          # no sudo -- read-only, and it changes nothing
```

It times a lookup of the box's own hostname and of a name that cannot exist,
then reports the gateway, chrony sync, NetworkManager's connectivity probe, and
any `wait-online` unit that is enabled and failing. Each finding names the
command that fixes it. Exit status is 1 while anything is outstanding.

The number is the point. *"Own hostname resolves in 5002 ms"* is a diagnosis;
"it feels slow" is not, and on an air-gapped box nobody can try things and
report back.

> If `check` finds nothing, the cause is not the network. Go to `it-repair`
> below, and start with `--only identity` if the **login banner** is slow --
> that prints before authentication, so no desktop fault can explain it.

## 3.1b The box is slow, or a session will not start (`it-repair`)

Everything in this section was a hand-run remedy first. They are together
because they present as the same complaint — *"RDP takes forever"*, *"it sits on
a black screen"*, *"boot hangs for two minutes"* — and the cause is usually not
the one being blamed.

```bash
sudo it-repair                 # report only, changes nothing
sudo it-repair fix             # apply
sudo it-repair fix --only home # just one; --list names them
```

Exit status is 0 when nothing is left to fix, so it can be run from a check.

| Check | What it is |
|---|---|
| `home` | **The black screen.** Root-owned `~/.local`, `~/.config`, `~/.Xauthority` and friends — `install -d a/b/c` owns only the LEAF, so a root-run helper leaves the parents to root (trap 44). GNOME then cannot write its own state, the session hangs on a black screen with an X cursor, and apport puts a `PermissionError` dialog in front of the user. Nothing in a home is legitimately root-owned here, so the sweep is the check |
| `net` | **Two minutes of every boot.** `systemd-networkd-wait-online` waits 120 s for links NetworkManager owns (trap 45). Masked only when networkd manages **0** links *and* `NetworkManager-wait-online` is enabled to provide the target — and unmasked again if that ever reverses |
| `codeserver` | One node process per entitled engineer at boot. They stay configured; only the boot start goes |
| `rdp` | Orphaned sessions, via `it-rdp sweep`. **Never** restart `xrdp-sesman` to clear these |
| `tiles` | Duplicate FPGA app-grid entries, via `it-fpga desktop` |
| `units` | Failed units. `code-server@<locked user>` is known noise and is reset; anything else is reported and left alone |
| `slow` | **Why the desktop is slow, measured rather than guessed.** Start here: on a deployed box the answer is nearly always the resolver, and the dead portal it reports is a *consequence* of that, not a separate fault. Times a lookup of the box's own hostname and of a name that cannot exist; on a deployed box an unanswered resolver costs seconds *per lookup*, uncached, on a path every app takes. Also reports NetworkManager's connectivity probe (off-network it can only time out) and, per logged-in user, whether `xdg-desktop-portal` is running and `XDG_CURRENT_DESKTOP` is set -- a missing portal makes every GTK app wait out a ~25 s D-Bus timeout before it opens |
| `sshclient` | `/etc/ssh/ssh_config.d/*.conf` that only root can read. `ssh` reads them as the calling user, so a `0600` drop-in from `usg fix` breaks outbound SSH for everyone except the admin testing it |
| `crash` | Queued apport reports — the dialog at login — and `whoopsie`, which reports to Canonical |
| `boot` `disk` `audit` | **Read-only.** Slowest units, filesystems over 80 %, and the kernel audit-rule count (a `1` there is trap 13 — diagnose with `it-checklist`) |

> **It is deliberately self-contained.** It reads no config and calls nothing
> else from this repo, so a fielded box that cannot take a whole baseline can
> still take this one file: copy it to `/usr/local/sbin/it-repair`,
> `chmod 0755`, run it. See §4.4d for carrying the whole baseline instead.

After a `fix`: log out and back in for the session repairs, reboot to see the
boot-time change.

## 3.2 Produce compliance evidence

```bash
sudo it-stig status       # what is staged, what is missing, when it last ran
sudo it-stig run          # scan + build the DISA checklist
sudo it-stig archive      # tar the evidence set for hand-off
```

Output: `/opt/ia/stig/checklists/<host>-<ts>.cklb`, plus the scan artifacts in `/opt/ia/oscap/manual/`.

`it-stig` wraps `it-oscap` (the scanner) and `it-ckl` (the checklist builder); run either alone when you only need one half.

**DISA's manual STIG XCCDF ships in the repo** (`roles/scap_scan/files/`) and lands on every box, so there is nothing to fetch from cyber.mil per machine.

**Where evidence comes from — three places, and a routine pull is not one of them.**

| Source | When | Lands in |
|---|---|---|
| A box's **first build** | once, at imaging | `/opt/ia/oscap/build/`, `/opt/ia/usg/` |
| The **weekly timer** | `oscap-scan.timer`, `Persistent=true` so a run missed while powered off fires at next boot | `/opt/ia/oscap/scheduled/` |
| **On demand** | `sudo it-stig run` | `/opt/ia/oscap/manual/` |

A pull used to run three full benchmark evaluations plus a checklist build *every time*, which is minutes of scanning to deploy a one-line change and a pile of near-identical result sets to prune. `usg_audit_on_pull` and `scap_scan_on_pull` (both `build`) now hold that to the first build; `sudo it-pull full` passes `always` when you want a fresh set immediately. The `.cklb` is built whenever a scan actually runs.

On a new STIG release: drop the new `*Manual-xccdf.xml` into `roles/scap_scan/files/`, point `scap_stig_manual_xccdf` at it, and delete the old one — `it-ckl` takes the newest match, so leaving both makes "which release is this checklist against" a guess.

A scheduled scan already runs weekly into `/opt/ia/oscap/scheduled/`:

```bash
systemctl list-timers oscap-scan.timer
```

## 3.2b Scan files brought on from removable media

After copying anything onto a box — before you use it, and before it moves anywhere else:

```bash
sudo it-clamav scan /opt/dta/incoming
sudo it-clamav scan /home/austin_case/Downloads/batch.zip /mnt/usb
```

It proves the engine detects the EICAR test file **first** and refuses to scan if it does not, because on a FIPS host ClamAV loads every signature and then scans zero bytes, reporting everything clean (trap 4). A CLEAN verdict from an unverified engine is worse than no scan.

| Result | Exit | Meaning |
|---|---|---|
| CLEAN | 0 | 0 infected, engine verified |
| INFECTED | 1 | Do not move the data. Isolate the media and report it. |
| PARTIAL | 2 | 0 infected, but files could not be read — they were **not** scanned. Re-run as root or fix permissions. |
| ENGINE-FAULT | 2 | No scan summary produced. Treat as not scanned; run `sudo it-clamav test`. |

Every run appends to `/var/log/clamav-scan.log` (timestamp, who, paths, verdict).

**For a transfer that needs a signed record** — who moved what, when, with per-file hashes — use `dta-log` instead. It scans *and* writes the transfer record in one step. `it-clamav scan` is the quick check; `dta-log` is the evidence.

## 3.2c Run the PowerStrux audit and read the report

```bash
sudo it-powerstrux              # run the audit (a few minutes)
it-powerstrux open              # open the newest report
it-powerstrux status            # schedule, last run, next run
```

Or from the app grid: **PowerStrux Audit** to run one, **PowerStrux Report (open
latest)** to read it. It also runs itself on a schedule (Wednesday 03:00 by
default, `it-powerstrux schedule "<spec>"` to change — the change is written to
`/opt/it/site.yml` as well as the timer, so a pull does not revert it).

> **The report will not open from `/opt/_AuditFiles` by double-clicking it, and
> that is not a permissions problem.** Firefox on 24.04 is a **snap**: it runs in
> its own mount namespace that contains your home directory and nothing under
> `/opt`. Pointed at `file:///opt/_AuditFiles/<report>.html` it says *File not
> found* about a file that is right there and readable to you. No `chmod` helps —
> the path does not exist inside the sandbox.
>
> `it-powerstrux open` copies the newest report to `~/PowerStrux-Reports/` (0600
> in a 0700 directory) and opens the copy. A finished audit run stages a copy for
> you automatically and prints the path. **The copy carries the same handling as
> the original** — it inventories the system.

Reading it needs membership of the `audit` group (`/opt/_AuditFiles` is
`2770 root:audit`); `id -nG` should list it.

## 3.2c-i Install PowerStrux

PowerStrux is vendor software and is **not** in this repo. Stage the zip and run
one command:

```bash
sudo cp PowerStrux*.zip /opt/it/installers/
sudo it-powerstrux install
```

It unpacks the archive, finds `Initiate-PowerstruxLA.ps1` inside it (by the
entry point, not by an expected folder name — the zip's top level has varied
between releases), puts the module where PowerShell looks for it, and sets the
reporting window and report directory in `PowerStruxLAConfig.txt`:

| | |
|---|---|
| Module | `/opt/microsoft/powershell/7/Modules/ReportHTML/`, `root:root`, world-readable, nothing writable |
| `DaysToAudit` | 8 (`--days N`) — a weekly run then always overlaps the previous one, so no day falls between two reports |
| `ReportLocation` | `/opt/_AuditFiles` (`--dir PATH`) |
| `ReportName` | `"$(Get-Date -Format yyyyMMdd)_<HOSTNAME>_REPORT"`, from **this** box's hostname |

Then pick up the parts the pull skips until the tool exists:

```bash
sudo it-pull scripts     # desktop icon + weekly schedule
sudo it-powerstrux       # run it once and read the report
```

`install` also searches attached media, so on an air-gapped box the zip can stay
on the USB stick: `sudo it-powerstrux install --zip /media/<user>/<vol>/PowerStrux.zip`.

**Re-running it is safe.** An existing `PowerStruxLAConfig.txt` is kept, because
it is hand-tuned per site — that is the same reason the pull never writes it.
`--force-config` replaces it with the vendor's. Any previous module directory is
moved aside to `ReportHTML.bak-<timestamp>` rather than deleted.

`ReportName` matters more than it looks. It is a PowerShell expression the
vendor evaluates, and the hostname in the middle is baked in per box — so a
config copied from another machine names the **wrong host in every report it
produces**, and nothing downstream catches it: the file is well-formed and the
report looks fine. Once a dozen reports are sitting on the offload share, the
name is what identifies them. `install` and `config` set it from the box's own
hostname, uppercased.

**It never invents a config key.** A key is edited only where it already exists
in the vendor's file, so if a release renames one you get a clear "not found"
plus a printout of the keys the file actually has — never a silently appended
line the tool ignores, and never a mangled config an assessor reads months
later. Name the right key yourself with `--days-key` / `--dir-key`, or set them
once in `group_vars`.

```bash
sudo it-powerstrux config --days 8 --dir /opt/_AuditFiles
sudo it-powerstrux config --days-key EventLogDays --days 8
```

> `it-powerstrux` itself is installed on **every** box, whether or not
> PowerStrux is. It used to live inside the block gated on the tool being
> present, so the command that installs PowerStrux was the one thing you could
> not run — and "there is no `it-powerstrux` on this profile" looked like a
> profile gate when it was a bootstrap ordering bug. What still waits for the
> tool is the desktop icon, the schedule, and anything that runs it.

## 3.2d Send the report off the box (`it-powerstrux offload`)

The audit is only half the job — until the report leaves the box, a reimage
loses the evidence. `it-powerstrux offload` collects **the week's report, the
run logs behind it, and the config that produced it** into one dated folder and
copies that folder to a Windows file share.

```bash
sudo it-powerstrux offload            # what is collected, where it goes, last run
sudo it-powerstrux offload setup      # share, folder, account -- the whole thing
sudo it-powerstrux offload test       # prove the share works, do not wait a week
sudo it-powerstrux offload run        # build and push this week's folder NOW
```

`setup` writes **both** `/etc/stig-build/powerstrux-offload.conf` (which takes
effect immediately) **and** `/opt/it/site.yml` (so the next `ansible-pull` keeps
it). Every other command does the same. Editing the conf by hand works until the
next pull puts it back — that is the trap this avoids.

### The week folder

One folder per ISO week, `<YYYY>-W<nn>`, the same name locally and on the share:

```
//fileserver/audit$/dev-13/2026-W36/
    MANIFEST.txt              what is in here, with sha256 for every file
    powerstrux/               the report(s) this week produced
    powerstrux/logs/          the run logs behind them
    powerstrux/PowerStruxLAConfig.txt
    audit/                    the auditd archive   (off by default)
    containers/               `docker logs` per container (off by default)
    logs/                     anything else you added with `extra add`
```

`MANIFEST.txt` names the host, the profile, the baseline commit the box is
running and a sha256 for each file — an assessor opening the folder a year later
can tell which box and which build it came from.

The window is **8 days, not 7**: a run that slipped a day (the timer is
`Persistent=true` and catches up after the box was powered off) is still picked
up by the next offload. If a week produced no report the folder is still built,
the manifest says so, and the run prints a warning.

**The local copy is always kept**, in `/opt/ia/powerstrux-offload/<week>/`, even
when the push succeeds. A share that is unreachable, full or misconfigured must
never be why a week's evidence went missing. The newest 26 weeks are held and
then pruned. On an air-gapped box leave the share off — the folder is what the
DTA carries out on media.

### The account on the Windows side

`it-powerstrux offload creds` asks which kind of account this is, because
`mount.cifs` wants a different thing in each case:

| Choice | What is written | When |
|---|---|---|
| **1 Domain account** | `domain=CORP` | an AD service account. **This box does not have to be joined** to the domain |
| **2 Local account on the file server** | `domain=<the server's own name>` | a workgroup / standalone file server. `WORKGROUP` works on some servers and silently fails on others, so this defaults to the share's host |
| **3 Guest** | no credentials file | rarely works — SMB2+ refuses guest by default |

The account needs **Share = Change** and **NTFS = Modify** on the target folder.
Read-only is the most common misconfiguration and it fails at the `mkdir` of the
week folder, which `it-powerstrux offload test` reports in those words.

The password goes to `/etc/stig-build/powerstrux-offload.cred`, `0600 root:root`
— never to `site.yml`, never to the repo. It is not passed on a command line
either: `mount.cifs` gets `credentials=<path>`, so the secret never appears in
`ps`. Choosing guest **moves an existing credentials file aside** rather than
deleting it.

> **The share is not mounted between runs.** There is no `fstab` line and no
> automount unit: the job mounts it on `/run/powerstrux-offload.mnt`, copies,
> and unmounts — in every path, including failure. For the full write-up of the
> credential handling, the transport, and how to force SMB3 encryption, see
> [compliance.md → Getting evidence off the box](compliance.md#getting-evidence-off-the-box-how-the-smb-offloads-actually-work).

### Adding other logs

```bash
sudo it-powerstrux offload extra add /var/log/clamav-scan.log
sudo it-powerstrux offload extra add '/opt/_AuditFiles/*.csv'   # a glob, quoted
sudo it-powerstrux offload extra remove /var/log/clamav-scan.log
sudo it-powerstrux offload extra                                 # list them
sudo it-powerstrux offload audit on        # add the auditd archive as well
sudo it-powerstrux offload containers on   # add `docker logs` per container
```

A path or a glob; **a directory is copied whole**. (The older `audit-offload`
job took files only and logged a directory as *unreadable* — this does not.)

### When it runs

Straight after each scheduled audit, not on a clock of its own:
`powerstrux-audit.service` names the offload in `Wants=`, and
`powerstrux-offload.service` is `After=` the audit. So the offload starts when
the audit **finishes**, however long the audit took — and still runs if the
audit failed, because the log of a failed run is worth carrying off too.

> This is what the old arrangement got wrong. `/etc/cron.weekly/audit-offload`
> and `powerstrux-audit.timer` were two unrelated schedules, so the offload
> could and did run *before* the week's report existed.

`it-offload` (the auditd trail, `/etc/cron.weekly/audit-offload`) is a separate
job and stays that way — see §4.4b. The AU-4 artifact an assessor opens should
hold the audit trail and nothing else. Set `it-powerstrux offload audit on` if
you would rather have one folder per week holding everything.

### When the mount fails

```bash
sudo it-powerstrux offload test          # names the failure and what causes it
sudo it-powerstrux offload log 50        # the run log
smbclient -L //fileserver -U svc_audit   # is the share name even right?
```

An older NAS or Server 2008 R2 only speaks SMB 2.1:

```bash
sudo it-powerstrux offload opts 'vers=2.1,sec=ntlmssp,uid=0,gid=0,file_mode=0640,dir_mode=0750'
```

Going the other way — a share carrying system-audit reports should be
**encrypted in transit**, which SMB3 signing alone does not give you:

```bash
sudo it-powerstrux offload opts 'vers=3.1.1,seal,sec=ntlmssp,uid=0,gid=0,file_mode=0640,dir_mode=0750'
sudo it-powerstrux offload test     # `seal` fails the mount if the server will not encrypt
```

## 3.3 Run a vulnerability scan (EMI)

```bash
sudo it-vulnscan            # nmap vuln scripts + full AV scan
sudo it-vulnscan --quick    # nmap only, minutes rather than hours
sudo it-vulnscan --list     # past scans
sudo it-vulnscan --show     # read the newest
```

Reports append to `/opt/ia/vulnscans/<host>-vuln-scan-MM-DD-YYYY.txt`. Exit is non-zero when a `vuln` script flagged something or the AV scan found/faulted.

Scans loopback by default. `--target` exists for a deliberate, authorized scope.

**nmap cannot run on the FIPS host — it runs in a container instead.** The host nmap initializes OpenSSL at startup, the FIPS provider offers it no usable cipher suite, and it quits before probing anything:

```
OpenSSL failed to create a new SSL_CTX: error:0A0000A1:SSL routines::library has no ciphers
```

Same dead end as ClamAV, for the same reason: nmap links the host OpenSSL, and Ubuntu's FIPS OpenSSL takes FIPS from the kernel flag, so no config can turn it off for one process.

**Offline, this scan is only half a scan, and it says so.** Everything in `--script vuln` probes the target directly and works air-gapped — except `vulners`, which posts the detected service versions to vulners.com. With no route out it returns nothing, in silence. `it-vulnscan` detects that (no `vulners:` section against open ports) and reports the CVE-listing half as **not run** rather than letting it read as "no CVEs found". Judge patch state from the box instead:

```bash
sudo pro security-status     # local apt data, works offline
apt list --upgradable
```

**`vulners` findings are version-string matches, not confirmed vulnerabilities.** It reads the banner — `OpenSSH 9.6p1` — and lists every CVE ever filed against that upstream version. Ubuntu backports security fixes *without bumping the version*, so a fully patched sshd collects the lot. ASP-2 reported CVE-2024-6387 (regreSSHion) while running `9.6p1-3ubuntu13.18`, many revisions past the `13.3` that fixed it. The summary separates the two:

- **CONFIRMED VULNERABLE** — a script probed the service and said so. Real until disproved.
- **LISTED by vulners** — version-matched. Confirm each before filing: `sudo pro fix --dry-run CVE-2024-6387` (authoritative, needs internet).

Note the exit code counts both, so a box with only vulners noise still exits non-zero.

**If the build fails with a wall of `out of memory`** — every package installing fine and then one postinst dying — that is not the box running out of RAM. Seen on ASP-2: `ca-certificates`' postinst failed once per certificate (146 of them) while `nmap` itself installed cleanly.

The image no longer installs `ca-certificates`, which sidesteps it — nmap's TLS scripts read what a target presents rather than validating it against a CA bundle, so the package bought nothing here.

Root cause is **not confirmed**. `RLIMIT_NOFILE` was the first theory and is **ruled out**: setting `--ulimit nofile=1024:65536` explicitly on the build changed nothing. The leading theory is FIPS — Ubuntu's *stock* `libcrypto.so.3` contains `/proc/sys/crypto/fips_enabled`, so a container on a FIPS host is not the non-FIPS OpenSSL environment it appears to be, and `docker build` has no way to apply the `fips_off` bind-mount `it-vulnscan` uses at run time. To settle it:

```bash
# 1. reproduce on the base image alone
sudo docker run --rm ubuntu:24.04 sh -c \
  'apt-get update -qq >/dev/null && apt-get install -y --no-install-recommends ca-certificates 2>&1 | tail -3'

# 2. same, with the carve-out the runtime uses. succeeds -> FIPS confirmed
sudo docker run --rm -v /etc/stig-build/fips_off:/proc/sys/crypto/fips_enabled:ro \
  ubuntu:24.04 sh -c \
  'apt-get update -qq >/dev/null && apt-get install -y --no-install-recommends ca-certificates 2>&1 | tail -3'
```

The `nmap_container` role builds an image from a stock Ubuntu base — whose OpenSSL is not the FIPS variant — and records it **only after proving it can scan**. `it-vulnscan` then tries the host binary first and falls back to the container, reporting which one ran:

```
 nmap                    : OK (via container)
```

If the host nmap ever starts working, the marker is dropped and it goes back to running natively. `--no-container` forces the host binary.

**Air-gapped**, the image cannot be built on the box. Stage it from a connected one:

```bash
sudo it-vulnscan image-save /mnt/usb     # connected box
sudo it-vulnscan image-load /mnt/usb     # fielded box -- verifies before recording
```

`image-load` runs a real scan before writing the marker. An image that loads but cannot scan is not recorded, because `it-vulnscan` would then trust it.

If neither works, `NMAP-FAULT` is recorded, `it-checklist` item 28 FAILs, and the honest fallback is to run nmap from a non-FIPS box on the same segment and file that output.

**A desktop always has unscannable files.** X11, ICE, dbus and code-server sockets cannot be read by any scanner. `clamd` counts each one in `Total errors` and then **exits 2**, so the exit code alone reads "error" on a perfectly good scan. `it-vulnscan` judges by the scan summary instead: `CLEAN` with a count of unscannable special files, and `ERROR` only for errors that are *not* of that known-benign kind. The terminal shows the condensed result; the full output goes to the report, which is the evidence artifact.

| Verdict | Means |
|---|---|
| `CLEAN` | Scan completed, nothing infected. May note N unscannable sockets/FIFOs — normal |
| `INFECTED` | Something was found. Read the report |
| `ERROR` | Completed, but with errors that are not the benign unscannable kind |
| `ENGINE-FAULT` | The engine failed its EICAR self-test, or the scan produced no summary. **Nothing was scanned** |
| `SKIPPED` | `--quick`, or no engine available |

**What the AV half scans.** `/home /root /opt /srv /etc /usr/local /tmp /var/tmp /media /mnt` — where writable content actually lives, `/media` and `/mnt` included because removable media is the point on a DTA box. Not `/`: `clamdscan` has no `--exclude-dir` (that is a `clamscan`-only flag), so a `/` scan walks `/proc` printing "Failed to open file" for every task and then grinds through `/var/lib/docker`. Override with `VULNSCAN_AV_PATHS="/a /b"`.

## 3.4 Log a data transfer (EMI)

```bash
dta-log
```

Answers, in order: low-side form approved by AO and ISSM/ISSO (y/n) → DTA name → transfer type (L2H / H2H) → confirm the folder it found in `/opt/dta/incoming` or `/opt/dta/outgoing`, or type a path → it scans with ClamAV and records the verdict.

The record goes to `/opt/dta/logs`. Verdicts: `CLEAN`, `INFECTED`, `ENGINE-FAULT`, `SKIPPED`, `ABORTED`.

**`ENGINE-FAULT` means the scanner could not detect the EICAR test file** — the transfer was not scanned, whatever the file listing says. Fix the engine (§6.5) before proceeding.

## 3.4b USB serial adapters the kernel does not recognize (Sealevel and friends)

```bash
sudo it-serial-id                # plugged in? bound? usable by a normal user?
```

**The failure looks like dead hardware.** `ftdi_sio` drives any FTDI chip, but
it only *binds* to vendor/product IDs compiled into its table. A vendor shipping
an FTDI part under their own ID — Sealevel does — enumerates fine, appears in
`lsusb`, and produces **no `/dev/ttyUSB*` at all**. Nothing logs an error. It
reads as a bad adapter or a bad cable.

The ID has to be added to the driver's table at run time:

```
modprobe ftdi_sio
echo 0c52 e402 > /sys/bus/usb-serial/drivers/ftdi_sio/new_id
```

That table lives in the **module**, so it is lost on unload and on every reboot.
Typed by hand it works until the next boot and then silently stops — which is
worse than never working, because it looks solved. The role makes it survive:

| | |
|---|---|
| `usb-serial-bind.service` | applies every configured ID at boot, before anything is plugged in |
| `/etc/udev/rules.d/71-usb-serial.rules` | pulls that service in on connect (covers a module reload), and sets the port `0660 root:dialout` with a stable `/dev/serial/sealevel-440u` symlink |
| `dialout` | every standing account is already in it, so a **standard user** can open the port with no extra step |

> Sealevel's own guide does the `modprobe` and the `new_id` write inside udev's
> `RUN+=`. This role does not: writing `new_id` makes the kernel re-probe and
> emit fresh uevents *while udev is processing the one that triggered it*, and
> udev kills a `RUN` that takes too long. The rule only tags the device; a
> oneshot does the work, off the event path.

Adding another adapter, without editing the repo:

```bash
lsusb                                  # find its <vid>:<pid>
sudo it-serial-id add 0c52:e402           # bind now AND persist to /opt/it/site.yml
sudo it-pull                           # render the udev rule
```

> **Quote the IDs** if you set `usb_serial_devices` by hand. `vendor: 0403` —
> FTDI's own ID — is a leading-zero integer, so YAML reads it as **octal 259**;
> `1234` is plain decimal. Either renders a rule that matches nothing, silently.
> The role asserts on this and fails with that explanation rather than
> configuring a rule that cannot work.

If the adapter is invisible even to `lsusb`, it is USBGuard, not the driver —
`it-serial-id` says so, and an FTDI-class device is authorized on connect under the
current policy (vendor-specific), so this should be rare.

## 3.5 Enrol a USB device

```bash
sudo it-usb status              # is USBGuard active, how many rules
sudo it-usb list                # devices it can see
sudo it-usb blocked             # what was refused
sudo it-usb enroll              # interactive: plug in, confirm, allow permanently
sudo it-usb allow <id> --permanent
sudo it-usb trust <id>          # allow this exact device across reboots
```

USBGuard runs on every profile including EMI. The initial policy is generated from whatever was attached at build time, so the built-in keyboard is always authorized.

### What needs enrolling, and what just works

Three classes still need `sudo it-usb enroll` once, because they are the ones
that can act on their own:

| Class | Why |
|---|---|
| `08:*:*` mass storage | moves data on and off the box |
| `03:*:*` HID | a BadUSB keystroke injector presents as a keyboard |
| `e0:*:*` wireless controller | a radio can pair a keyboard |

Everything else — USB-serial adapters, hubs and docks, printers, audio, video,
cameras, and the JTAG programmers (which present as vendor-specific) — is
authorized on connect. Before this, *every* device needed enrolling, which is a
lot of friction for classes that cannot do the thing USBGuard defends against,
and the predictable end state is somebody switching the daemon off.

The rule is one line at the **end** of `/etc/usbguard/rules.conf`:

```
allow with-interface none-of { 08:*:* 03:*:* e0:*:* }
```

Three things about it are deliberate:

- **`none-of`, so composite devices are judged by everything they present.** A
  flash drive that also claims a HID interface is still caught. An allow-list
  written the other way round would miss it.
- **At the end of the file, because USBGuard is first-match-wins.** The
  generated per-device rules sit above it, so the built-in keyboard and
  trackpad match their own rule and are unaffected.
- **An `allow`, never an explicit `block`.** `it-usb allow --permanent` appends
  *below* this line; a HID device does not match it, so evaluation falls through
  to the new rule and enrolment works. A `block with-interface { 03:*:* }` would
  shadow every keyboard anyone ever enrols.

Turn it off with `usbguard_class_policy_enabled: false` (the line is then removed
from the policy, not just ignored), or change the list with
`usbguard_manual_classes`.

**USBGuard is the layer that governs non-storage devices.** Blacklisting the USB
mass-storage drivers (`usb-storage` + `uas`, everywhere except the classified EMI
laptop) stops USB *drives* only — dongles, serial/COM adapters, printers, HID and
everything else still enumerate normally. What stops them is USBGuard's
allow-list.

### Who can actually use removable media

Two independent layers, and it is worth being clear which does what:

| Layer | What it decides | Where it applies |
|---|---|---|
| USBGuard | whether the kernel authorizes the **device** at all — any class | every profile, EMI included |
| `usb-storage` + `uas` blacklist | whether a USB **drive** can bind a driver, for everyone including root | everywhere `usb_storage_enabled` is false — development, ai, baseline, emi-unclass |
| `dta` group (udev + udisks2 polkit) | which **accounts** may mount removable media | classified EMI only (`local_usb_transfer_enabled`) |

So on the **development workstations** there is no dta gate because there is
nothing to gate: USB mass storage is disabled outright, for standard users,
admins and auditors alike. That is stricter than "only dta may mount", and
`UBTU-24-300039` passes with no deviation to adjudicate.

On the **classified EMI laptop** the picture is the one you described: the
module is loaded, and the `dta` group is the only group that may mount. Standard
users, admins and auditors cannot.

If a development box ever genuinely needs removable media, set
`usb_storage_enabled: true` **and** `local_usb_transfer_enabled: true` in that
box's `/opt/it/site.yml` — the first loads the driver, the second creates the
dta group and the mount policy. Expect `UBTU-24-300039` to open, with the
adjudication rendering into the checklist.

A device that is refused shows up in `sudo it-usb blocked` — that, not a broken
cable, is the usual reason a new dongle "does nothing".

### "USBGuard allowed it and it still isn't there"

`blocked` cannot answer this one. A device USBGuard **authorized** still does
nothing if no driver can claim it — and a USB stick *or a USB DVD/CD reader*
needs `usb-storage` (plus `uas` on USB3), which is blacklisted wherever
`usb_storage_enabled` is false. The device enumerates, `dmesg` says `authorized
to connect`, `lsusb` lists it, and no `/dev/sr0` or `/dev/sd*` ever appears —
absent from `blocked` precisely *because* USBGuard allowed it.

`sudo it-usb status` now reports this directly:

```
usb mass storage: BLACKLISTED by /etc/modprobe.d/zz-stig-usb-storage.conf
optical devices : 
```

**Optical media on the EMI laptop.** EMI-classified already has
`usb_storage_enabled: true`, so the blacklist is removed there and a USB DVD
reader works — **with USBGuard still gating every device**, so the drive is
enrolled once like any other peripheral. If a box has the blacklist and should
not, the usual cause is that it was pulled under the wrong profile (see §1.10);
fix the profile and pull. `usg_remediate` removes the file, loads the drivers in
the same run, and tells you to re-plug: a device attached while the drivers were
blacklisted was probed once, found nothing, and is not re-probed on its own.

To allow removable media on a profile that normally blocks it, set
`usb_storage_enabled: true` in that box's `/opt/it/site.yml` and pull. USBGuard
remains the gate; UBTU-24-300039 opens on that box and the adjudication text
renders into the checklist automatically.

## 3.6 Back up an EMI box

Offline SSD duplication, by hand, **logged on paper**. Nothing on the box records it and nothing here tries to — `it-checklist` item 23 reports MANUAL and you verify it against the paper record.

> The clone is a full copy of a LUKS-encrypted disk. The spare inherits the original's classification and handling, and needs the same storage.
>
> Nothing in this process rehearses a restore. A clone nobody has booted is a hope, not a backup.

Development / AI / baseline boxes need nothing here — nothing primary is stored locally.

## 3.6b Review the accounts

```bash
sudo it-users                       # the table
sudo it-users --csv --out /opt/ia/accounts-$(hostname).csv
```

One row per account: type, state, **days until the password expires**, last login,
groups. Read-only — it changes nothing, so it is safe to hand to an assessor mid-review.

Password expiry is computed from `/etc/shadow` (`lastchg + max - today`) rather than
parsed back out of `chage -l`, whose dates are localised. `CHANGE NOW` means the forced
change after a reset; `EXPIRED 10d ago` means they cannot log in until they set a new one.

> **"never" under LAST LOGIN does not prove they never logged in.** It comes from
> `/var/log/lastlog` (written by `pam_lastlog`, which is deprecated and not in the 24.04
> stack) and from `wtmp`, which rotates. Treat it as "no record", not as evidence.

`it-passwd --list` is the shorter view with the faillock counter; `it-users` is the one
with expiry and groups.

## 3.6c VS Code for the engineers

### One copy of the extensions, not one per person

The extension set lives once in **`/opt/vscode-extensions`**. Each user's
`~/.vscode/extensions` (and `~/.vscode-server/extensions`, where Remote-SSH runs
them on the box) holds
**symlinks** into it, so an account costs bytes rather than the 3.0 GB /
27,395 files a real copy costs — which is what made a single `useradd` take
65 seconds when the set was seeded into `/etc/skel`.

```bash
sudo it-vscode                 # what is shared, and who is linked
sudo it-vscode link <user>     # link one account
sudo it-vscode link --all      # every human account
sudo it-vscode verify          # ask VS Code itself what it can see
```

New accounts get the links from `/etc/skel` automatically — `useradd` copies
symlinks as symlinks, so it stays instant. The pull links existing accounts on
every run, so adding an engineer needs no extra step.

**Users can still install their own extensions.** The directory is theirs and
writable; only the shared entries are links, and a real directory of the same
name is never replaced by one. `code --uninstall-extension` on a shared one
removes that user's *link*, not the store.

> **Verify this on the pilot box.** VS Code builds its extension list from a
> manifest (`extensions.json`), not by scanning the directory, so the links are
> only useful if the editor accepts the shared manifest. `sudo it-vscode verify`
> asks the editor directly. If it lists nothing, that version needs a real copy
> for that user — `sudo it-vscode copy <user>` — and the store is still worth
> having as the source.

### Remote-SSH from the engineers' PCs (offline)

Engineers use **Microsoft's desktop VS Code on their own PC** and connect to the
box with the Remote - SSH extension. That is the whole VS Code — Pylance, C/C++,
C# Dev Kit, notebooks, previews — running at local speed, not over RDP.

code-server (VS Code in a browser) is **opt-in per box** -- see "code-server
alongside Remote-SSH" below. It is Coder's build of the open-source editor, not
Microsoft's: extensions come from Open VSX, so Microsoft's own are not in it.

Remote-SSH looks on the box for a server built for **exactly** the PC's VS Code
version, and on an air-gapped box it cannot download one. `it-vscode-server`
stages it once per version, shared, and links every engineer to it.

**Once per VS Code version** — at the start, and whenever the PCs move:

1. **On a Windows PC with internet**, double-click
   `tools/ssd/get-vscode-server.bat` (keep `get-vscode-server.ps1` beside it).
   With no argument it matches the VS Code installed on that PC — no hash to
   copy; `get-vscode-server.bat 1.139.1`, a commit, or `latest` also work. It
   leaves a `vscode-<version>` folder holding the Linux server and CLI, the
   Windows installer for the PCs, the Remote-SSH `.vsix` files and a
   `README.txt`, every download checked against the SHA-256 Microsoft
   publishes.
   > The Marketplace serves a `.vsix` **gzip-encoded**, and Windows' `curl.exe`
   > cannot decode it — a hand-downloaded one is often a gzip file VS Code
   > rejects. The helper unwraps it. Remote-SSH is an extension **pack**:
   > offline, its two members install first (the README gives the order).
2. Copy the folder to each box (WinSCP, into your home directory), then:
   ```bash
   sudo it-vscode-server stage ~/vscode-<version>
   ```
   It reads the version from the server itself (nothing to type), refuses a CLI
   from a different version or the browser build, installs **one** read-only copy
   in `/opt/vscode-server/<commit>`, checks it actually starts as a non-root user,
   and links every member of `sentry`. One copy is 658 MB unpacked — per box, not
   per engineer.
3. On each PC: install that VS Code, then the three `.vsix` in the README's order
   (Extensions → `…` → Install from VSIX), then double-click
   **`tools/ssd/set-vscode-pc.bat`** (keep `set-vscode-pc.ps1` beside it; it
   asks for administrator). **Once per PC, for every user on it:**
   - machine policy in `HKLM\SOFTWARE\Policies\Microsoft\VSCode` —
     `UpdateMode=none`, `ExtensionsAutoUpdate=off`, `TelemetryLevel=off`. VS Code
     reads these itself, for every account, and a user cannot override them. A
     domain can push the same three by GPO with VS Code's ADMX instead.
   - the Remote-SSH settings (`useExecServer: false`, `localServerDownload:
     off`, `lockfilesInTmp: true`) written into **every profile's**
     `settings.json` and the **Default** profile, so accounts created later get
     them. Extension settings cannot be policies, which is why this half edits
     files. The file is edited, not replaced — comments and other settings are
     kept, a `.bak-<time>` copy is made first, and a file that would not read
     back as valid is left alone and reported.

   `set-vscode-pc.bat check` shows what is set without changing anything. Run
   it again after adding a PC user who already existed before the Default
   profile was set. `sudo it-vscode-server settings` prints the same lines for
   doing one PC by hand.
4. Connect: **Remote-SSH: Connect to Host** → `user@box`.

No Windows PC? `sudo it-vscode-server urls <commit>` on any box prints the
same download addresses.

**Versions must match exactly** — 1.136.1 and 1.136.2 are different builds, and
a client of one cannot use the other's server. Either stage one server per
client version (they sit side by side), or put everything on one version: the
bundle also carries the Linux `code_*.deb`, and its `README.txt` has the three
lines — answer the package's *add Microsoft's apt repository?* question **no**
first, or it adds `packages.microsoft.com` and every `apt update` on an
air-gapped box waits on it (it does that on any non-interactive install, so a
box that got VS Code from the pull probably has `/etc/apt/sources.list.d/vscode.sources`
already), then `apt-mark hold code`. Extensions are not touched: they live in
`/opt/vscode-extensions` and users' homes, not in the package.

**A new engineer:** add them to `sentry`. The next pull links them, or now:
`sudo it-vscode-server link --user <name>`.

**Upgrading:** stage the new version (the old one stays), move the PCs over, then
`sudo it-vscode-server remove <old version>`. It refuses while anyone is still
running the old one, and names who.

**Checking:** `sudo it-vscode-server` shows what is staged, who is linked, and
whether sshd allows the forwarding Remote-SSH needs.

**`Installation already in progress` / `AlreadyInProgress`** on every connection
means the box still has the first layout (`status` shows `OLD-link`):
`sudo it-vscode-server link --user <name>` fixes it, and so does a pull. Until
then, `"remote.SSH.lockfilesInTmp": true` in the PC's settings gets round it.

**`ServerDownloadFailed` with the right commit on both sides** means the
links are not there: `status` shows `MISSING` or `BROKEN-copy` (an empty folder
left by a connection tried before staging). Run
`sudo it-vscode-server link --user <name>`, then connect.

> **Do not use "Kill VS Code Server on Host" or "Uninstall VS Code Server from
> Host" on these boxes.** On Linux, Kill is `kill -9` of the server **and
> `rm -rf ~/.vscode-server/bin`** (read from Remote-SSH 0.129's source);
> Uninstall removes all of `~/.vscode-server`. Either deletes the links, so the
> next connection tries to download. If one was used, run
> `sudo it-vscode-server link --user <name>` afterwards -- never before. To
> stop a stuck server instead: `pkill -u <name> -f out/server-main.js`.

> **Every PC runs exactly the pinned version.** One auto-update and that engineer
> cannot connect — the box has no server for the new version. That is what
> `update.mode: none` in `settings` is for.
>
> **The guide that circulates for this is wrong for current VS Code.** It unpacks
> the server into a folder called `~/.vscode-server/code-<commit>`. That name is
> the CLI, and Microsoft's installer tests it with `[ -f ]` — it must be a
> **file**. A folder there fails the test and the connection tries to download.
> `it-vscode-server` stages both layouts correctly (trap 12af).
>
> **Extensions run on the box**, from `~/.vscode-server/extensions`, which
> `it-vscode` links to the shared store — engineers connect with the curated set
> already there. Anything platform-specific added by hand (C/C++, C#) must be the
> **Linux x64** build, not the Windows one.
>
> **There is no browser version, and there cannot be one offline.** Microsoft's
> browser build loads every webview — Markdown preview, notebooks, most extension
> panels — from `*.vscode-cdn.net`, compiled in, not configurable. See trap 12af
> before anyone tries.

### Making the RDP desktop cheaper

There is no GPU path through xorgxrdp, so GNOME Shell composites the whole
desktop in software. Measured on a deployed box during a window drag:

```
gnome-shell  56%     xrdp  38%     Xorg  11%
```

Two levers work, and one that looked obvious does not.

**Resolution is the one that helps most.** Coming down a step on the client
(1920x1080 to 1600x900) cuts the compositing *and* the encoding at once, costs
nothing, and needs no change on the box.

**`dev_rdp_bitmap_compression: false`** is the default now: it traded CPU for
bandwidth, and on a switched LAN with a CPU-bound xrdp that trade runs the
wrong way. `dev_rdp_max_bpp: 32` is worth trying too -- capping at 24 while the
client asks for 32 makes xrdp convert every tile, so *raising* it can be
faster. See reference.md trap 12i.

> **GNOME Flashback was tried and withdrawn.** It is much cheaper -- Metacity
> does no compositing, and gnome-shell is the largest single consumer -- but its
> panel and the **classification banner** want the same screen edge, and the
> banner covered the toolbars. The banner is not negotiable here, so the session
> that collides with it is not an option. Do not re-propose it without solving
> that first.
>
> Anything that shows the desktop differently has to be checked against the
> banner before it is checked for speed.

### XFCE for RDP sessions (`rdp_desktop: xfce`)

The lighter desktop that **does** clear the banner: XFCE with its compositor
off, and its one panel on the **left** edge (90% of the height), because the
banner owns the top and bottom. It removes the gnome-shell half of the cost
above; the xrdp encoding half stays until xrdp 0.10.x (trap 12i).

Only **RDP** sessions change. A login at the console still gets GNOME, and every
user can choose for themselves.

**1. Packages into the offline repo** -- all in `noble/universe`:
```
xfce4-session xfwm4 xfce4-panel xfdesktop4 xfce4-settings xfce4-terminal
thunar xfce4-screensaver xfce4-notifyd
```
Bring their dependencies along (mirror them, don't copy the nine `.deb`s
alone). Check on a box: `apt-cache policy xfce4-session` shows a candidate.

**2. One box first.** Set it in that box's `site.yml` and pull:
```bash
sudo sh -c "grep -q '^rdp_desktop:' /opt/it/site.yml && sed -i 's/^rdp_desktop:.*/rdp_desktop: xfce/' /opt/it/site.yml || echo 'rdp_desktop: xfce' >> /opt/it/site.yml"
sudo it-pull
```
A light pull is enough (the install is not tagged `packages`). Nobody's open
session changes.

**3. Check it on that box, over RDP, as a normal user** (sign out first --
reconnecting resumes the old GNOME session):
- the classification banner at the **top and bottom**, nothing over either;
- the panel on the left; a maximised window stops short of all three;
- leave it idle: the screen **locks at 10 minutes**
  (`gnome_idle_delay_seconds`), and unlocks with the user's password;
- `it-desktop gnome`, sign out, sign in: GNOME is back. `it-desktop default`.

**4. The rest** -- the same two lines on each box (ADM-Toolkit's Run Command can
send the first to all of them), then `it-pull` (Linux > Baseline > Apply).

**Window dragging.** Moving or resizing shows an **outline**, and the window
redraws once when released (`box_move`/`box_resize`): live contents made xrdp
repaint and re-encode every frame of a drag. Users can turn it back in
Window Manager > Advanced.

**No wallpaper:** `rdp_xfce_wallpaper: false` in `site.yml`, then `it-pull`
and sign out/in -- XFCE sessions get a plain solid background, still locked.
A solid colour costs xrdp almost nothing to encode where a photo is re-sent in
pieces whenever a window moves off it. GNOME and the console are unaffected.

**Defaults reach a user's FIRST XFCE login only**, except the locked ones
(panel position, screen lock, wallpaper), which apply always. Someone who
logged in to an earlier version keeps their own panel and window settings; to
take the current defaults, from a terminal in GNOME or over SSH (signed out of
XFCE): `rm -rf ~/.config/xfce4`.

Users switch with **`it-desktop xfce`** / **`it-desktop gnome`** /
**`it-desktop default`** -- no sudo, effective at their next sign-in. A user's
own `~/.xsession`, if they have one, still wins.

**To offer XFCE without making it the default:** `rdp_xfce_install: true` and
leave `rdp_desktop: gnome`. **To withdraw it:** both back off; the pull removes
the selector and `it-desktop` (the packages stay, so nobody's open desktop is
pulled from under them).

> **The screen lock is the part to defend to an assessor.** GNOME's STIG lock is
> a dconf setting, and it does not run in an XFCE session; the SCAP scan reads
> GNOME's keys, so it would pass either way. XFCE sessions are locked by
> `xfce4-screensaver`, configured system-wide with the same idle time and
> locked against the user (compliance.md, "XFCE sessions and AC-11").

### What this puts on the network

**Nothing new.** Remote-SSH rides the existing SSH connection: the server listens
on `127.0.0.1` on the box, and VS Code reaches it through that connection's port
forward. Authentication is the engineer's own SSH login.

code-server, where a box has it switched on, is the opposite: one full IDE,
with a shell, per engineer on the LAN (ports 8080–8099). Everywhere else the
pull closes that range on every run.

The one requirement is that sshd **allows forwarding**. If the hardening turned
it off, every connection fails with *administratively prohibited*, which looks
like a VS Code fault. `sudo it-vscode-server` reports it.

### code-server alongside Remote-SSH (opt-in per box)

For people who need VS Code in a **browser** rather than the desktop app. It
runs **beside** Remote-SSH without touching it: different directories
(`~/.local/share/code-server` vs `~/.vscode-server`), different ports, and
Remote-SSH stays the default everywhere.

**What it costs, before switching it on:** extensions come from **Open VSX**
(no Pylance, C/C++ tools, C# Dev Kit or Dev Containers -- their licences
restrict them to Microsoft's builds; the shared extensions are linked in and
those ones simply do not load). Each engineer gets a web IDE with a shell on a
LAN port behind a password, with no AC-8 banner and no STIG idle logout -- put
it in the SSP, restrict `dev_code_server_allow_from`, and expect findings.

1. **Package into the offline repo.** Coder's `code-server_<version>_amd64.deb`
   (GitHub releases, not Ubuntu's archive). On the box:
   ```bash
   sudo apt update
   apt-get -s install code-server | tail -1     # "Inst code-server ..." = good
   ```
2. **Switch it on for that box** in `/opt/it/site.yml` (`sudoedit`):
   ```yaml
   dev_code_server_enabled: true
   dev_code_server_allow_from: 192.168.1.0/24    # your engineers' subnet, not 'any'
   ```
3. **Pull:** `sudo it-pull` (a light pull installs it). It installs the package,
   places `my-ide`, `it-codeserver` and an **IDE (in a browser)** tile, and
   opens 8080–8099 to that source only. It assigns **no** ports. If the package
   is not in the repo it says so and changes nothing else -- no port is opened
   for a server that is not there.
4. **Each engineer** runs `my-ide` (or the tile). The FIRST time, it claims the
   lowest free port for them -- no password, no sudo: `code-server-claim.socket`
   identifies the caller through the kernel and refuses, with the reason, anyone
   not in `sentry`, without a usable password or login shell, or in
   `dev_code_server_exclude`. The port is recorded in `/etc/code-server/ports`
   and never changes. Then it starts their own instance and opens it. `my-ide password` shows their generated password; **`my-ide password set`** lets them choose their own (their login password is fine -- it is kept only as code-server's argon2 hash, so nobody can read it back, IT included; run it again after a login-password change) and `my-ide password generate` goes back to a generated one. An admin cannot show a chosen one; `sudo it-codeserver password <user> --generate` replaces it. `my-ide remote` the
   address to use from a Windows PC (`https://<box>:<port>`, self-signed
   certificate). Nothing runs at boot. Once started it **keeps running after
   they log out or their SSH session times out** (`dev_code_server_linger_all`)
   and stops itself after `dev_code_server_idle_timeout_minutes` (60) with no
   browser activity; `my-ide status` says which applies. People named in
   `dev_code_server_linger_users` also get theirs started at every boot.
5. **Check:** `sudo it-codeserver` lists who has which port. Ports are never
   released on their own, so 20 is everyone who EVER claimed one on that box:
   `sudo it-codeserver release <user>` frees a leaver's, or raise
   `dev_code_server_port_span`. `sudo it-codeserver claim <user>` assigns one
   ahead of time if you need to hand out an address before they log in.
   The first pull with claiming starts the ledger **empty** and clears every
   config an older baseline pre-assigned; everyone claims at their next
   `my-ide`. A box whose ledger already holds people who never used it (an
   earlier version of that first pull kept them): `sudo it-codeserver reset`.

**Switching it off:** `dev_code_server_enabled: false` (or delete the line) and
pull. The pull stops every instance, removes the package, `my-ide`,
`it-codeserver`, each person's password file and the firewall range. Each
person's own settings in `~/.local/share/code-server` are left.

`it-users lock`/`delete` stops a person's code-server along with their VS Code
server.

### AI coding assistant (Continue, on the site's own model)

The **Continue** extension is in the shared VS Code set, and works in desktop
VS Code over Remote-SSH and in code-server. It talks only to the endpoint you
give it, so code never leaves the network. Off until set:

1. In `/opt/it/site.yml` (or `group_vars` for the whole fleet):
   ```yaml
   dev_ai_assistant_api_base: "http://<dev-ai1 address>:8000/v1"   # System 1 vLLM
   dev_ai_assistant_model: gpt-oss-120b                             # its --served-model-name
   ```
2. `sudo it-pull`. Every account gets `~/.continue/config.yaml`, written as
   the user, and new accounts get it from `/etc/skel`. A file the engineer made
   themselves (no "Managed by ansible" first line) is never touched; ours is
   rewritten when the endpoint changes, and removed if the setting is cleared.
3. Check from the box: `curl -s http://<dev-ai1>:8000/v1/models` lists the model.

Chat, edit and apply only: a 120B model is too slow for keystroke autocomplete.
Telemetry is off in new accounts' VS Code settings (`continue.telemetryEnabled`)
and, offline, has nowhere to go anyway.

> **vLLM's port is published by Docker, so ufw does not filter it** (CLAUDE.md
> gotcha 1): anything on the LAN can use the model, not only these editors.
> Put it behind an allow-list like MLflow's before relying on it.

> Offline boxes get the extension only in a shared store built online -- a
> fresh build, or a store copied from one (see the legacy steps in 4.4e).

## 3.6d Engineers restarting their own workstation (`it-reboot`)

Members of `sentry` can restart a **bare-metal development or EMI** box without an admin. Not placed on VMs (restart those from the host), the AI nodes, baseline or legacy.

```bash
it-reboot            # asks for a reason, warns, restarts in 1 minute
it-reboot --now      # straight away -- only when nobody else is logged in
it-reboot --force    # others ARE logged in: warns them, restarts in 1 minute
it-reboot cancel     # cancel a restart it-reboot scheduled
it-reboot status     # who is on, and any restart already scheduled
```

It refuses while a baseline pull or apt/dpkg is running, and refuses (naming them) when anyone else is logged in unless `--force`. The warning goes out as `wall` to terminals and SSH, and as a desktop notification to every RDP or console desktop. The reason is required and is logged with the caller's name: `journalctl -t it-reboot`, plus the sudo record in `/var/log/sudo.log`. It cannot cancel a restart an admin scheduled.

The grant is `/etc/sudoers.d/60-sentry-reboot`, written by `it_scripts` and removed on any box that should not have it. Turn it off for a profile with `it_reboot_enabled: false`.

## 3.7 Create a user account

```bash
sudo it-adduser
```

It asks the type, and both the username suffix and the groups follow from it:

| Type | Username | Groups |
|---|---|---|
| standard | `first_last` | `sentry` |
| dta | `first_last_dta` | `dta`, `sentry` |
| admin | `first_last_adm` | `sudo`, `sentry` |
| audit | `first_last_aud` | `audit`, `sudo`, `sentry` |

Then the name, then **how to set the password** — the same three-way question `it-passwd` asks:

| | |
|---|---|
| **1) Set one now** | you type it, checked against this box's policy |
| **2) Temporary password** | generated here and shown once. Read it to the user; nothing writes it to disk |
| **3) Leave it locked** | no password at all; set one later with `it-passwd <user>` |

Both password options force a change at first login, so neither you nor a generator ends up knowing what the user actually logs in with. `--no-expire` skips that for a typed password and is **ignored for a temporary one** — a temporary password nobody has to change is not temporary.

Non-interactive: `sudo it-adduser --type admin --first Jane --last Doe --temp` (or `--lock`). Without one of those and with no terminal to ask on, it stops rather than guess. `--dry-run` shows what would happen.

After the account exists it also sets the **account picture** (the GE emblem) by
writing `Icon=` into `/var/lib/AccountsService/users/<user>` — GNOME reads
AccountsService, not `~/.face`, so without this a new account shows the generic
avatar until the next pull happens to enumerate it — and, on a box with the VS
Code set installed, **offers** to copy it in, showing the size first. It is not
inherited automatically any more: the set is measured in GB and `useradd -m`
copies `/etc/skel` in full for every account. `--vscode` / `--no-vscode` decide
it without asking.

> **The build does not know about a hand-created account.** A rebuilt or re-imaged box will not have it. `it-adduser` prints the exact `local_users` line to paste into `group_vars/all.yml` — do that, or the account exists on one box only.

Passwords are checked against this box's own `pwquality` policy before being set. `chpasswd` does not go through PAM, so without that check a weak password would slip onto a hardened box. **A generated password is run through the same check**, so it can never be one the box would have rejected — the check, the generator and the prompt live in one file (`pw-common.sh`) that both commands source, precisely so they cannot drift apart.

Generated passwords are 20 characters with all four character classes, and deliberately contain no `0`/`O`/`1`/`l`/`I` or `:` — it gets read off one screen and typed on another, once, by someone who did not choose it, and a misread character is indistinguishable from "the reset did not work".

> **A `standard` account joins `docker`**, which is **root-equivalent** — that
> account can write to the host filesystem as root via a container, with no
> sudo and nothing in `/var/log/sudo.log` to attribute it to. It is granted
> deliberately so engineers can run containers without an admin in the loop, and
> it is written up in `compliance.md` as an accepted risk. Admin, audit and dta
> accounts are deliberately **not** in the group.

### What each password option does

Both `it-adduser` and `it-passwd` ask the same three-way question, and the
three answers differ in **who ends up knowing the password**:

| Choice | Result |
|---|---|
| **1 Set one now** | You type it, and that **is** the account's password. No forced change. The account is unlocked, faillock cleared, and the ageing clock restarts from today |
| **2 Temporary password** | Generated, shown once, stored nowhere. **Always** forced to change at first login — a temporary password nobody has to change is not temporary |
| **3 Leave locked / Keep current** | No password is set. `it-passwd` still unlocks and clears faillock |

Option 1 is for handing a password over in person. Option 2 is for one you read
off a screen and pass on, where you should not keep knowing it.

Override per run if you need to: `--expire` forces a change even on a typed
password, `--no-expire` is the default for one (and is ignored for a temporary
password).

> `it-passwd` also **clears an account expiry that is already in the past**,
> since that blocks login however good the password is and someone resetting a
> password is trying to get that person logged in. A *future* end-date is
> deliberate and is only reported.

## 3.8 Reset a password / unlock an account

```bash
sudo it-passwd                    # pick from a list
sudo it-passwd jane_doe_adm
sudo it-passwd --list             # every account: state, faillock, expiry
sudo it-passwd <user> --unlock-only
sudo it-passwd <user> --temp      # generated password, no prompt
```

It asks the same three-way question as `it-adduser`: **set one now**, **generate a temporary one**, or **keep the current password** and just clear what is blocking the login.

It does all three things that independently block a login, because fixing one and not the others is the usual reason someone still cannot get in:

1. sets the password (policy-checked),
2. **unlocks the account**,
3. **clears the faillock counter** — three bad attempts locks a user out regardless of the password.

It also warns when the *account* (not the password) has an expiry date set, which blocks login on its own.

> It refuses to unlock an account that has **no password hash**. `usermod -U` on a `!` placeholder leaves an empty password, which is worse than locked.

After a reset, `chage -l` reads "password must be changed" — that is the forced change at next login, not an error. The real expiry appears once they change it.

## 3.9 Set the classification banner

```bash
sudo it-set-classification UNCLASSIFIED
sudo it-set-classification SECRET
```

## 3.10 "RDP closes as soon as I authenticate"

The login succeeds, the desktop never appears, and the window shuts a second
later. Almost always a **stale session for the same user**, not a credential or
network problem.

```bash
sudo it-rdp status      # live sessions, orphans, reaping settings
sudo it-rdp sweep       # reap the orphans; live sessions untouched
```

`sweep` is safe to run with people working — an orphan is defined as an xrdp X
server whose process chain ends at init, so nothing can be managing it. If that
does not clear it, end everything for that user (**their desktop closes and
unsaved work in it is lost**, so it asks first):

```bash
sudo it-rdp reset austin_case_adm
```

### Why it happens

`gnome-session` refuses to start when the user already has a session manager
running, and **one GNOME session per user is a hard limit**. So an earlier
session that was never reaped — its `Xorg`, `xrdp-chansrv` and per-session
`xrdp-sesman` still running — makes every later login fail. sesman sees
`/tmp/.X11-unix/X10` occupied, starts the new session on `:11`, and gnome-session
there exits 1:

```
gnome-session-binary: WARNING: Session manager already running!
xrdp-sesman: [WARN] Window manager (pid 737111, display 11) exited with
                    non-zero exit code 1
```

Those two lines together are the signature. Anything else — the consent banner,
`gnome-initial-setup`, the keyring — is a different fault.

### What stops it recurring

| | |
|---|---|
| The pull will not restart `xrdp-sesman` while sessions are live | Restarting it orphans every session it holds. It defers, leaves `/run/xrdp-sesman-restart-pending`, and applies at the next reboot or the next pull on an idle box. `it-rdp status` reports it |
| sesman reaps orphans when it starts | A systemd drop-in runs `it-rdp sweep` as `ExecStartPre` |
| `xrdp-reap.timer` sweeps every 15 min | So the person who hits this is not waiting on an admin — their login just closes, and there is nothing they can do about it themselves. `dev_rdp_reap_enabled` / `dev_rdp_reap_interval` |
| Abandoned sessions time out | `KillDisconnected=true` + `dev_rdp_disconnected_time_limit` (default 8 h) |

The timeout only reaches sessions sesman still knows about, which is why the
others matter more: a session orphaned by a sesman restart is invisible to
sesman and no timeout will ever reach it.

**Reconnecting to your own session is not affected.** xrdp resumes a
disconnected session normally — `Policy=Default` matches on
`<User,BitPerPixel>`, so a different monitor, resolution or client machine
still finds your desktop, and `KillDisconnected` only fires after the grace
period. The only thing that breaks resume is a **sesman restart**, which empties
the table it matches against.

**What counts as an orphan**, and why it is asked this way: an `Xorg` that is
not a descendant of the `xrdp-sesman` systemd is currently running
(`systemctl show -p MainPID`). A PPID-of-1 test is not enough — mid-incident
there are several `xrdp-sesman` processes with PPID 1, the live one among them.
With no running sesman, nothing is treated as an orphan. The socket cleanup is
confined to `X11DisplayOffset`..`MaxDisplayNumber` (10–63), because gdm keeps
live sockets at `X1024`/`X1025` and removing those breaks the console greeter.

```yaml
# /opt/it/site.yml, or group_vars for the fleet
dev_rdp_disconnected_time_limit: 28800   # 0 disables reaping (xrdp's default)
dev_rdp_idle_time_limit: 0               # off; the screen lock covers this
```

> **`DisconnectedTimeLimit` is ignored unless `KillDisconnected` is true** —
> xrdp's own `sesman.ini` says so. Setting the timeout on its own does nothing,
> which is why the role writes both.

The grace period is deliberately generous: within it, closing the RDP window and
reconnecting later gets your desktop back as you left it. Eight hours reaps what
was abandoned overnight and never a same-day reconnect.

---

# 4. Patching

## 4.0 Check — and change — the Ubuntu Pro subscription

```bash
sudo it-pro                      # subscription, expiry, services
```

Pro is not a billing detail on these boxes: **USG (the DISA-STIG hardening),
FIPS and ESM all come from it**. An unattached box is an unhardened box —
`usg_harden` self-skips and records a POA&M.

**A free personal subscription entitles USG and FIPS exactly like a paid one**,
so nothing about the box looks wrong. The difference shows up later — it is
capped at 5 machines, and at renewal. The contract name is the only place it is
visible, which is why `it-pro status` flags it.

### The trap: changing the token does not move the box

`usg_harden` attaches only a box that is **not already attached**. So writing a
new token to `/etc/ubuntu-advantage/pro-token` changes what a *rebuild* would
use and nothing at all about the machine in front of you — a box brought up on a
trial stays on that trial through every future pull, silently.

| Command | What it changes |
|---|---|
| `it-pro token <token>` | the stored token only — future pulls and rebuilds |
| `it-pro switch <token>` | **this box**: detach, re-attach on the new token, re-enable its services, and store it |
| `it-pro attach [<token>]` | an unattached box |

```bash
sudo it-pro switch C1abc...              # the token itself
sudo it-pro switch                       # prompt, not echoed
sudo it-pro switch /path/to/token-file   # a file containing it
```

The argument is classified by what it **is** — anything that exists as a file,
or looks like a path, is read as one — so a token and a filename cannot be
confused. `-` reads standard input.

> **`switch` detaches first, and detaching disables every Pro service** —
> including FIPS and USG. They are re-enabled immediately afterwards, but in
> between the box is not receiving Pro updates, and a service the new
> subscription does not entitle **will not come back**. `fips-updates` also pins
> a kernel. Do it on a box you can reboot, not mid-workday. It prints what is
> enabled, requires a typed `YES`, and names anything that failed to return.

A token passed as an argument is visible in `ps` to every user on the box while
the command runs, and stays in the shell history of whoever ran it. The command
says so once and continues — omit the argument to be prompted instead, which
avoids both. The stored copy is written under `umask 077`, so it is never
briefly world-readable.

```bash
sudo it-pro token              # store it for rebuilds, prompted
sudo it-pro refresh            # re-pull contract data after a renewal
```

## 4.0b Automatic apt upgrades are OFF, deliberately

`apt-daily.timer` and `apt-daily-upgrade.timer` are disabled by the pull
(`apt_auto_upgrade_timers_enabled: false`). Patching here is a decision someone
makes, not something that happens overnight.

On a FIPS box with TPM-sealed LUKS an unattended upgrade is not a background
convenience:

- a kernel it installs is no longer the kernel that was validated, and the box
  reboots into it with nobody watching;
- if `shim` or `grub` move, **PCR 7 changes and the TPM stops releasing the LUKS
  key** — which surfaces as a passphrase prompt at the next boot, in a closed
  space, with no network and possibly no console;
- it can pull a PAM or crypto package on a schedule, which is the failure mode
  that made ASP-2 unloggable;
- and it holds the dpkg lock, which is how it usually announces itself.

**This does not open a finding.** `UBTU-24-700320` (V-270773, CAT II) checks the
*config file* — `grep -i remove-unused /etc/apt/apt.conf.d/50unattended-upgrades`
— for `Remove-Unused-Dependencies` and `Remove-Unused-Kernel-Packages`, not
whether anything runs on a schedule. `usg_remediate` keeps both set. Checked
against the shipped V1R6 XCCDF rather than assumed.

Set `apt_auto_upgrade_timers_enabled: true` to put them back.

> **If a pull or an install ever stalls on the dpkg lock**, find the holder and
> **wait** — never delete the lock file:
> ```bash
> ps -o pid,ppid,etime,cmd -p <pid>
> while sudo fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; do sleep 5; done
> ```
> If a transaction was interrupted, `sudo dpkg --configure -a` before anything
> else. It is a no-op when nothing is broken.

## 4.1 Patch a connected box

```bash
sudo pro security-status          # what Pro/ESM is offering
sudo apt update && sudo apt upgrade
sudo reboot                       # if the kernel moved
sudo it-oscap                     # re-scan afterwards
```

On the `ai` profile, after any kernel move confirm the GPU and FIPS both came back:

```bash
nvidia-smi
cat /proc/sys/crypto/fips_enabled
```

## 4.2 Patch an air-gapped box

Everything arrives on media, staged from a connected box that mirrors the fielded baseline.

**OS packages** — see §4.4.

**Container images and models:**

```bash
# on the connected box
sudo it-model-export /mnt/usb --images

# on the fielded box
sudo it-model-import /mnt/usb --images
sudo it-ai up
```

**Container image tags are pinned**, so `docker compose pull` is not an update. Patching a container means editing the tag in this repo and re-running the build.

## 4.3 Update ClamAV signatures

Signatures arrive as a `tar.gz` carried in on media.

```bash
sudo it-clamav                    # what is installed, how old, is the engine serving it
sudo it-clamav list               # archives waiting in /opt/it/clamavsigs
# drop the new archive in /opt/it/clamavsigs, then:
sudo it-clamav install
sudo it-clamav test               # must PASS
```

`install` validates the CVD's digital signature before touching the live database, backs up the old set, and confirms with an EICAR detection test. `it-clamav rollback` restores the previous set.

### Real-time (on-access) scanning

On every development, EMI and AI box, files written under `/home`, `/tmp`,
`/var/tmp`, `/media`, `/mnt` and `/srv` are scanned as they are saved, by
whichever engine scans on that box (the container on FIPS boxes). An infected
file is **moved** to `/var/lib/clamav-quarantine` (root only) and logged; a
file is never held shut waiting for the scanner.

```bash
sudo it-clamav onaccess          # running?, what it watches, recent detections, quarantine
sudo it-clamav onaccess test     # must PASS: EICAR dropped in a watched folder is quarantined
```

| | |
|---|---|
| **A user says a file vanished** | `sudo it-clamav onaccess` lists it under recent detections and in quarantine. Restore only after checking it: `sudo mv /var/lib/clamav-quarantine/<name> <where it belongs>` |
| **"folders it could NOT watch"** | usually the inotify limit on a home folder with a huge tree (`fs.inotify.max_user_watches`), or an unusual mount. Everything else is still watched |
| **A USB drive** | mounted AFTER the service started is not watched until `sudo systemctl restart clamav-onaccess`. Scan transfers with `dta-log` / `it-clamav scan` as before |
| **Turn it off on one box** | `clamav_onaccess_enabled: false` in `/opt/it/site.yml`, then `sudo it-pull`. The quarantine is kept |


**Only `daily` ages meaningfully.** `main` and `bytecode` are published a couple of times a *year*, so a build date months back is normal. If `daily` is current, freshclam ran, and freshclam checks all three.

## 4.4 Run apt off the local repo (standalone / EMI)

The box is air-gapped with no ADM PC to serve packages, so apt reads a repo tree carried in on media.

```bash
sudo it-repo scan     # what is on the media, and what will be skipped
sudo it-repo load     # mirror it to /srv/repo -- finds the media itself
sudo it-repo enable   # park the online sources, switch apt
sudo it-repo          # status
sudo apt upgrade              # patch from the carried repo
```

**`load` finds the media and mirrors only what this box needs.** It searches the
automount paths and anything the kernel reports as removable/USB for a `dists/<suite>/Release`
— by structure, not by a folder called "repo" — so nothing has to be typed. Pass a path
(`sudo it-repo load /media/$USER/SSD/repo`) when you want a specific one.

| | |
|---|---|
| **Only this release** | The codename comes from the box's own `/etc/os-release`. The ADM media carries 22.04 and 24.04 side by side; a `noble` box mirrors `ubuntu/noble` and prints one line per tree it skipped. `--suite <name>` overrides |
| **All of the release's pockets** | `noble`, `noble-updates` **and `noble-security`** — a separate suite each, and apt reads only what the source file lists. `enable` and the `offline_repo` role now both write every suite the tree actually carries. `status` warns when no `-security` pocket is present, because a repo without one cannot deliver a security update no matter how many `.deb` it holds |
| **Only what changed** | Packages transfer additively on name+size — a `.deb` filename carries its version, so an unchanged one is never re-read off the USB bus. Re-loading a mostly-unchanged repo moves the handful of new files and nothing else |
| **Indexes last, and exactly** | `dists/` copies after the packages, with `--checksum --delete`. Interrupt the transfer and you are left with an index that under-promises, not one pointing at packages that never arrived |
| **Nothing is deleted** | unless you pass `--prune`. A withdrawn `.deb` left on disk is unreachable anyway once the index stops listing it |

`--dry-run` reports the transfer and copies nothing.

### Who runs it — the DTA, not the admin

On the EMI laptop the admin account **cannot mount the SSD**: mounting removable
media is restricted to the `dta` group by the polkit and udev rules in
`local_accounts`. Writing `/srv/repo` needs root. So the DTA has a sudo grant for
exactly this and nothing else:

```bash
# as the DTA, with the SSD plugged in and mounted by their desktop session
sudo it-repo scan     # confirm the media was found
sudo it-repo load     # mirror it. Asks for the DTA's password.
```

Four exact argv forms are granted — `scan`, `status`, `load`, `load --yes`,
`load --dry-run` — with **no wildcard**, so there is no path argument and no
`--suite`: a DTA cannot aim the mirror at another source or make it write outside
the repo directory. `enable` and `disable` are **not** granted; switching apt's
sources is an admin decision, made once when the box is first taken offline.
It is deliberately not `NOPASSWD` — the STIG requires sudo to authenticate, and
the run lands in `/var/log/sudo.log` with a name against it.

`it-repo` is installed as a **real file in `/usr/local/sbin`**, not symlinked into
`/opt/it/scripts` like the other `it-*` commands. `/opt/it` is `2770 root:sudo`, so a
DTA cannot traverse it — `stat()` on the symlink's target fails, bash skips the PATH
entry, and the shell says **`command not found`** for a command that is installed and
that the DTA is explicitly allowed to run. Confusing, and it cost a round trip. Running
it bare now works: the script self-elevates and sudo prompts for the DTA's password.

Steady state on a fielded box is therefore: **DTA** plugs in the SSD and runs
`sudo it-repo load`; **admin** runs `sudo apt upgrade`. Neither needs
what the other has. Turn the grant off with `offline_repo_dta_load_enabled: false`.

`enable` writes `offline_repo_enabled: true` into `/opt/it/site.yml` so the switch survives the next `ansible-pull`. Without that, the next pull re-adds the Microsoft and NodeSource repos, which are unreachable air-gapped and make every `apt-get update` stall on a timeout.

To go back online for a rebuild:

```bash
sudo it-repo disable      # restores the parked sources verbatim
```

The carried repo is **unsigned**, so apt is told to trust it. The trust boundary is the media it arrived on and the root-owned `/srv/repo`, not a signature check.

**Ubuntu Pro / ESM packages are not covered.** The tree holds the main archive only; anything shipped through ESM has to be carried in as a loose `.deb`.

## 4.2b The box has a FIPS kernel but is not booting it

Found on dev-13/14/15 after deployment. `uname -r` shows a generic kernel,
`/boot` carries a `-fips` one, and `pro status` says `fips-updates` is
installed but disabled. Nothing switched FIPS off: an upgrade installed a newer
generic kernel, GRUB ordered the entries by version, and picked it.

This is the **recoverable** case and it can be done in the space -- no Canonical
needed, because the kernel is already on disk. (The other case, no `-fips`
kernel present at all, cannot: see reference.md trap 12j.)

### 1. Check the boot line before changing anything

```bash
cat /proc/cmdline
grep -rs fips /etc/default/grub /etc/default/grub.d/
lsblk -o NAME,MOUNTPOINT,UUID | grep -w /boot
```

One thing has to be right, and one thing must **not** be there:

| | why |
|---|---|
| `fips=1` on the kernel command line | required. Without it a `-fips` kernel boots and `fips_enabled` is still 0 |
| `boot=UUID=<uuid of /boot>` | **never add this on Ubuntu.** It is a Red Hat parameter. Here it panics the box -- see below |

`ubuntu-fips` normally writes `fips=1` into `/etc/default/grub.d/fips.cfg`. If
`pro disable`, or an `apt autoremove`, emptied that file, recreate it before
going further.

> ### `boot=UUID=` panics Ubuntu. It is not optional-but-nice, it is fatal.
>
> Red Hat's dracut uses `boot=` to find `/boot` for the FIPS integrity check,
> and the wording travels between guides. **Ubuntu uses initramfs-tools, where
> `boot=` means something completely different**: it names the initramfs boot
> *script*. `/init` does `BOOT=${x#boot=}`, defaults it to `local`, and at line
> 287 runs `. "/scripts/${BOOT}"`. So `boot=UUID=1234` makes it source
> `/scripts/UUID=1234`, which does not exist, `init` exits, and the kernel
> panics:
>
> ```
> Begin: mounting root file system ...
> /init: line 287: can't open /scripts/UUID=<uuid>: no such file or directory
> Kernel panic - not syncing: attempted to kill init! exitcode=0x00000200
> ```
>
> The only valid values are `local` (the default), `nfs` and `casper`. Ubuntu's
> FIPS check runs from inside the initramfs and needs no `boot=` at all -- a box
> that panicked this way printed `Fips check done` four lines earlier. This took
> down dev-16. `sudo it-fips fix` removes the parameter; `it-fips` reports it.
>
> **Recovering a box that is panicking right now** needs a keyboard and a
> screen. At the GRUB menu press `e`, find the `linux` line, delete the
> `boot=UUID=...` word (leave `fips=1`), and press `Ctrl-X`. That boots once,
> without saving. Then run `sudo it-fips fix` to take it out permanently.

> ## Just run `sudo it-fips auto`
>
> One command. It repairs everything repairable, in the order the faults have to
> be cleared, then arms a single FIPS boot -- or stops and names what is still in
> the way. Reboot, then `sudo it-fips confirm`.
>
> ```bash
> sudo it-pull scripts     # make sure the box has the current script
> sudo it-fips auto
> sudo reboot
> sudo it-fips confirm     # once it is back
> ```
>
> What `auto` clears, in order:
>
> | fault | what it does |
> |---|---|
> | a `boot=` parameter | removes it from `/etc/default/grub` and `grub.d/*.cfg`. Panics **every** kernel, so this goes first |
> | emptied `fips.cfg` | rewrites it with `fips=1` |
> | FIPS packages marked `auto` | `apt-mark manual`, so the next `autoremove` cannot take them |
> | `GRUB_RECORDFAIL_TIMEOUT` unset | sets it to 10. Without it a failed boot waits at the menu **forever** |
> | GRUB password gating the boot | re-adds `--unrestricted` to every generator in `/etc/grub.d`, not just `10_linux` |
> | LUKS keyslot on argon2 | backs up the header, then `luksConvertKey --pbkdf pbkdf2` per slot. **Same passphrase** -- only the derivation changes |
>
> The TPM/clevis keyslot is the one thing it deliberately will not touch:
> re-binding needs cryptsetup running *under* the FIPS kernel, which the box is
> not yet. Boot FIPS, type the passphrase at the console once, run `sudo
> it-luks-rebind`, reboot. After that it unlocks itself again.
>
> `sudo it-fips undo` puts the GRUB config back if any of it goes wrong.
>
> ### A box that lost FIPS to `apt autoremove` needs TWO things restored
>
> Found the hard way on dev-13 and dev-15. `autoremove` takes more than the
> `fips=1` line, and restoring only that leaves a box that boots the FIPS kernel
> and then fails, usually at the LUKS prompt, in a way that reads as a wrong
> passphrase:
>
> | missing | symptom | restore |
> |---|---|---|
> | `openssl-fips-module-3` | OpenSSL has no FIPS provider, so cryptsetup cannot verify the LUKS2 header. `not a valid LUKS device`, `No used slots detected`, every passphrase refused | carry the `.deb` in (see below) |
> | `bootdev=` on the kernel command line | the FIPS initramfs cannot find `/boot` to verify itself; the boot fails naming a missing bootdev argument | `it-fips fix`, or by hand (trap 12r) |
>
> Compare against a box that works -- that is the fastest diagnosis by a wide
> margin, and both faults show up in one line each:
>
> ```bash
> cat /proc/cmdline | tr ' ' '\n' | grep -E 'fips|bootdev'
> dpkg -l | awk '/fips/ {print $2, $3}'
> ```
>
> **Getting `openssl-fips-module-3` to an air-gapped box.** It comes from
> `esm.ubuntu.com` and needs a Pro machine token, so it cannot be mirrored by the
> usual `it-repo` path. On a Pro-attached box that already has FIPS enabled --
> one of the AI nodes, not a spare, because `pro enable fips-updates` cannot be
> enabled repo-only and would convert whatever machine you ran it on:
>
> ```bash
> mkdir -p ~/fips-debs && cd ~/fips-debs
> sudo apt-get download openssl-fips-module-3     # sudo: the ESM credential is root-only
> sudo chown "$USER":"$USER" ./*.deb
> ```
>
> `apt-get download` installs nothing, resolves no dependencies and restarts no
> service -- it is safe on a node running containers. The package depends only on
> `libc6`, so it installs standalone on the target with
> `sudo apt-get install ./openssl-fips-module-3_*.deb`. The `ubuntu-fips` and
> `ubuntu-fips-userspace` metapackages are NOT needed for this: they ship almost
> no files, and `ubuntu-fips-userspace` pins FIPS builds of `libgcrypt20` and
> `libgnutls30` that would replace stock crypto libraries on a deployed box. The
> one thing they buy -- surviving the next `autoremove` -- `it-fips fix` already
> does with `apt-mark manual`.
>
> **LUKS keyslots, separately.** `sudo it-fips luks` converts argon2 slots to
> pbkdf2 without changing any passphrase. A slot whose passphrase nobody has
> cannot be converted -- almost always the TEMPORARY imaging passphrase, which
> is supposed to be retired at deployment and usually was not. It is inert under
> FIPS but still decrypts the disk on a generic kernel, so it is an
> unaccounted-for credential, not debris. Retire it with:
>
> ```bash
> sudo it-fips retire <slot>
> ```
>
> which refuses to remove the TPM binding, refuses to leave the box without a
> passphrase a person can type in FIPS mode, refuses to remove the last slot,
> takes a header backup first, and records the retirement in
> `/etc/stig-build/credential-changes.log` -- LUKS2 has no per-keyslot
> timestamp, so that log is the only evidence an assessor can read that the
> imaging credential was ever retired.

> **The hand commands below are what `auto` does.** `sudo it-fips` reports the
> state, `it-fips fix` repairs the config without changing what the box boots,
> `it-fips boot` arms the one-shot, and `it-fips confirm` makes it permanent
> only after it has seen the box actually running FIPS. The steps below are what
> it does, kept for when the script is not on the box yet.

### 2. Switch with a ONE-SHOT boot, never a permanent change first

```bash
sudo cp -a /etc/default/grub /etc/default/grub.pre-fips
sudo sed -i 's/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/' /etc/default/grub
sudo update-grub

# the exact menu path, copied from this output
awk -F"'" '/menuentry |submenu /{print $2}' /boot/grub/grub.cfg

sudo grub-reboot "Advanced options for Ubuntu>Ubuntu, with Linux <N>-fips"
sudo reboot
```

`grub-reboot` sets the entry for the **next boot only**. GRUB clears it as it
starts, so if the FIPS kernel panics the box comes back on the generic kernel by
itself. That self-recovery is the entire reason to do it this way on a machine
nobody can walk up to.

### 3. Confirm, then make it permanent

```bash
uname -r                            # must end in -fips
cat /proc/sys/crypto/fips_enabled   # must be 1
```

Only when both are right:

```bash
sudo grub-set-default "Advanced options for Ubuntu>Ubuntu, with Linux <N>-fips"
```

> Do one box first, and pick the one with the easiest physical access. The
> one-shot protects the *next* boot, not the one you are watching -- and it only
> self-recovers if `GRUB_RECORDFAIL_TIMEOUT` is set, because Ubuntu's default
> for a boot that failed is to wait at the menu forever. `it-fips boot` sets it;
> by hand it is `echo 'GRUB_RECORDFAIL_TIMEOUT=10' | sudo tee -a
> /etc/default/grub && sudo update-grub`.

> **This will happen again.** Nothing pins the FIPS kernel as default, so the
> next kernel upgrade can re-order the menu the same way. `it-repair --only
> fips` detects it; add it to whatever runs after patching.

## 4.3a What a domain controller changes (read before joining anything)

A DC and file server arriving is mostly good news for this fleet, because two of
the things it brings are the root causes of the worst problems on the deployed
boxes.

**What it fixes**

| Today | With the DC |
|---|---|
| Resolvers from the lab that answer nothing, so every lookup waits (trap 12e) | The DC is the DNS server for the space. Lookups answer, and the stalls stop |
| chrony has sources but selects none | AD *requires* time sync, and the DC is the authoritative source. Kerberos will not work until this is right, so it stops being optional |
| SMB offloads **cannot run at all** on a FIPS box: NTLM needs HMAC-MD5 and `sec=none` does not avoid it, because SMB2/3 carries even an anonymous session over NTLMSSP (confirmed 2026-09-16) | `sec=krb5` after the AD join. Until then the evidence has to leave by another route |

**What it puts at risk**

- **The PAM stack.** `libpam-sss`'s postinst runs `pam-auth-update --package` and regenerates `common-auth`. That is how ASP-2 became unloggable and needed live-USB recovery. It is exactly why `sssd-ad` and friends are **not** in `ad_prep_packages` and are installed only by `it-domain join`, which backs the stack up first and verifies it after. Never `apt install sssd-ad` by hand.
- **Every local group that grants something.** `sentry` (whom `it-vscode-server` links), `dev_rdp_allowed_group`, `fpga_tools_access_group`, the sudoers grants -- all name local groups. Domain users are in none of them until that is decided.
- **A DC outage becomes a login outage.** Keep at least one **local** admin account that does not depend on the domain, and know its password. sssd caches credentials for users who have logged in before; it does nothing for one who has not.

**Order of operations**

1. `sudo it-domain stage` on every box **while it is still on a network** -- it downloads the join packages so the join works later. A box that is already air-gapped cannot get them.
2. Point DNS at the DC (`sudo it-net dns`) and time at the DC (`sudo it-net ntp`). Kerberos fails on a clock more than five minutes out, and the join needs the SRV records.
3. `sudo it-domain join`. It preflights, backs up the PAM stack, joins, and verifies.
4. Only then convert the offloads: `sudo it-smb test //SERVER/SHARE --krb5`.

> **After the join, `it-repair --only identity` behaves differently on purpose.**
> On an unjoined box, `sss` in `nsswitch.conf` with a dead sssd is dead weight and
> `fix` removes it. On a **joined** box that same state is an outage in progress,
> and removing `sss` would take away every domain user's identity rather than
> restore it. The check detects the join and refuses, naming the service to
> restart instead.

## 4.3b Join a box to Active Directory

`development`, `ai` and `baseline` only. The EMI laptop stays standalone.

```bash
sudo it-domain preflight corp.example.mil   # changes nothing
sudo it-domain stage                        # download join packages for an OFFLINE join
sudo it-domain join corp.example.mil        # preflight, back up PAM, join, verify
sudo it-domain test alice                   # can it resolve a domain user?
sudo it-domain                              # status
```

> **A join regenerates the PAM stack.** `realm join` installs `libpam-sss`, whose postinst runs `pam-auth-update`, which rewrites `/etc/pam.d/common-*`. This build keeps `usg_fix_pam_stack: false` by default *because* regenerating those files is how a box in this fleet became unloggable and needed live-USB recovery.
>
> `it-domain join` backs them up first and verifies the stack afterwards with `pam-auth-check` — but **do it on a throwaway box first, and keep a second root TTY open.** Recovery is `sudo it-domain pam-restore`.

### What preflight checks

Everything that makes a join fail, before it can:

| Check | Why |
|---|---|
| `realm`, `adcli`, `kinit`, `net` present | the prerequisites the join needs |
| FQDN | AD wants `host.domain`. Keep the hostname and add `<IP>  host.domain  host` to `/etc/hosts`, full name first; renaming the box changes its name in reports, offloads and the ADM-Toolkit |
| `_ldap._tcp` / `_kerberos._udp` SRV records | this is what realmd actually discovers — DNS must be the DCs |
| Clock offset | **Kerberos rejects more than 300 s of skew** |
| TCP 88, 389, 445, 464, 3268 to a DC | Kerberos, LDAP, SMB, kpasswd, Global Catalog |
| Current PAM stack health | so you know it was sound *before* the join changed it |

### What is installed when

`ad_prep_packages` — `realmd`, `adcli`, `krb5-user`, `samba-common-bin`, `oddjob`, `oddjob-mkhomedir`, `packagekit`, `dnsutils` — ship on every non-EMI box at build time. **None of them touch PAM.**

`sssd-ad`, `sssd-tools`, `libnss-sss`, `libpam-sss` are installed **at join time only**, deliberately, because they are the ones that rewrite the PAM stack. `it-domain stage` downloads them to `/opt/it/ad-packages` so a join still works after the box is air-gapped.

### What changes, and what does not

| | Effect of joining |
|---|---|
| **Patching** | **Nothing changes.** AD membership has no effect on apt, Ubuntu Pro or ESM. WSUS does not serve Linux. |
| **Policy** | **Group Policy does not apply to Linux.** Ansible stays the policy engine and the STIG source of truth. |
| **Identity** | Domain logins, central account lifecycle, home directory at first logon, offline credential caching. |
| **sudo** | Can move to AD groups via `/etc/sudoers.d` or SSSD's sudo provider — a real gain over per-box `local_users`. |
| **SMB shares** | Replace guest/credential mounts with `--options sec=krb5`: the machine account authenticates and no share credentials are stored anywhere. |
| **Time** | Point `usg_chrony_servers` at the domain controllers. Kerberos will not tolerate drift. |

### The compliance consequence

The STIG adjudications currently de-scope the SSSD and smart-card rules on the grounds that this is a standalone box with local accounts and no directory service — `UBTU-24-100660`, `400020`, `400370`, `300020` in `ckl-answers.yml.j2`.

**Joining AD invalidates that justification.** `service_sssd_enabled` becomes genuinely applicable and should be re-selected in the tailoring rather than de-selected. It will pass, because SSSD really will be running — but it has to be a deliberate step, not a surprise at the next assessment.

It also moves the **CAC/PIV POA&M** materially closer: smart-card auth against AD is the standard path.

### Move existing users to their domain accounts (`it-domain migrate`)

A join adds domain logins; it does not touch local accounts. The domain account is a **different** account from local `jdoe`: another UID, an empty home, none of the local groups. `migrate` makes the domain login *be* the person's existing account on this box.

**Choose the name format first.** realmd's default is full names (`jdoe@corp.example.mil`). For short names (`x212345678`), join with `--short-names`, or run `sudo it-domain names short` on a joined box **before** migrating anyone. It is remembered in `/etc/stig-build/domain.conf` and re-applied at every join, because realm writes a fresh `sssd.conf`. An **all-digit** short name cannot work: `getent` reads it as a UID and systemd rejects it as a user name. `migrate` refuses those; use full names for such accounts.

```bash
sudo it-domain migrate --dry-run jdoe=x212345678 asmith=x298765432   # changes nothing
sudo it-domain migrate --yes     jdoe=x212345678 asmith=x298765432
sudo it-domain migrations                      # who has been moved, and whether SSSD still knows
sudo it-domain unmigrate --yes jdoe            # put the local account back exactly
sudo it-domain reapply                         # re-add overrides SSSD lost
```

The right-hand side is the domain user as this box names it: `x212345678` with short names, `x212345678@corp.example.mil` with full names. Never an email address or a UPN with another suffix.

For each person:

1. **Checks first, changes nothing until all checks pass:** the local account is a person (UID 1000-65533, a login shell); the domain user resolves (looked up in SSSD only, so a same-named local account cannot answer for it); **the domain would let them log in** at the console and, where xrdp is installed, over RDP (`sssctl user-checks`, which sees `realm permit` and AD logon rights; removing the local entry of someone the domain refuses would lock them out); no other domain user already holds that UID; **neither account has a running process**. Log people out first, and stop a lingering code-server.
2. An `sss_override` gives the domain user the **local UID, GID, home and shell**. Every file the person owns is already theirs, so nothing is copied or chown'd.
3. sssd is restarted **once per batch** and each override is checked.
4. The local passwd **entry** is removed. The home and files stay, and the private group is recreated at the same GID. With both entries present, the local name would win every UID lookup and sudo would refuse the person.
5. The domain user joins the same local groups (`sentry`, `dialout`, `docker`, `sudo`, ...). This comes after step 4 because `userdel` strips a name from every group, which would undo a same-named domain user's memberships.
6. Crontab, linger and the AccountsService entry move to the new name.

Everything needed to put the account back (passwd and shadow lines, groups) is in `/etc/stig-build/domain-migrations/<user>.rec`, root-only. The pull reads these records and never recreates a migrated account; a baseline reload (`it-pull load`) does not touch them. `unmigrate` restores the UID, password hash, password aging and groups. Every step is logged to `/var/log/it-domain.log` and `auth.log` (`journalctl -t it-domain`).

> **The overrides live in SSSD's cache** (`/var/lib/sss/db`). Deleting it (a common SSSD fix) or leaving and re-joining drops them, and every migrated person would come back with a new UID that owns none of their files. Three things cover that:
> - sssd pulls in `it-domain-reapply.service` every time it starts, which re-adds anything missing and restarts sssd once. It never does that twice within 10 minutes, so it cannot loop.
> - `it-domain join` re-applies after a re-join.
> - `it-domain migrations` (and `status`) flag a missing override.
>
> `it-domain leave` warns when migrations exist: after leaving, those people cannot log in, and their local accounts are **not** restored unless you run `unmigrate` first.

**After the join, for domain users generally:**
- **RDP and AD logon rights.** SSSD enforces AD's GPO logon rights, and its default service map knows `sshd` but not xrdp. An unmapped service falls back to "deny", so RDP can be refused while the console works. `it-domain join` and `it-domain names` add `ad_gpo_map_remote_interactive = +xrdp-sesman`, mapping RDP to "Allow log on through Remote Desktop Services". On a box joined before this change, re-run `sudo it-domain names <current format>`.
- **Domain admins and the `it-*` commands.** `/opt/it/scripts` belongs to the local `sudo` group, so an AD admin group gets "command not found" from the `it-*` links. List the group in `ia_it_extra_groups` (site.yml or group_vars) and the next pull grants it traverse on `/opt/it` and read+run on the scripts (POSIX ACLs). The group still needs its own sudo rule, because the commands self-elevate.
- **Account picture.** Domain users get the shared GE picture on first login: `it-avatar.path` watches `/home` and sets it through accounts-daemon, with no restart.

**Not carried over:** the GNOME keyring is locked with the old local password (they are asked for it once), and the my-ide / code-server port ledger is keyed by user name.

**Overrides are per box.** Run `migrate` on every box the person uses; the ADM-Toolkit does that from its user mapping.

**From the ADM-Toolkit**, with no terminal: `--yes` is required, and a batch is one SSH session. Each account prints exactly six tab-separated fields (tabs and line breaks inside a field are replaced with spaces):
`RESULT<TAB>op<TAB>local<TAB>domain<TAB>outcome<TAB>detail`

| outcome | meaning |
|---|---|
| `migrated`, `unmigrated`, `reapplied`, `would-migrate`, `already`, `ok` | done, or nothing to do |
| `absent` | that local account is not on this box: normal when sending a fleet-wide list |
| `skipped` | try again later: someone is logged in, or a process is running |
| `failed` | needs a person: unknown domain user, bad or all-digit name, UID clash, a tool refused |

Exit status: `1` if anything failed, else `3` if anything was skipped, else `0`.

**Status for the toolkit:** `sudo it-domain migrations --tsv` prints one `RESULT<TAB>migrations<TAB>local<TAB>domain<TAB>state<TAB>detail` line per record. It is read-only, logs nothing, and exits 0 (an empty set prints nothing). The toolkit never needs to read a `.rec` file, which holds the old password hash.

| state | meaning | action |
|---|---|---|
| `done` | migrated, override in place | none |
| `override-missing` | SSSD lost the override; the person would get a new UID | `it-domain reapply` |
| `incomplete` | a migration was interrupted before the local entry was removed | `it-domain unmigrate --yes <local>` cleans it up; the local account was never removed |

## 4.4a Mount a Windows / SMB file share

```bash
sudo it-smb add                 # asks for everything, one field at a time
sudo it-smb                     # every managed share, mounted or idle
sudo it-smb test <name>         # why will it not mount?
sudo it-smb test //SERVER/SHARE # is a share I have NOT added even there?
```

`add` with no arguments is the normal way in — you do not need to remember any syntax. It asks for the name, server, share, username, domain, password, mount point, read-only, and SMB version in turn, each with a default in brackets, **re-asking on bad input rather than dropping you back to the shell**. It probes the server on port 445 as soon as you name it, so you find out it is unreachable *before* typing a password. Nothing is written until you confirm at a review screen, and it offers to test the mount immediately afterwards.

The flags below exist for scripting and Ansible:

```bash
sudo it-smb add --name audit-logs --share '//logsrv.corp.local/audit$' \
  --user svc_audit --domain CORP --vers 3.1.1
sudo it-smb add --name eng --share '//fs01/Engineering' --user eng --domain CORP --ro
```

Options: `--mountpoint`, `--vers 3.1.1|3.0|2.1`, `--ro`, `--uid/--gid`, `--options "k=v,..."`.

### A guest / anonymous share, available to everyone

For a file server with no user accounts — the Linux equivalent of the login-script drive mapping on the Windows boxes:

```bash
sudo it-smb add --name pubshare --share '//fileserver/Public' --guest --group users
```

`--guest` stores **no credentials at all** (the mount option is `guest`, i.e. an empty password), so there is nothing on disk to protect or rotate. `--group NAME` makes the mount readable — and writable, unless `--ro` — by that group's members rather than root only.

**Do not do this per user.** One system automount serves everyone: it mounts on first access, survives logout, needs no login script, and there is one place to change it. If people want it to look like a mapped drive, symlink it into their home:

```bash
ln -s /media/smb/pubshare ~/Public          # per user
sudo ln -s /media/smb/pubshare /etc/skel/Public   # and for every future account
```

> Windows disables guest SMB2+ access by default from Windows 10 1709 onward. If the share works from your Windows boxes today, the server has it enabled and this will work too. Once the machines are domain-joined, replace this with `--options sec=krb5` and drop guest access entirely.

### Shares are automount units, not fstab lines

Three reasons, all of which bite on a hardened box:

- a share unreachable at boot **cannot delay or block the boot**;
- it mounts on first access and unmounts when idle, so a server that is down costs nothing until something wants the share;
- `systemctl status` and the journal give a real error, where a bad fstab line gives a boot-time message nobody sees.

### Getting the PowerStrux reports to the auditors

The requirement is not "copy files to the admin PC". It is: **the boxes can
deposit evidence, only the auditors can read it, and nobody can quietly alter
it.** A share the Linux boxes mount read-write gives you none of that — any box
that can write can also read every other box's reports and delete last quarter's.

Use a **create-only drop box** over SFTP.

**On the Windows machine, as Administrator.** Two principals: a service account
that can only drop files, and an auditor group that can only read them.

```powershell
New-LocalUser  -Name svc_powerstrux -Description "PowerStrux evidence drop"
New-LocalGroup -Name Auditors -Description "May read collected evidence"
# Add-LocalGroupMember -Group Auditors -Member <each auditor>

New-Item -ItemType Directory -Path C:\Evidence\PowerStrux -Force

# Stop inheritance, keep an explicit copy to edit from
icacls "C:\Evidence\PowerStrux" /inheritance:d

# The boxes: traverse, create folders, create files. NOT read, NOT delete.
icacls "C:\Evidence\PowerStrux" /remove svc_powerstrux
icacls "C:\Evidence\PowerStrux" /grant "svc_powerstrux:(OI)(CI)(WD,AD,X)"

# The auditors: read only.
icacls "C:\Evidence\PowerStrux" /grant "Auditors:(OI)(CI)(RX)"

# Everyone else off.
icacls "C:\Evidence\PowerStrux" /remove "Users" /remove "Authenticated Users"
icacls "C:\Evidence\PowerStrux"
```

> **A local administrator can still take ownership and read anything.** That is
> how Windows works and no ACL prevents it. What you can do is make it
> *evident*: turn on object-access auditing for the folder so a read or an
> ownership change lands in the Security log, and say so in the SSP. "Only
> auditors have access" is defensible; "not even an administrator can look" is
> not, and an assessor will know.
>
> Turn the auditing on with `auditpol /set /subcategory:"File System"
> /success:enable /failure:enable` plus a SACL on the folder, and make sure the
> admin PC has BitLocker on — evidence at rest on an unencrypted disk undoes
> the rest of this.

**On each Linux box**, one key per box so a compromised box is revoked on its
own:

```bash
sudo install -d -m 0700 /etc/stig-build/ssh
sudo ssh-keygen -t ecdsa -b 384 -N '' -f /etc/stig-build/ssh/powerstrux-offload \
  -C "powerstrux $(hostname -s)"
sudo ssh -o UserKnownHostsFile=/etc/stig-build/ssh/known_hosts -o HashKnownHosts=yes \
  -o PreferredAuthentications=none svc_powerstrux@10.10.99.100   # check the fingerprint, type yes
sudo cat /etc/stig-build/ssh/powerstrux-offload.pub
```

> **Not `ssh-keyscan`.** It reads no `ssh_config`, so it always offers OpenSSH's
> built-in key exchange, which starts with `sntrup761` — and a FIPS box aborts on
> it (*Key exchange type sntrup761 is not allowed in FIPS mode*) against a server
> plain `ssh` reaches fine. The `ssh` line above uses the hardened settings,
> shows the fingerprint, saves it on `yes`, then stops at the login.
>
> **ECDSA, not ed25519.** A box in FIPS mode refuses ed25519 outright —
> `ssh-keygen` prints *ED25519 keys are not allowed in FIPS mode* — and FIPS is
> on for every profile but the unclassified EMI laptop. An ed25519 key made
> before a box's FIPS reboot stops working after it. `cat /proc/sys/crypto/fips_enabled`
> says which a box is.

Check the host-key fingerprint against the server before you accept it, then put
that public key in `C:\Users\svc_powerstrux\.ssh\authorized_keys` (a normal
user, **not** an administrator — administrators' keys live in
`C:\ProgramData\ssh\administrators_authorized_keys` instead, which is the
commonest reason key auth appears to do nothing).

Then in `/opt/it/site.yml`:

```yaml
powerstrux_offload_transport: sftp
powerstrux_offload_sftp_dest: "svc_powerstrux@10.10.99.100:/C:/Evidence/PowerStrux"
```

and `sudo it-powerstrux offload test`.

**Why this is defensible.** Each week's folder already carries a sha256
`MANIFEST.txt` naming host, profile and baseline, and the box keeps its own copy
under `/opt/ia/powerstrux-offload/` until `ia_retention` prunes it. So an
auditor can verify the hashes, and a report altered on the server disagrees with
the box that produced it. The transport uses FIPS-approved crypto, the private
key never leaves the box, and there is no password anywhere.

**What it does not give you.** Non-repudiation. If you need the boxes to *prove*
they produced a given report, sign the manifest — a per-box GPG key, public
halves handed to the auditors — rather than relying on the copy comparison.
Worth doing if an assessor asks; not worth doing pre-emptively.

### Mounting a file share on a FIPS box (SSH, not SMB)

SMB does not work on a FIPS box against a server that is not domain-joined —
see trap 11 and `compliance.md`. Until the AD join, use SSH. The crypto is
FIPS-approved, it needs no KDC, and it is not subject to the 20-connection cap
Windows client editions put on SMB.

**On the Windows machine, once, as Administrator:**

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd
New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server' -Enabled True `
  -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22

New-LocalUser -Name svc_ubuntu -Description "Ubuntu file access"
icacls "C:\Shares\Sentry" /grant "svc_ubuntu:(OI)(CI)M"
```

> **Do not make the service account an administrator.** Windows OpenSSH reads a
> normal user's keys from `C:\Users\<user>\.ssh\authorized_keys` but an
> administrator's from `C:\ProgramData\ssh\administrators_authorized_keys`,
> and that difference is the single most common reason key auth "silently
> doesn't work".

**On each Ubuntu box:**

```bash
sudo it-sshfs add --name sentry_share \
  --remote svc_ubuntu@10.10.99.100:/C:/Shares/Sentry \
  --group sentry
```

**For a fleet, do not type this at eight consoles.** Put the settings in
`/etc/stig-build/sshfs.conf` once, carry it in the baseline, and each box
becomes two short commands:

```bash
sudo it-sshfs add                       # reads NAME, REMOTE, GROUP from the file
sudo it-sshfs install-key sentry_share  # asks for the service account password ONCE
sudo it-sshfs test sentry_share
```

`install-key` puts this box's public key into the service account's
`authorized_keys` over SSH, in one session, and is idempotent — so each box adds
its own line and the file accumulates into the fleet. After it runs, the key is
what authenticates and the password is not used again. There is no clipboard
between the machine holding these instructions and an air-gapped console, so
"paste this" means "type this", and a base64 key is the wrong thing to type.

The file to carry (`roles/it_scripts/files/sshfs.conf.example` is shipped as
`/etc/stig-build/sshfs.conf.example`):

```
NAME=sentry_share
REMOTE=svc_share@10.10.99.100:/E:/Shared Folders/Sentry_Share
GROUP=sentry
```

**A path with a space needs the whole `--remote` argument quoted** when given on
the command line, and the drive letter stays in it:

```bash
sudo it-sshfs add --name sentry_share \
  --remote 'svc_share@10.10.99.100:/E:/Shared Folders/Sentry_Share' \
  --group sentry
```

Two different quoting problems hide behind that. The shell splits the argument
unless you quote it — obvious enough. Less obvious: **`sftp` splits its own batch
commands on whitespace too**, so `cd /E:/Shared Folders/X` becomes `cd
/E:/Shared` and fails on a directory that plainly exists. Every path the offload
jobs and `it-sshfs test` hand to `sftp` is quoted for that reason. A path
containing a double quote is refused outright rather than silently producing a
share that never mounts.

It generates a key, shows the server's host-key fingerprint for you to check,
and prints the public key to install. Paste that line into the service account's
`authorized_keys` on Windows, then:

```bash
sudo it-sshfs test sentry_share
```

One machine-authenticated mount at `/media/sentry_share`, usable by every member
of `sentry` and nobody else. The private key stays on the box at 0600; there is
no password on disk, which is better than the credentials file the SMB path
needed.

**For the audit offload**, set in `/opt/it/site.yml`:

```yaml
usg_audit_offload_sftp_enabled: true
usg_audit_offload_sftp_dest: "svc_ubuntu@10.10.99.100:/C:/Shares/Audit"
usg_audit_offload_sftp_key: /etc/stig-build/ssh/sentry_share
```

then `sudo it-offload apply` and `sudo it-offload test`. It takes precedence
over the SMB block, scp's straight to the server with nothing left mounted, and
keeps `StrictHostKeyChecking` on — so the host key must be pinned, which
`it-sshfs add` has already done.

**When the domain controller lands**, the access model does not change: a
machine credential, one mount, group access. Only the transport moves to
`sec=krb5` with a keytab and `kinit -k`.

The units *are* the registry — mountpoints under `/media/smb/<name>` (under `/media` so GNOME's Files lists them; shares created earlier stay at `/mnt/smb` and keep working), no second state file to drift.

### When it will not mount

### Probing a share before you add it

```bash
sudo it-smb test //192.168.1.51/FileServer
sudo it-smb test '\\192.168.1.51\FileServer' --user svc_audit --domain CORP
sudo it-smb test //fileserver/Public --guest
```

A **UNC path** probes a share this box does not manage and **configures
nothing** — no unit, no credentials file, no mountpoint. It checks reachability,
asks the server whether that share name actually exists, and then does a
read-only mount that it undoes.

The share-name check is the part worth having: `mount` cannot tell a **wrong
share name** from **a share you may not reach** — both come back the same way.
`smbclient -L` asks the server outright, and when the name is wrong it prints
the shares the server does offer. (Plenty of servers refuse that listing; the
probe says so and carries on to the mount.)

Credentials are prompted, never taken as an argument — a password on a command
line is in `ps` for every user on the box and in shell history — and live in a
`0600` temporary file removed on exit, Ctrl-C included. Backslashes are accepted,
so a UNC pasted from Windows works as-is.

**Type the username the way Windows shows it.** `ASPLAB\acase.asp`,
`acase.asp@asplab.local` and a plain `acase.asp` all work: the domain is split
out and passed to `mount.cifs` as a separate `domain=` field. It has to be
separate — a backslash inside `username=` is read literally by some servers and
stripped by others, which is why `DOMAIN\user` "sometimes works", the least
useful behavior available.

**`mount error(2)` means the share name does not exist on that server** — not a
credential problem. cifs returns the same `NT_STATUS_BAD_NETWORK_NAME` whether
the name is wrong or your account cannot see the share, so check the spelling
first: `\\server\Share` is case-insensitive but not fuzzy, and `FileServer`,
`Fileserver$` and `Files` are three different shares.

A **bare name** is the other question entirely: diagnose a share this box
already manages. `it-smb test <name>` walks the chain in order and stops at the
first thing that is actually wrong:

```
  cifs-utils installed
  credentials /etc/stig-build/smb/audit-logs.cred (600)
  logsrv.corp.local does NOT resolve. DNS, /etc/hosts, or use an IP.
```

If it gets as far as a mount attempt, it captures **both** stderr and the kernel log — cifs puts the useful part in `dmesg`, which is why `mount error(13)` on its own tells you nothing — and translates the status code:

| What cifs says | What it tells you |
|---|---|
| `NT_STATUS_LOGON_FAILURE` | username, password or domain is wrong |
| `NT_STATUS_ACCESS_DENIED` | account is valid; no permission on the share |
| `NT_STATUS_BAD_NETWORK_NAME` | the share does not exist on that server |
| `mount error(95)` | dialect rejected — try `--vers 3.0` or `2.1` |
| `mount error(128)` | keyring rejected the credentials — suspect crypto/FIPS |

**On a FIPS host** the diagnosis warns when a share uses NTLM: if every check above is green and authentication still fails, that is the first thing to test.

Credentials live one file per share in `/etc/stig-build/smb/<name>.cred`, `0600 root:root`, prompted with the input masked and never written to the repo. `it-smb remove` shreds them.

## 4.4b Offload logs to a share (closed space)

The weekly `/etc/cron.weekly/audit-offload` job stages the rotated audit trail locally. In the closed space it can also collect container logs and push everything to an SMB share. **Off by default.**

> **This job has never collected the PowerStrux reports** and does not now. Those go out weekly through `it-powerstrux offload` — §3.2d — which is ordered after the audit run and writes one dated folder per week. Configure that one if the reports are what you need off the box.

```bash
sudo it-offload              # what is collected, where it goes, when it last ran
sudo it-offload setup        # walk through the whole configuration
sudo it-offload test         # run it NOW -- do not wait a week
```

`setup` asks four things: collect container logs, collect the Open WebUI audit trail, push to a share, and the credentials. It writes to `/opt/it/site.yml`, so the settings **survive `ansible-pull`**. Re-running it is safe — keys are replaced, never duplicated.

Individual pieces, if you prefer:

```bash
sudo it-offload containers on      # collect `docker logs` for every container
sudo it-offload push on|off        # the remote-share copy
sudo it-offload creds              # set share credentials (masked, written 0600 root-only)
sudo it-offload log 50             # last 50 lines of the run log
```

Settings take effect on the **next pull** — the job is a template rendered by `usg_remediate`, so `it-offload apply` tells you the command rather than writing a second copy of the job that could drift from the role's.

### What lands where

| Archive | Contents |
|---|---|
| `audit-<host>-<date>.tar.gz` | the rotated auditd logs, and nothing else |
| `logs-<host>-<date>.tar.gz` | container logs + any extra files you named |

Kept separate on purpose: the AU-4 artifact an assessor opens should hold the audit trail alone.

### Credentials

Never in the repo. `it-offload creds` prompts twice with the input masked and writes `/etc/stig-build/audit-offload.cred` as `0600 root:root`. The pull also warns if the push is enabled and that file is missing, rather than letting the first failure be a silent cron job a week later.

### Two behaviors worth knowing

**The local copy is always kept**, including when the push succeeds. A share that is unreachable, full or misconfigured must never be why an audit trail went missing — the push is a copy, and its failure is loud (logged, non-zero exit so cron reports it) but never destructive.

**The share is mounted on demand and unmounted straight after.** One left permanently mounted is a path onto the box and a boot-time dependency on a server that may not be there.

> `usg_audit_offload_command` **replaces the whole job**, staging included. It predates the above and is kept for a site already pushing to a SIEM its own way.

## 4.4c Forgot the apt command? `it-repo howto`

```bash
it-repo howto              # every section
it-repo howto fix          # just one: apt|find|fix|remove|hold|deb|offline|python|snap|after
it-repo howto | grep -i purge
```

A reference, not a wrapper — it prints commands and runs none, so it is safe to hand to
anyone and needs no sudo. Sections: everyday `apt`; finding what is installed and **which
repo it came from**; fixing a half-installed system; removing; holding a version; single
`.deb` files; this box's local repo; **pip on 24.04** (why `pip install` refuses, and the
venv/wheel answers); snaps; and what apt alone does not finish, like a pending reboot.

Written for an air-gapped box, where there is no internet to search from.

## 4.4d Get a new baseline onto an air-gapped box (`it-pull load`)

`it-repo` carries **packages** in on media. This carries **the baseline itself**, so a
fielded box can take a new `it-*` script or a STIG fix without ever reaching
`git.asplab.com`.

```bash
# on a connected box, onto the same media as the apt mirror
git clone --mirror https://git.asplab.com/ASPLAB/ubuntu-stig-build.git baseline.git

# on the air-gapped box, with the media plugged in
sudo it-pull load            # finds it, shows what is coming, asks, then adopts it
sudo it-pull                 # normal from here on -- no network involved
```

`load` mirrors the clone to `/srv/baseline.git` and writes `REPO_URL=` into
`/etc/stig-build/pull.conf`, which every later `it-pull` reads. Repeat the two commands
whenever there is something new to carry; the mirror is replaced each time.

| | |
|---|---|
| **It checks what it found** | a repository is only accepted if its `main` branch actually contains `local.yml` and `roles/it_scripts`. A directory named `ubuntu-stig-build.git` proves nothing, and adopting the wrong clone means running someone else's playbook as root |
| **It shows what is coming** | the commits between what this box runs and what the media holds, before anything changes |
| **It makes you type `YES`** | the next pull executes that repository as root. This is the only moment to look. `--yes` substitutes for that keystroke when a person is not there — see below |
| **Admin only** | deliberately **not** in the `dta` sudoers grant that covers `it-repo load` |
| **Reversible** | set `REPO_URL=<network url>` in `/etc/stig-build/pull.conf`. **Deleting** the line does not work once a pull has run from the mirror: that pull repoints the checkout's origin at `/srv/baseline.git`, and with no `REPO_URL` `it-pull` falls back to the origin (verified) |

> **On EMI the admin cannot mount the media** (the polkit/udev carve-out restricts that to
> `dta`), and `it-pull load` is not granted to the DTA — on purpose. Packages carried in on
> media are one thing; the baseline is *executed as root* by the next pull, so whoever
> chooses it chooses what runs on the box. The two-step is: **the DTA copies** `baseline.git`
> off the media to somewhere on disk, then **the admin runs**
> `sudo it-pull load /path/to/baseline.git`. If you decide that risk is equivalent to the
> unsigned apt repo the DTA already loads, the grant can be widened — it is a policy call,
> not a technical one.

### No USB? Copy it over the network instead

Boxes in the lab are reachable over SSH before they are fielded, and a bare repo is
thousands of small files — SFTP does a round trip per file and can drop the modes. Send
one archive.

1. **On a connected box**, make the clone and pack it:

   ```bash
   git clone --mirror https://git.asplab.com/ASPLAB/ubuntu-stig-build.git baseline.git
   tar czf baseline.git.tar.gz baseline.git
   sha256sum baseline.git.tar.gz
   ```

   > **From a Windows lab PC, double-click `make-baseline.bat` instead.** Copy
   > `tools/ssd/make-baseline.bat` from this repo onto the removable SSD once;
   > from then on, plugging the SSD into a networked lab PC and running it
   > leaves a current `baseline.git.tar.gz` beside it, replacing the previous
   > one, plus a `.sha256` for step 3. It works from whatever drive letter the
   > SSD gets, refuses to overwrite a good archive if anything fails, and
   > checks the clone really is this baseline before packing — so a wrong
   > repository is caught in the lab rather than in front of a fielded box.
   >
   > **`make-baseline-github.bat` beside it does the same from GitHub**
   > (`casea1/ubuntu-stig-build`) instead of Forgejo — for a PC that is off the
   > lab network, or when GitHub is the one that is current. The repository is
   > private, so the first run opens a browser to sign in. Both scripts write
   > the same `baseline.git.tar.gz`, so the SSD only ever carries one baseline
   > and the archive's name does not say which repo it came from: the GitHub
   > one also writes `baseline.git.info.txt` naming the source, branch, commit
   > and build time. Read that before you carry the SSD out.

2. **Copy `baseline.git.tar.gz` to the box** — WinSCP (SFTP, port 22) from the file server,
   into your own home directory. You cannot write `/opt` over SFTP: the STIG `umask 077`
   and the directory modes stop it, and you should not be logging in as root.

3. **On the box**, check it arrived intact, then unpack it somewhere root owns:

   ```bash
   sha256sum ~/baseline.git.tar.gz          # must match step 1
   sudo install -d -m 0700 /opt/it/baseline-stage
   sudo tar xzf ~/baseline.git.tar.gz -C /opt/it/baseline-stage
   sudo it-pull load /opt/it/baseline-stage/baseline.git
   sudo it-pull
   ```

4. **Delete both copies** when the load reports OK — `it-pull` reads
   `/srv/baseline.git` from here on and the staged one is only confusing:

   ```bash
   rm ~/baseline.git.tar.gz
   sudo rm -rf /opt/it/baseline-stage
   ```

**Compare the hash, and do it on the box.** `it-pull load` verifies the repo is *this*
baseline and shows you the commits, but it cannot tell you whether the archive is the one
you built — the next pull runs it as root. On EMI this route does not exist at all: there
is no path onto the box from a network that is not in the space.

### Pushing a baseline over SSH (`--yes`)

The typed `YES` is there because the next pull runs the adopted repository as
root. It is also the one thing that cannot happen when the ADM-Toolkit pushes a
baseline to several workstations over SSH with `stdin` closed — so `load` grew a
flag rather than leaving people to fake a human with `ssh -tt` and a written
`YES\n`, which defeats the check by impersonating the person it exists to ask,
breaks silently if the prompt text changes, and fills the captured log with TTY
echo.

```bash
sudo it-pull load /opt/it/baseline-stage/baseline.git --yes
sudo IT_PULL_ASSUME_YES=1 it-pull load        # same thing, via the environment
sudo it-pull                                   # then a normal pull
```

**`--yes` skips the confirmation and nothing else.** The repository is still
verified by content, an invalid one is still refused with the same message and
the same exit status, and the mirror swap, root ownership, permissions, the
`HEAD` fixup and the 0600 `pull.conf` write all happen exactly as they do for a
person. A caller can only tell adopted from refused by the exit code — which is
what makes it safe to script.

It covers **both** routes: an explicit PATH and the auto-detect scan of attached
media, which share one confirmation.

Every adoption is logged to syslog (tag `it-pull`, facility `authpriv`), and one
made with `--yes` records that confirmation was bypassed and by whom:

```
it-pull: baseline adopted WITHOUT interactive confirmation (--yes) by austin_case_adm: /mnt/usb/baseline.git -> /srv/baseline.git
```

> A person at a terminal is unaffected. `sudo it-pull load /mnt/usb/baseline.git`
> still prompts and still needs `YES` typed.

> **Checking whether a box supports it yet:** `it-pull load --help` lists the
> flag. A box on an older baseline does not, which is how a caller can decide
> per box.

`sudo it-pull status` afterwards shows `repo : /srv/baseline.git`, which is how you tell a
box is on carried media rather than the network.

## 4.4e Old Ubuntu 22.04 VMs (the `legacy` profile)

The 22.04 VMs being decommissioned get the basics without the 24.04 build:
the 24.04 fleet's **audit rules** (added, never replacing), the **DCSA banner**,
the **scan and check commands**, and the weekly scan. Fully offline: packages
from the box's own apt mirror (22.04 main + universe), everything else from the
same `baseline.git.tar.gz` the 24.04 boxes use (§4.4d).

**Not touched:** accounts, PAM, sudo, firewall, FIPS, `auditd.conf`, the audit
lock (`-e 2`), and anything of **PowerStrux's** -- its module, config, schedule
and `/opt/_AuditFiles`. Verified byte-for-byte against a 22.04 box with
PowerStrux-style files and audit rules in place.

**First time on each VM**, with `baseline.git.tar.gz` in your home directory:

```bash
sudo apt-get install -y git
sudo install -d -m 0700 /opt/it/baseline-stage
sudo tar xzf ~/baseline.git.tar.gz -C /opt/it/baseline-stage
sudo git --git-dir=/opt/it/baseline-stage/baseline.git show main:tools/legacy/bootstrap.sh | sudo bash
```

It installs `ansible`, `auditd`, `libopenscap8` from the mirror, keeps the
baseline at `/srv/baseline.git` (as `it-pull load` does), records the profile
as `legacy`, and runs the first pull.

**Then check:**

```bash
sudo it-audit          # rules loaded, lock state, days of audit log kept
sudo it-oscap          # a STIG scan now -> /opt/ia/oscap/manual/
sudo it-checklist      # the org checklist
```

**Updating later** is the 24.04 routine: carry a new archive, `sudo it-pull load`,
`sudo it-pull`.

> **If the audit rules are locked (`-e 2`)** -- the STIG's own setting, so likely
> on a hardened VM -- `it-audit` stages the new rules and they load at the next
> **reboot**. `sudo it-audit` afterwards says whether they did.
>
> **Watch `it-audit`'s retention line.** More rules means more log per day. If
> auditd's size limits would now keep fewer days than PowerStrux reports on (8),
> it warns; raise `max_log_file` or `num_logs` in `/etc/audit/auditd.conf` --
> `it-audit` deliberately does not change it.
>
> **Expect red on `it-checklist`** for what these VMs never had (FIPS, disk
> encryption, GRUB password). That is accurate, not a fault of the pull.

**From the ADM-Toolkit.** A legacy VM runs the same `it-pull` as the 24.04
fleet, so the toolkit's routine works unchanged once the VM has been
bootstrapped: push the baseline with `sudo it-pull load <path> --yes`, then
Linux > Baseline > Apply (`it-pull`). `it-pull load --help` lists `--yes`; a
VM on an older baseline does not have it yet, so load that one by hand once.
The FIRST install is still the bootstrap above -- `it-pull` does not exist on
the VM until it has run.

**The other commands on a legacy VM.** Hand-run, admin-only (`sudo`), and the
pull itself still changes no account, PAM, sudo or firewall setting:

| Command | On a legacy VM |
|---|---|
| `it-passwd`, `it-users`, `it-adduser` | as on 24.04. Passwords are checked against the VM's own `pwquality` policy, which may be weaker than the fleet's. `it-users` never warns that "the pull will recreate" an account here: legacy does not manage accounts |
| `it-stig`, `it-ckl` | scan + checklist against the **22.04** content. Needs DISA's *Canonical Ubuntu 22.04 LTS STIG* `*Manual-xccdf.xml` copied into `/opt/ia/stig/content/` once (public.cyber.mil, unclassified). No answers file ships for 22.04, so what SCAP cannot judge stays Not_Reviewed |
| `it-inventory`, `it-net`, `it-serial` | as on 24.04. `it-serial` is admin-only here: the engineers' sudo grant comes from the 24.04 build |
| `it-repo` | `enable` asks first: it parks **every** apt source, the ADM-Toolkit mirror included |
| `it-repair` | `check` as on 24.04, minus `fips` and `creds`. `fix` repairs only `codeserver`, `rdp` and `units`; everything else is reported, never changed |
| `it-rdp`, `it-xrdp` | RDP sessions, and turning RDP on -- below |

**VS Code desktop on a legacy VM.** `code` is in the jammy mirror, so
`sudo apt install code`. The pull has already answered the package's two
online questions "no" -- it would otherwise add Microsoft's apt repository
(every later `apt update` then fails offline) and a `copilot` command that
downloads Copilot CLI -- and removes that repository where it was installed
before the answer. Extensions: with a 24.04 box's `/opt/vscode-extensions`
copied in, `sudo it-vscode link <user>` (no `--code-server-only`).

**Not available on legacy:** `it-domain` (a join rewrites PAM and
`nsswitch.conf`) and `it-set-classification` (legacy VMs have no
classification banner to set).

**RDP with XFCE on a legacy VM (opt-in, per VM).** Ask the VM what it needs
first -- this changes nothing:

```bash
sudo it-xrdp check xfce --update    # every package: installed / to install / NOT AVAILABLE
```

It lists every package, the full set apt would add (dependencies included),
and anything the VM's apt sources cannot supply -- **add those to the jammy
tree of the mirror**, then check again. When it says everything can be
installed:

```bash
sudo it-xrdp enable xfce            # checks again, sets site.yml, runs the pull
sudo it-xrdp                        # status: services, port, sessions, default desktop
```

| | |
|---|---|
| **Desktop** | `xfce`, or `gnome` only where the VM already has GNOME -- a full GNOME desktop is ~1 GB and is never installed by this. `sudo it-xrdp default xfce\|gnome` changes the VM's default now; each user can pick their own with `it-desktop xfce\|gnome` |
| **What it sets up** | xrdp + xorgxrdp, XFCE with a screen lock matching GNOME's idle time (locked for users, AC-11), the desktop selector, a polkit `.pkla` so a session does not open on a colord password prompt (22.04's polkit is 0.105 -- no JS rules), and a unit drop-in that re-creates `/var/log/xrdp.log` before every start: xrdp runs as user `xrdp` and cannot create it, so once anything deletes it xrdp dies with "error opening log file" and sesman follows ("pid file not found") |
| **DCSA notice** | the fleet's consent dialog at the start of every graphical session (xrdp skips GDM, so the GDM banner never shows over RDP); **Decline logs out**. Needs `zenity` (jammy main) -- without it the dialog is skipped and `it-xrdp` says so. SSH, console and GDM have the banner on every legacy VM regardless |
| **Login screen** | the 24.04 fleet's: navy background, white box, "GE Aerospace -- Authorized Use Only", the GE Aerospace logo (the same `dev_rdp_login_*` settings). Only those `ls_*` keys in `xrdp.ini`; xrdp reads them per connection, so the next login shows them with no restart |
| **What it leaves alone** | the rest of `xrdp.ini`, `sesman.ini` and PAM -- the package defaults. A sesman restart would end every live session |
| **Firewall** | only if the VM's ufw is active: 3389 rate-limited from `legacy_rdp_allow_from` (default any) |
| **Off** | `sudo it-xrdp disable` -- the pull **stops xrdp, which ends every open RDP session**, and removes what it placed and the ufw rule. Packages stay |

A VM whose xrdp was set up before this baseline is left alone, on and off.
If the pull stops with "cannot be set up from this VM's apt sources", nothing
was installed; it names the packages to add to the mirror.

**code-server on a legacy VM (opt-in, per VM).** The 24.04 fleet's own tasks,
run under 22.04's Ansible 2.10, so it behaves the same: a port is claimed at
each person's first `my-ide` and kept (§ "code-server alongside Remote-SSH").

1. Put Coder's `code-server` `.deb` in the **jammy** tree of the mirror. It is
   the same package as noble's, but the ADM media mirrors the two releases
   separately and the VM only looks in its own. `apt-cache policy code-server`
   on the VM shows a candidate when it is there.
2. On the VM:
   ```bash
   echo 'dev_code_server_enabled: true' | sudo tee -a /opt/it/site.yml
   echo 'dev_code_server_allow_from: 192.168.1.0/24' | sudo tee -a /opt/it/site.yml   # your engineers' subnet
   sudo it-pull
   ```
3. Engineers in `sentry` run `my-ide`. `sudo it-codeserver` shows who has which port.

This is the profile's one firewall change: **if the VM's ufw is active**, the
pull opens 8080–8099 to `dev_code_server_allow_from`, and closes it again when
code-server is turned off. A VM without ufw active is left alone. Turning it
off (`dev_code_server_enabled: false`, pull) removes everything it placed;
a VM that never had it is not touched at all, so an engineer's own
code-server there is safe.

**code-server extensions on a legacy VM.** The 24.04 boxes build the shared
extension store; a VM does not, so its code-server starts with none and,
offline, cannot fetch any. Carry a 24.04 box's store across:

```bash
# on a 24.04 box (about 3 GB uncompressed)
sudo tar czf ~/vscode-extensions.tar.gz -C /opt vscode-extensions
# copy it to the VM's home directory (WinSCP), then on the VM:
sudo tar xzf ~/vscode-extensions.tar.gz -C /opt && rm ~/vscode-extensions.tar.gz
sudo it-pull
```

The pull links it into `~/.local/share/code-server/extensions` for everyone
with a claimed port, and a new claim links itself -- nothing else in their
home is touched (`it-vscode ... --code-server-only`). Microsoft-licensed
extensions in the set (Pylance, C/C++, C# Dev Kit) and the Remote ones show
greyed out: code-server cannot run them. Carry a newer store the same way to
update it.

## 4.5 Suggested cadence

| Activity | Cadence |
|---|---|
| `apt upgrade` on connected boxes | monthly |
| Review pinned image tags for upstream releases | monthly |
| Rebuild custom images (picks up npm/PyPI fixes) | quarterly, or on advisory |
| `it-oscap` + archive the report | monthly, and after any change |
| Air-gap patch run (USB cycle) | quarterly, or on critical advisory |
| ClamAV signatures on air-gapped boxes | with each USB cycle |
| Out-of-cycle | any applicable critical/IAVA advisory |

---

# 5. AI stack (`ai` profile)

Two nodes. The hostname picks the role: `dev-ai1` → System 1 (front end + chat model), `dev-ai2` → System 2 (helpers).

## 5.1 First-time setup of a node

1. Install Ubuntu 24.04 **Server**, hostname `dev-ai1` or `dev-ai2`, Ubuntu Pro selected.
2. Set the peer's IP so the containers can reach it, in `/opt/it/site.yml`:
   ```yaml
   ai_system1_addr: 192.168.1.104
   ai_system2_addr: 192.168.1.105
   ```
3. Run the build (§1.4) with `PROFILE=ai`.
4. Reboot — the GPU driver and FIPS both need it.
5. Confirm the GPU:
   ```bash
   nvidia-smi
   ```
6. Fetch the models (§5.4) and bring the stacks up:
   ```bash
   sudo it-ai up
   sudo it-ai status
   ```

## 5.2 Control the stacks

```bash
it-ai up                     # every default stack, in dependency order
it-ai up open-webui          # just one
it-ai down | stop | restart [STACK]
it-ai status | logs <STACK>
it-ai stacks                 # what this node has
```

**Start order matters.** `open-webui` is a separate stack from `pgvector`/`pgbouncer`/`redis`, so it cannot `depends_on` them. `it-ai up` handles the ordering; started alone it retries until the pooler appears.

**Stacks behind a `profiles:` tag read "n/a" in Dockge.** That is correct for the run-and-exit tools (`hfcli`, `openwiki`) and the opt-in services (`vllm-granite`, `oikb`), not a fault.

## 5.3 Switch System 1's chat model

Both chat models are served across System 1's two 48 GB GPUs and only one fits at a time.

```bash
sudo it-ai model status
sudo it-ai model granite
sudo it-ai model gpt-oss
```

## 5.4 Fetch a model

```bash
sudo it-ai run hfcli hf download <hf-repo> --local-dir /<volume-mount>
sudo it-models                # what is present, and how big
```

Volume mounts and API names are in [reference.md](reference.md).

## 5.5 Carry models to an air-gapped node

```bash
# connected box
sudo it-model-export /mnt/usb --images     # models + encodings + all container images

# fielded box
sudo it-model-import /mnt/usb --images
sudo it-ai up
```

## 5.6 Renumber the nodes

```bash
sudo it-set-ip
```

Run it on each box. It rewrites the peer address in `site.yml`, the host `/etc/hosts` entry, and every stack's `.env`.

## 5.7 Compare a box against the repo

Engineers edit compose files on the box; Ansible overwrites them on the next pull.

```bash
sudo it-stack-diff        # /opt/stacks/*/compose.yaml vs the ansible-pull clone
```

For a genuine per-box exception use `compose.override.yaml` — nothing manages that file.

## 5.8 Update a LIVE AI node without touching the containers

Brings a running node up to date on everything **except** Docker and the compose stacks — STIG remediation, audit rules, SCAP content, `it-*` scripts, GRUB, accounts, ClamAV, USBGuard.

```bash
sudo it-pull            # skips ai-runtime and ai-gpu by default -- this IS the safe path
```

`it-pull full` is equally container-safe and adds packages and a scan. Only `it-pull ai`
opts into the runtime. The long form is unchanged if you prefer it:

```bash
sudo systemd-run --unit=stig-build --collect \
  ansible-pull -U https://git.asplab.com/ASPLAB/ubuntu-stig-build.git -C main \
  -i localhost, local.yml -e deployment_profile=ai \
  --skip-tags ai-runtime,ai-gpu
```

Watch it: `sudo it-pull log` (or `sudo journalctl -u stig-build -f` for the long form)

**What `ai-runtime` covers** — the three roles that can disturb a running container:

| Role | Why it is skipped |
|---|---|
| `ai_stack` | Installs/upgrades docker-ce and notifies `restart docker` |
| `docker_hardening` | Merges `/etc/docker/daemon.json`, notifies `restart docker` |
| `ai_compose` | Rewrites every `compose.yaml` and `.env`; recreates containers when `ai_compose_deploy` is true |

`ai-gpu` is `gpu_fips_module`, which installs kernel-module packages. Nothing needs it unless the kernel is about to change, so it stays out of a routine run.

**`ai_firewall` deliberately still runs.** It only adds ufw rules and never touches a container — and `usg_remediate` re-asserts ufw on every run, so *skipping* it is the risky choice: the AI ports could end up closed.

### The containers are safe; the HOST is not untouched

Nothing outside the `ai-runtime` roles runs `docker`, `docker compose`, or writes to `/opt/stacks` — the containers are not restarted, recreated, or reconfigured. But 28 roles still run against the host, and five of them can change something an engineer would notice. **Check these before you run it, especially with people on the box:**

```bash
echo "== usg fix: will it re-run? (want: disa_stig) =="
sudo cat /var/lib/usg-harden/applied-profile 2>/dev/null || echo "  NO STAMP -- usg fix WOULD RUN"
echo "== USBGuard: already on? (want: active) =="
systemctl is-active usbguard 2>/dev/null || echo "  not active -- this run would ENABLE it"
echo "== ufw: already on? =="
sudo ufw status 2>/dev/null | head -1
echo "== free VG space (disk_expand acts only if non-zero) =="
sudo vgs --noheadings -o vg_name,vg_free 2>/dev/null || echo "  no LVM"
echo "== RAM headroom for clamd (~2 GB) =="
free -g | awk '/^Mem:/{print "  total "$2"G  used "$3"G  available "$7"G"}'
echo "== FIPS (1 = already on, no reboot pending) =="
cat /proc/sys/crypto/fips_enabled 2>/dev/null
```

| What it tells you | If it looks wrong |
|---|---|
| **No `usg fix` stamp** — `usg fix disa_stig` would run, rewriting PAM and services. The one genuinely disruptive outcome | `-e usg_fix_enabled=false` |
| **USBGuard not active** — the run enables it and builds a policy from *currently attached* devices. A KVM or console dongle plugged in later gets blocked | `-e usbguard_enabled=false` |
| **ufw not active** — the run turns it on with default-deny. Published container ports are unaffected (they bypass ufw, trap 1), but SSH/Cockpit/Dockge follow the rule set | check `ai_firewall_allow_ports` first |
| **Free VG space** — `disk_expand` grows the root LV online. Safe, but it is a live filesystem operation | `-e disk_autoexpand=false` |
| **RAM** — `clamav_container` starts clamd, ~2 GB resident | `-e clamav_container_enabled=false` |

The cautious form, if any of the above is unexpected:

```bash
sudo systemd-run --unit=stig-build --collect \
  ansible-pull -U https://git.asplab.com/ASPLAB/ubuntu-stig-build.git -C main \
  -i localhost, local.yml -e deployment_profile=ai \
  --skip-tags ai-runtime,ai-gpu \
  -e usg_fix_enabled=false -e usbguard_enabled=false \
  -e disk_autoexpand=false -e clamav_container_enabled=false
```

That still delivers `usg_remediate` (audit rules, ufw re-assert, PAM checks), `scap_scan`, every `it-*` script, `grub_password`, accounts and inventory — which is the point of the run.

`scap_scan` runs a full OpenSCAP evaluation either way: several minutes of CPU, no service impact, but it is real load on a box doing inference.

### Before you run it

Confirm the box is where you think it is, and snapshot what you are protecting:

```bash
sudo it-stack-diff                       # on-box compose vs the repo -- expect differences, that is the point
docker ps --format '{{.Names}}\t{{.Status}}' | tee /tmp/before.txt
sudo it-checklist | head -2              # which baseline it is on now
```

A dry run is available but noisy — `--check` reports "skipped" for every `command`/`shell` task, so read it as an indicator, not a contract:

```bash
sudo ansible-pull -U ... -C main -i localhost, local.yml \
  -e deployment_profile=ai --skip-tags ai-runtime,ai-gpu --check --diff
```

### Two things that will still happen

- **`clamav_container` will start a container.** Not AI, but it is a container, and clamd holds ~2 GB resident. On a node under GPU/RAM pressure decide deliberately: add `-e clamav_container_enabled=false` to skip it, and accept that antivirus does not detect on that box (see trap 4).
- **`usg_remediate` restarts auditd and re-asserts ufw.** That is the point of the run, but audit rules may need a reboot to reach the kernel (trap 13). The containers survive both.

### Afterwards

```bash
docker ps --format '{{.Names}}\t{{.Status}}' | diff /tmp/before.txt -   # nothing should have moved
sudo it-checklist
sudo it-stack-diff                       # unchanged from before the run
nvidia-smi
```

## 5.9 Moving the docker asset root (one-time, off /opt/it/docker)

The build contexts and the dormant consolidated compose used to live in
`/opt/it/docker`. They now live in `/opt/docker` (`docker_assets_dir`).

**Why.** `/opt/it` is `root:sudo 2770` — no traverse bit for anyone else — so
nothing under it can be reached by a non-admin, however the files themselves are
owned. The AI team reviews these, so they were walled off from the one group
that needs them. Not `/opt/stacks` either: that is Dockge's `DOCKGE_STACKS_DIR`
and every subdirectory in it is presented as a stack, so `build/` and `grafana/`
would appear in the UI as entries nobody can deploy.

**What is live in there.** Almost nothing. Every stack's own assets — `fips_off`,
`.env`, `nginx.conf`, `prometheus.yml` — live in `/opt/stacks/<stack>/` and are
mounted relatively, so the FIPS carve-out does **not** depend on this path. The
one exception was `prometheus`, which bind-mounted
`/opt/it/docker/grafana/prometheus.yml` by absolute path. That is now
`./prometheus.yml`, which is the file `ai_compose` has been rendering all along.

### The one file that is not reproducible

`grafana/prometheus.yml` on the box is **hand-maintained**. It was never the
rendered one — the template wrote to `/opt/stacks/prometheus/prometheus.yml` and
the compose read the other path, so the managed file was dead text. A pull
recreates everything else in the new root from templates; it cannot recreate
that. **Copy it before you remove anything**, and diff it against the template's
output so nothing hand-added is lost:

```bash
sudo diff -u /opt/it/docker/grafana/prometheus.yml \
             /opt/stacks/prometheus/prometheus.yml
```

Differences to expect: the rendered one points `vllm-metrics` at
`ai_system1_addr` (so `it-set-ip --peer` renumbers it) where the hand-made one
carries a literal address. That difference is the bug being fixed. **Any other
scrape job in the live file is one somebody added and the template does not
know about** — add it to `roles/ai_compose/templates/prometheus.yml.j2` and push
before you go further, or it is lost at the recreate.

### Steps

```bash
# 0. Confirm the pull will not deploy. If site.yml has flipped this to true,
#    `it-pull ai` recreates EVERY stack, not just prometheus.
grep -r ai_compose_deploy /opt/it/site.yml /etc/stig-build/site.yml 2>/dev/null
docker ps --format '{{.Names}}\t{{.Status}}' | sort > /tmp/before.txt

# 1. Keep a copy of the live config, off the box if you can.
sudo cp -a /opt/it/docker/grafana/prometheus.yml /root/prometheus.yml.asbuilt

# 2. Pull. `ai`, NOT a plain `it-pull` -- ai_compose is tagged ai-runtime and a
#    light pull SKIPS it (--skip-tags ai-runtime,ai-gpu), so nothing would be
#    created. This renders the new root; it deletes nothing, and with
#    ai_compose_deploy=false (the default) it recreates no container.
sudo it-pull ai

# 3. Check the new root looks right, that nothing moved, and that the old root
#    holds only what you expect to lose.
docker ps --format '{{.Names}}\t{{.Status}}' | sort | diff /tmp/before.txt -
ls -la /opt/docker /opt/docker/build
sudo diff -r /opt/it/docker /opt/docker 2>&1 | head -40

# 4. Apply the prometheus mount change. A reboot does NOT do this -- the daemon
#    restarts the container it already has and never re-reads compose.yaml.
cd /opt/stacks/prometheus && sudo docker compose up -d
sudo docker exec prometheus-standalone cat /etc/prometheus/prometheus.yml | head
curl -s localhost:9091/api/v1/targets | head -c 400     # every target 'up'

# 5. Only now, and only once 4 is confirmed, retire the old tree.
sudo rm -f  /opt/stacks/ai                              # a symlink to the old root
sudo rm -rf /opt/it/docker
```

Step 5 also clears the stale `/opt/stacks/ai` symlink, which pointed at the old
root and would otherwise be a dead entry in Dockge and an EACCES for the AI
team's group.

> **The failure mode if you skip step 4.** Nothing breaks today: a running
> container holds the bind-mounted inode in its mount namespace, so moving the
> source underneath it changes nothing until the container is recreated. It
> breaks at the next recreate or reboot, and it breaks badly — a bind mount
> whose source is missing makes Docker create a **directory** at that path, so
> Prometheus starts against a folder where its config should be and the fault
> reads as an image problem (trap 12z).

### Afterwards

`it-aiops` covers both roots, so once it is on, `sudo it-aiops refresh` opens
`/opt/docker` to the AI team — which was the point.

## 5.10 Connect an IDE

Client-side setup. Point Continue (VS Code) at System 1's OpenAI-compatible endpoint:

```yaml
models:
  - title: gpt-oss-120b
    provider: openai
    apiBase: http://dev-ai1:8000/v1
    model: gpt-oss-120b
    apiKey: none
```

Use vLLM's `--served-model-name`, not the Hugging Face repo path. Names are in [reference.md](reference.md).

## 5.11 Give the AI stack managers access (`aiops`)

The `aiops` group manages the AI stack. `it-aiops` gives it **read and write**
access to `/opt/stacks` and `/opt/docker`, and a short list of look-only
commands through sudo. It is run by hand: **no pull, no compose file
rewritten, no container touched.**

**What they get:** read + write on **everything** under both folders — compose
and config files, every `.env` (the passwords and keys), hidden files, the
build contexts, magpie's `ssh` folder — including files and stacks created
later (a default ACL on each folder). Plus `sudo it-docker` (ps, check, audit,
ports, compose, config, df), `sudo it-stack-diff` (and `--full`),
`sudo it-baseline --stdout`. Accepted by the site owner, 2026-09-26.

**What they do not get:** `/opt/it/site.yml`, the `docker` group
(root-equivalent), a sudo command that stops, starts or restarts a container —
and **private keys** (magpie's `ssh/id_*`, found by content). That last one is
not a policy choice: an ACL entry makes the key show as `0640`, and OpenSSH
refuses a key others can read (*"UNPROTECTED PRIVATE KEY FILE"* — verified).
magpie mounts `./ssh` live, so a grant would break its git sync at the next run
without any container being restarted. They can still add, replace and remove
files in that folder; only the existing keys' contents are held back.

> **An edit to a managed file lasts until the next `it-pull ai`.** That pull
> rewrites every stack's `compose.yaml`, `.env`, `nginx.conf` and
> `prometheus.yml` from the repo (gotcha 2) — a changed password or setting is
> silently put back. `compose.override.yaml` is never touched, so a per-box
> change belongs there. A light `it-pull` and `it-pull scripts` do not touch
> the stacks at all.
>
> **An edit does nothing until the stack is redeployed** (Dockge, or an admin
> running `docker compose up -d` in that folder). Changing a database password
> in `.env` does NOT change it in the database — Postgres keeps the password
> its volume was created with (gotcha 6).

1. Get the script onto the node. `it-pull scripts` ships scripts and nothing
   else — no apt, no `ai_compose`, no docker:
   ```bash
   sudo it-pull scripts
   ```
2. Turn it on, and add the people:
   ```bash
   sudo it-aiops on
   sudo it-aiops add <user>          # effective at their NEXT login
   ```
   `on` also writes `ai_ops_enabled: true` to `/opt/it/site.yml`. That is what
   stops a later `sudo it-pull ai` from reverting it — the pull runs this same
   script, so it applies the same rule. Running `on` again upgrades a box that
   had the older read-only grant.
3. Check:
   ```bash
   sudo it-aiops                     # grant, members, what they can edit
   ```
   It opens every granted file as a member and names any it cannot read or
   edit. If it names some, `sudo it-aiops refresh`.

> **They must type `sudo` in front** of the `it-*` commands. The scripts live in
> `/opt/it`, which a non-admin cannot traverse, so a bare `it-docker` says
> *command not found* — verified. sudo resolves the path as root.
>
> **It asks for their password**, on purpose: the STIG requires sudo to
> authenticate. The grant is exact argument forms, because a bare command in
> sudoers permits **any** arguments — and `it-stack-diff --out` writes as root
> (trap 12ad).

To take it away: `sudo it-aiops off`. It removes the grant, every `aiops` ACL
entry and the default ACLs, and records `false` in `site.yml`. The group and
its members are kept, so `on` restores them.

## 5.12 Back up the AI databases (`it-ai-backup`)

`it-ai-backup` backs up what cannot be re-downloaded: when you run it, and weekly on a node where the schedule is turned on (opt-in, below).
It finds the work on the box itself, so the same command is right on both nodes:

| Node | Backed up |
|---|---|
| System 1 (dev-ai1) | **`pgvector` / `openwebui`** — Open WebUI's users, chats, knowledge bases, settings **and every embedding** (`VECTOR_DB: pgvector`), so a restore needs no re-embedding. The `open-webui` volume (uploads, audit log; its `cache` is skipped) |
| System 2 (dev-ai2) | `mlflow-db` / `mlflow` (experiments, runs, registry), and the volumes `mlflow-artifacts`, `lgtm-data` (Grafana/Loki/Tempo/Prometheus history), `magpie_state`, `magpie_artifacts`, `magpie_logs`, `magpie_repos` |

**The Postgres volumes (`pgvector-data`, `postgres_mlflow_data`) are never
tarred**, deliberately: a file copy of a RUNNING database is torn mid-write and
may refuse to start. `pg_dump` above is the consistent copy of the same data.
`lgtm-data` is copied live too; its time-series stores tolerate that (at worst
the last few minutes are lost), and a box with little free space can leave it
out by setting `VOLUMES` in `/etc/stig-build/ai-backup.conf`.

Each Postgres container's roles go too (`globals-*.sql`), so a restore keeps the
password `.env` already has. **Not** backed up: model weights (re-fetchable,
huge), redis (a cache), any `.env` or `/etc/stig-build/*.pw` — those never
leave the box.

**It does not touch a live service.** Nothing is stopped, restarted or
reconfigured; `pg_dump` reads one consistent snapshot over the container's own
socket (not through pgbouncer, so the app keeps its pool) while reads and writes
carry on; everything runs at idle priority; and it **refuses to start** if the
backup could leave the disk under 20 GB free, because `/var/lib/docker` is
usually on that disk. Tested against `pgvector:pg16-trixie` with writes running
during the dump and a server `statement_timeout` of one second: no query failed,
and the dump held every row committed before it began. The one thing a dump
delays is **DDL** — don't upgrade Open WebUI while one is running (its startup
migration waits for the dump to finish).

### Take one

```bash
sudo it-ai-backup                 # what this node backs up, sizes, free space
sudo it-ai-backup run             # -> /var/backups/ai-stack/<host>-<date>/
sudo it-ai-backup verify          # restore it into a THROWAWAY container
```

`verify` is the proof the backup is usable: each dump is restored into a
separate Postgres (same image, never pulled, **no network**, capped at 2 GB /
2 CPUs, deleted afterwards) and it prints the tables and row counts that came
back — `chat`, `user`, `document_chunk` on System 1. Do it once after the first
backup and after any Open WebUI upgrade.

Three are kept (`KEEP` in `/etc/stig-build/ai-backup.conf`); an older one is
removed only after a new one succeeds. A failed run deletes its own partial
folder and keeps the previous good one. If `mlflow-artifacts` is too big for the
disk, `run --db-only` takes the databases alone, or set `BACKUP_DIR` to another
disk.

### Send them to a Windows host (once per node)

SFTP, the same way the offloads travel — SMB cannot authenticate from a FIPS
box (CLAUDE.md, "On a FIPS box..."). The Windows host needs OpenSSH Server.

1. On the node:
   ```bash
   sudo it-ai-backup dest svc-backup@winhost:/D:/Backups/AI
   ```
   The **leading slash** in `/D:/...` matters. It makes this box's key (ECDSA
   P-384; FIPS refuses ed25519), pins the Windows host key and prints the
   fingerprint — compare it on Windows with
   `ssh-keygen -lf C:\ProgramData\ssh\ssh_host_ecdsa_key.pub` — then prints one
   `ecdsa-sha2-nistp384 ...` line.
2. On Windows, put that line in the account's `authorized_keys`:
   `C:\Users\svc-backup\.ssh\authorized_keys` for a normal account, or
   `C:\ProgramData\ssh\administrators_authorized_keys` if it is an administrator.
   Use a **normal** account, and lock `D:\Backups\AI` to it plus Administrators:
   the dumps hold every user's chats and password hashes.
3. Back on the node: `sudo it-ai-backup test`, then `sudo it-ai-backup send`.

From then on: `sudo it-ai-backup run --send`. Each node lands in its own
folder (`D:\Backups\AI\dev-ai1\dev-ai1-<date>\`). `MANIFEST.txt` in each has a
SHA-256 per file — `Get-FileHash <file>` on Windows should match. Nothing ages
out copies on the Windows side.

### Weekly, automatically (opt-in, per node)

```bash
sudo it-ai-backup schedule on      # now, and in site.yml so pulls keep it
sudo it-ai-backup schedule         # on/off, next run, how the last one went
sudo it-ai-backup schedule off
```

Sunday 01:30 (plus up to 15 minutes) by default -- `ai_backup_calendar`. Each
run is `it-ai-backup run` with every safety above, and **sends over SFTP when
the destination above is set up**; until then it keeps the backup on the node
(3 kept) and says so in `it-ai-backup`. A run missed because the node was off
happens at the next boot, once the node has been up 15 minutes. A failed run
(including a failed send) shows in `sudo it-ai-backup` and
`journalctl -u it-ai-backup`.

### Restore

Restore into the **live** container only to recover, never to test (`verify`
tests). Stop the app that writes to it first, so nothing writes mid-restore:

```bash
cd /opt/stacks/open-webui && sudo docker compose stop open-webui     # System 1
sudo docker exec -i -e PGOPTIONS='-c statement_timeout=0' pgvector \
  pg_restore -U postgres -d openwebui --clean --if-exists --no-owner \
  < /var/backups/ai-stack/<folder>/db-pgvector-openwebui.dump
sudo docker compose start open-webui
```

`PGOPTIONS` matters: pgvector runs with a 5-minute `statement_timeout`, and a
large table's data load can exceed it. On System 2 the same shape with
`mlflow-db`, user `mlflow`, database `mlflow`, stopping the `mlflow` service.

A volume, with the app stopped:
```bash
sudo tar -xzf /var/backups/ai-stack/<folder>/vol-open-webui.tar.gz \
  -C "$(sudo docker volume inspect -f '{{.Mountpoint}}' open-webui)"
```

On a **rebuilt** node the volumes are empty: `it-pull ai` creates them and the
containers, then restore as above. Postgres takes its password from the volume,
not the env (gotcha 6), so a fresh volume uses the new `.env` and the restore
brings the data in under it.

---

# 6. Recovery

## 6.1 One account is locked out

Three bad passwords locks an account. From another admin session:

```bash
sudo faillock --user <name> --reset
```

## 6.2 Every account is locked out

Symptom: no console, no GDM, every password rejected, on a box that was working.

Cause, every time we have seen it: `/etc/pam.d/common-auth` has `pam_unix`'s `success=N` jump offset out of step with the modules beside it, so a *correct* password jumps over the auth modules and lands on `pam_deny`.

1. Boot a live USB, `chroot` into the install.
2. Restore the backup `usg_remediate` leaves beside it, or replace `common-auth` with a known-good stack.
3. Boot, and before doing anything else:
   ```bash
   sudo pam-auth-check
   ```

Prevention: `pam-auth-check` runs on every build and says plainly whether the stack can authenticate. Never reboot past a warning from it (§1.6).

## 6.3 Rotate or recover the LUKS passphrase

Changing it does **not** re-encrypt the disk and does **not** disturb TPM auto-unlock.

```bash
sudo blkid -t TYPE=crypto_LUKS -o device    # find the partition, e.g. /dev/nvme0n1p3
sudo cryptsetup luksChangeKey /dev/<part>   # current, then new twice
sudo cryptsetup luksDump /dev/<part>        # which slots are used
sudo cryptsetup luksAddKey /dev/<part>      # add another passphrase
sudo cryptsetup luksKillSlot /dev/<part> N  # remove an old one
```

> **Never kill your last passphrase slot and rely on the TPM alone.** A firmware or Secure Boot change alters the PCRs, and you would need a passphrase to get back in.

Re-vault `luks_passphrase` afterwards so a fresh image or a re-bind still authorizes.

## 6.4 TPM auto-unlock stopped working

A firmware, Secure Boot, or shim change alters PCR 7 and boot falls back to the passphrase prompt. Not a brick.

```bash
sudo it-luks              # what is bound
sudo it-luks-rebind       # unbind and re-bind to the current PCRs
```

Manual equivalent:

```bash
sudo clevis luks unbind -d /dev/<part> -s <slot>
sudo clevis luks bind -d /dev/<part> tpm2 '{"pcr_bank":"sha256","pcr_ids":"7"}'
sudo update-initramfs -u -k all
```

`clevis-tpm2` is a **separate package** on 24.04. Without it the bind fails with *"tpm2 is not a valid pin"*.

## 6.5 Antivirus is not detecting

```bash
sudo it-clamav test
```

A FAIL here means the box has no working antivirus, whatever any scan reports. On a FIPS box this is expected — OpenSSL refuses MD5, which is what ClamAV hashes content with, so the engine loads every signature and then scans zero bytes and calls everything clean.

The fix is the containerised engine, applied automatically by the build:

```bash
sudo ansible-pull ...          # clamav_container self-skips unless the host engine fails
sudo it-clamav test            # must PASS
```

On an air-gapped box the image has to be carried in first (§2.4). **Allow 60–90 seconds after any restart** — clamd binds its socket only after loading ~3.6M signatures, and a test run before then falls back to the broken host engine and looks identical to a broken container.

Once upstream ships a fix, `sudo it-clamav revert` hands scanning back to the host engine. It refuses unless the host `clamscan` detects an EICAR file first.

## 6.6 The build failed

```bash
sudo journalctl -u stig-build -e         # the tail is usually enough
systemctl status stig-build
```

Then fix the cause and re-run (§1.10) — it is idempotent.

Known ones:

| Symptom | Cause |
|---|---|
| `unable to get local issuer certificate` | lab CA not trusted (§1.3) |
| `Failed to enable unit: ... is masked` | a role tried to enable a service another role deliberately masked |
| Everything after one role is skipped | that role failed; the tail of the log names it |
| `ansible-galaxy` collection errors | box has `ansible-core`, not the full `ansible` package |

## 6.7 Black screen or instant disconnect over RDP

```bash
grep WaylandEnable /etc/gdm3/custom.conf     # must be false; reboot after a change
id xrdp                                      # must include ssl-cert
sudo systemctl status xrdp
sudo journalctl -u xrdp -u xrdp-sesman
```

Also: do not be logged into the same account at the physical console at the same time. GDM's console session holds D-Bus names the RDP session needs.

## 6.8 Is this box running the fix?

Every box records the baseline revision it last pulled. `it-checklist` prints it on its second line, and `it-vulnscan` stamps it into the report header:

```bash
sudo it-checklist | head -2
cat /etc/stig-build/profile
```

Compare against `git log --oneline -1` on the repo. `unknown` means the box predates this, or `ansible-pull` did not run from a git checkout. Re-run the build (§1.10) to bring it forward.

## 6.9 Audit rules are on disk but not loaded

The STIG sets auditd immutable (`-e 2`), and the kernel then **refuses new rules until a reboot**. Rules a pull added sit in `/etc/audit/rules.d` doing nothing, and every file-based compliance check still passes.

```bash
sudo auditctl -l | wc -l                                   # loaded in the kernel
sudo sh -c "cat /etc/audit/rules.d/*.rules | grep -cvE '^[[:space:]]*(#|$)'"
sudo grep -cvE '^[[:space:]]*(#|$)' /etc/audit/audit.rules # what usg fix wrote
sudo auditctl -s | grep enabled                            # 2 = immutable
sudo augenrules --load                                     # read the errors it prints
```

`rules.d` is `0750`, so the glob must be inside `sudo sh -c '...'` — your own shell expands it first and cannot read the directory, which looks exactly like an empty directory.

If the two counts disagree:

```bash
sudo augenrules --load     # works only when not immutable
sudo reboot                # what actually loads them under -e 2
```

`it-checklist` item 6 compares the counts and FAILs when they diverge.

## 6.10 A box drifted from the repo

Nothing reports drift automatically — `ansible-pull` runs only when someone runs it.

```bash
sudo it-stack-diff        # ai profile: on-box compose vs the repo
sudo it-checklist         # config-level drift
sudo it-oscap             # STIG-level drift
```

Re-running the build (§1.10) re-asserts everything the baseline owns.
