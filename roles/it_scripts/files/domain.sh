#!/usr/bin/env bash
# it-domain -- join this box to Active Directory, and check it before you do.
#
# The join itself is one realm command. Everything that goes wrong goes wrong
# BEFORE it -- DNS that does not carry the SRV records, a clock more than five
# minutes out, a blocked port -- or AFTER it, in the PAM stack. This walks both.
#
# READ THIS BEFORE JOINING. `realm join` installs libpam-sss, whose postinst
# runs `pam-auth-update`, which REGENERATES /etc/pam.d/common-auth. This build
# keeps usg_fix_pam_stack false by default because regenerating that file is
# how a box in this fleet became unloggable and needed live-USB recovery.
# `join` therefore backs the PAM stack up first and verifies it after, but you
# should still do it on a throwaway box first and keep a second root TTY open.
#
# Usage:
#   it-domain                    status: joined? sssd healthy? can it resolve a user?
#   it-domain preflight DOMAIN   every check, changing nothing
#   it-domain stage              download the join packages for an OFFLINE join
#   it-domain join [--short-names] DOMAIN   preflight, back up PAM, join, verify
#                                (--short-names: `user`, not `user@domain`; remembered)
#   it-domain names [short|full] how domain user names are written on this box
#                                (re-running with the current value re-applies it,
#                                with the RDP logon-right mapping)
#   it-domain test USER          look a domain user up and show what PAM would do
#   it-domain leave              unjoin, and restore the PAM backup
#   it-domain pam-restore        put the pre-join PAM stack back (recovery)
#   it-domain migrate [--yes] [--dry-run] LOCAL=DOMAIN-USER ...
#                                each person keeps their UID, home and files and
#                                signs in with the domain account (sss_override)
#   it-domain unmigrate [--yes] LOCAL ...   put the local account(s) back
#   it-domain migrations [--tsv] who has been migrated, and whether SSSD still knows
#   it-domain reapply            re-add overrides SSSD lost (a cleared cache, a re-join)
set -uo pipefail

BACKUP_DIR=/opt/it/domain-backup
LOG=/var/log/it-domain.log
PAM_FILES="/etc/pam.d/common-auth /etc/pam.d/common-account /etc/pam.d/common-password /etc/pam.d/common-session /etc/nsswitch.conf"
JOIN_PKGS="sssd-ad sssd-tools libnss-sss libpam-sss"
STAGE_DIR=/opt/it/ad-packages

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; GRN=$'\033[32m'; YEL=$'\033[33m'; RED=$'\033[31m'; R=$'\033[0m'
else B=""; DIM=""; GRN=""; YEL=""; RED=""; R=""; fi
say()  { printf '%s\n' "$*"; }
head2(){ printf '\n%s%s%s\n' "$B" "$*" "$R"; }
ok()   { printf '  %s[ OK ]%s %s\n' "$GRN" "$R" "$*"; }
warn() { printf '  %s[WARN]%s %s\n' "$YEL" "$R" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$RED" "$R" "$*"; FAILED=$((FAILED+1)); }
die()  { printf '%s%s%s\n' "$RED" "$*" "$R" >&2; logline "ERROR: $*"; exit 1; }
logline(){ printf '%s [%s] %s\n' "$(date -Is)" "${SUDO_USER:-root}" "$*" >> "$LOG" 2>/dev/null; chmod 0640 "$LOG" 2>/dev/null||true; }
FAILED=0

joined_realm() { realm list --name-only 2>/dev/null | head -1; }

# ---------------------------------------------------------------------------
# preflight -- everything that makes a join fail, checked before it can.
# ---------------------------------------------------------------------------
cmd_preflight() {
  local dom="${1:-$(joined_realm)}"
  [ -n "$dom" ] || die "usage: it-domain preflight <domain.example.mil>"
  FAILED=0
  head2 "Pre-flight for $dom"

  # --- the tools -----------------------------------------------------------
  local p
  for p in realm adcli kinit net; do
    command -v "$p" >/dev/null 2>&1 && ok "$p present" || bad "$p MISSING -- the ad_prep_packages set is not installed"
  done

  # --- identity ------------------------------------------------------------
  local fqdn; fqdn=$(hostname -f 2>/dev/null || hostname)
  case "$fqdn" in
    *.*) ok "FQDN is $fqdn" ;;
    *)   warn "hostname '$fqdn' is not fully qualified. AD wants host.domain."
         say  "         Keep the hostname; add to /etc/hosts, full name FIRST:"
         say  "           <this box's IP>  $(hostname).$dom  $(hostname)" ;;
  esac

  # --- DNS: the SRV records are what realmd actually discovers -------------
  if command -v dig >/dev/null 2>&1; then
    local srv; srv=$(dig +short -t SRV "_ldap._tcp.$dom" 2>/dev/null)
    if [ -n "$srv" ]; then
      ok "_ldap._tcp.$dom resolves:"
      printf '%s\n' "$srv" | sed 's/^/         /'
    else
      bad "_ldap._tcp.$dom returns NOTHING."
      say "         This box's DNS must be the domain controllers. Check /etc/resolv.conf"
      say "         and 'resolvectl status'. Nothing below will work until it does."
    fi
    # dig EXITS 0 with no records, so the exit code says nothing. Test the
    # output, exactly as the _ldap check above does.
    if [ -n "$(dig +short -t SRV "_kerberos._udp.$dom" 2>/dev/null)" ]; then
      ok "_kerberos._udp.$dom resolves"
    else
      warn "_kerberos._udp.$dom returns nothing -- Kerberos discovery will fall back"
    fi
  else
    warn "dig not installed (dnsutils) -- cannot check the SRV records"
  fi

  # --- clock: Kerberos refuses more than five minutes of skew --------------
  local off; off=$(chronyc tracking 2>/dev/null | awk -F': *' '/System time/{print $2}' | awk '{print $1}')
  if [ -n "$off" ]; then
    local abs; abs=$(printf '%s' "$off" | tr -d -- '-')
    if awk -v a="$abs" 'BEGIN{exit !(a < 60)}' 2>/dev/null; then
      ok "clock within 60s of its time source (offset ${off}s)"
    else
      bad "clock offset is ${off}s. Kerberos rejects more than 300s."
      say "         Point chrony at the domain controllers and let it settle."
    fi
  else
    warn "cannot read chrony tracking -- verify the clock by hand"
  fi
  case "$(grep -hE '^(server|pool)' /etc/chrony/chrony.conf 2>/dev/null | head -3)" in
    "") warn "no server/pool line in chrony.conf" ;;
    *)  say "         ${DIM}time sources: $(grep -hE '^(server|pool)' /etc/chrony/chrony.conf 2>/dev/null | awk '{print $2}' | tr '\n' ' ')${R}" ;;
  esac

  # --- reachability --------------------------------------------------------
  local dc
  dc=$(dig +short -t SRV "_ldap._tcp.$dom" 2>/dev/null | awk '{print $4}' | sed 's/\.$//' | head -1)
  dc="${dc:-$dom}"
  local port name
  for port in 88:Kerberos 389:LDAP 445:SMB 464:kpasswd 3268:GlobalCatalog; do
    name="${port#*:}"; port="${port%%:*}"
    if timeout 4 bash -c "cat < /dev/null > /dev/tcp/$dc/$port" 2>/dev/null; then
      ok "$dc:$port reachable ($name)"
    else
      bad "$dc:$port NOT reachable ($name)"
    fi
  done

  # --- the firewall on THIS box -------------------------------------------
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ok "ufw active (outbound is allowed by default; a join needs no inbound rule)"
  fi

  # --- what a join will do to PAM -----------------------------------------
  head2 "What the join will change"
  say "  ${DIM}realm join installs $JOIN_PKGS.${R}"
  say "  ${DIM}libpam-sss's postinst runs pam-auth-update, which REGENERATES:${R}"
  local f
  for f in $PAM_FILES; do [ -e "$f" ] && say "    $f"; done
  if command -v pam-auth-check >/dev/null 2>&1; then
    local v; v=$(pam-auth-check 2>&1 | tail -1)
    case "$v" in *OK*) ok "the current PAM stack authenticates ($v)" ;;
                 *)    warn "pam-auth-check says: $v" ;; esac
  fi
  say "  ${DIM}it-domain join backs these up to $BACKUP_DIR first;${R}"
  say "  ${DIM}it-domain pam-restore puts them back.${R}"

  head2 "Result"
  if [ "$FAILED" -eq 0 ]; then
    ok "no blockers found -- a join should succeed"
  else
    bad "$FAILED blocker(s) above. Fix them before joining."
  fi
  logline "preflight $dom: $FAILED blocker(s)"
  [ "$FAILED" -eq 0 ]
}

cmd_stage() {
  head2 "Staging the join packages for an offline join"
  install -d -m 0750 "$STAGE_DIR"
  say "  Downloading: $JOIN_PKGS"
  if apt-get install --reinstall --download-only -y $JOIN_PKGS >/dev/null 2>&1; then
    cp -n /var/cache/apt/archives/*.deb "$STAGE_DIR"/ 2>/dev/null || true
    ok "staged $(ls -1 "$STAGE_DIR"/*.deb 2>/dev/null | wc -l) .deb in $STAGE_DIR"
    say "  ${DIM}Carry these with the box. Install at join time with:${R}"
    say "    sudo apt install $STAGE_DIR/*.deb"
  else
    bad "download failed -- is the box online, or is an apt source unreachable?"
    return 1
  fi
  logline "stage: $(ls -1 "$STAGE_DIR"/*.deb 2>/dev/null | wc -l) packages"
}

backup_pam() {
  local ts; ts=$(date +%Y%m%d-%H%M%S)
  install -d -m 0750 "$BACKUP_DIR"
  local f
  for f in $PAM_FILES; do
    [ -e "$f" ] || continue
    cp -a "$f" "$BACKUP_DIR/$(basename "$f").$ts"
    cp -a "$f" "$BACKUP_DIR/$(basename "$f").latest"
  done
  ok "PAM stack backed up to $BACKUP_DIR (*.latest is what pam-restore uses)"
  logline "pam backup $ts"
}

cmd_pam_restore() {
  local f n=0
  for f in $PAM_FILES; do
    [ -e "$BACKUP_DIR/$(basename "$f").latest" ] || continue
    cp -a "$BACKUP_DIR/$(basename "$f").latest" "$f" && n=$((n+1))
  done
  [ "$n" -gt 0 ] && ok "restored $n file(s) from $BACKUP_DIR" || die "no backup found in $BACKUP_DIR"
  logline "pam-restore: $n file(s)"
}

cmd_join() {
  local dom="" admin="" a
  for a in "$@"; do
    case "$a" in
      --short-names|--full-names)
        install -d -m 0700 "$(dirname "$DOMAIN_CONF")"
        printf 'names=%s\n' "${a#--}" | sed 's/-names//' > "$DOMAIN_CONF" ;;
      -*) die "unknown option $a" ;;
      *) if [ -z "$dom" ]; then dom="$a"; else admin="$a"; fi ;;
    esac
  done
  [ -n "$dom" ] || die "usage: it-domain join [--short-names|--full-names] <domain.example.mil> [admin-user]"

  cmd_preflight "$dom" || {
    printf '\n  %sPre-flight found blockers.%s\n' "$YEL" "$R"
    printf '  Join anyway? [y/N] '; read -r a
    case "$a" in [Yy]*) ;; *) die "aborted" ;; esac
  }

  head2 "Before we change anything"
  say "  This will regenerate the PAM stack. If it goes wrong you can be locked"
  say "  out of every account on this box."
  say ""
  say "  ${B}Open a second terminal, log in as root, and leave it open.${R}"
  say "  ${DIM}Recovery: sudo it-domain pam-restore${R}"
  say ""
  printf '  Ready to join %s? [y/N] ' "$dom"; read -r a
  case "$a" in [Yy]*) ;; *) die "aborted -- nothing changed" ;; esac

  backup_pam

  [ -n "$admin" ] || { printf '  AD account with rights to join: '; read -r admin; }
  [ -n "$admin" ] || die "an admin account is required"

  head2 "Joining"
  if realm join --user="$admin" "$dom"; then
    ok "joined $dom"
    logline "joined $dom as $admin"
    # realm writes a fresh sssd.conf, so the name format is applied every join.
    apply_name_mode "$(name_mode)" && sssd_reload && ok "domain user names: $(name_mode); logon-right mapping applied"
    # A re-join starts SSSD's cache empty: put back anyone migrated before.
    [ -n "$(done_recs)" ] && { head2 "Re-applying earlier migrations"; cmd_reapply; }
  else
    bad "realm join FAILED -- nothing else was changed. The PAM backup is in $BACKUP_DIR."
    logline "join $dom FAILED"
    return 1
  fi

  head2 "Verifying the PAM stack survived"
  if command -v pam-auth-check >/dev/null 2>&1; then
    local v; v=$(pam-auth-check 2>&1 | tail -1)
    case "$v" in
      *OK*) ok "PAM stack still authenticates ($v)" ;;
      *)    bad "pam-auth-check says: $v"
            say "         ${B}Do not log out.${R} Recover with: sudo it-domain pam-restore" ;;
    esac
  else
    warn "pam-auth-check not installed -- verify a local login on the second TTY NOW"
  fi
  say ""
  say "  ${DIM}Next: it-domain test <a-domain-user>${R}"
  say "  ${DIM}Then decide sudo access -- AD group -> /etc/sudoers.d, or sssd's sudo provider.${R}"
  cmd_status
}

cmd_test() {
  local u="${1:-}"
  [ -n "$u" ] || die "usage: it-domain test <domain-user>"
  head2 "Looking up $u"
  if id "$u" 2>/dev/null; then ok "resolved through NSS"
  else bad "NSS cannot resolve $u -- check 'sssctl user-checks $u' and sssd's logs"; fi
  command -v sssctl >/dev/null 2>&1 && { head2 "What PAM would do"; sssctl user-checks "$u" 2>&1 | sed 's/^/  /' | head -25; }
}

cmd_status() {
  head2 "Domain"
  local r; r=$(joined_realm)
  if [ -n "$r" ]; then
    ok "joined: $r"
    realm list 2>/dev/null | sed 's/^/    /' | head -20
  else
    warn "not joined to any domain"
    say "    ${DIM}Check first: it-domain preflight <domain>   Then: it-domain join <domain>${R}"
  fi
  head2 "SSSD"
  if systemctl list-unit-files sssd.service >/dev/null 2>&1; then
    printf '  %-14s %s\n' "enabled" "$(systemctl is-enabled sssd 2>/dev/null)"
    printf '  %-14s %s\n' "active"  "$(systemctl is-active  sssd 2>/dev/null)"
  else
    say "  ${DIM}sssd not installed (installed at join time)${R}"
  fi
  say "  ${DIM}domain user names: $(name_mode)${R}"
  if [ -n "$(done_recs)" ]; then cmd_migrations; fi
  head2 "Kerberos"
  klist 2>/dev/null | sed 's/^/  /' || say "  ${DIM}no ticket cache for this user${R}"
  head2 "Clock"
  chronyc tracking 2>/dev/null | grep -E 'Reference ID|System time|Stratum' | sed 's/^/  /' \
    || say "  ${DIM}chrony not reporting${R}"
  say ""
}

cmd_leave() {
  local r; r=$(joined_realm)
  [ -n "$r" ] || die "not joined to any domain"
  local nmig; nmig=$(done_recs | wc -l)
  if [ "$nmig" -gt 0 ]; then
    warn "$nmig person(s) were migrated to domain accounts on this box (it-domain migrations)."
    say  "         After leaving they CANNOT log in, and their local accounts are NOT restored."
    say  "         To give them local logins back first:  sudo it-domain unmigrate --yes <names>"
    say  "         If you are re-joining instead, the overrides are re-applied by it-domain join."
  fi
  printf '  Leave %s? Local accounts are unaffected. [y/N] ' "$r"; read -r a
  case "$a" in [Yy]*) ;; *) die "aborted" ;; esac
  realm leave "$r" && ok "left $r" || bad "realm leave failed"
  printf '  Restore the pre-join PAM stack from backup? [Y/n] '; read -r a
  case "$a" in [Nn]*) warn "PAM left as-is" ;; *) cmd_pam_restore ;; esac
  logline "left $r"
}

# ---------------------------------------------------------------------------
# migrate / unmigrate / reapply -- a local account's person becomes their domain
# account, keeping the local UID, GID and home through an sss_override. Nothing
# is chown'd or copied: every file the person owns is already owned by that UID.
#
# The local passwd ENTRY is removed (userdel without -r; the private group is
# recreated at the same GID), not merely locked. With both present, `files`
# answers getpwuid() first, so sudo, id and logind would see the local name and
# sudo would refuse the person. Everything needed to recreate it exactly -- the
# passwd and shadow lines and the local groups -- is kept in $MIG_DIR/<local>.rec,
# which is also what tells local_accounts not to recreate the account, and what
# `reapply` restores the overrides from.
#
# THE OVERRIDES LIVE IN SSSD'S CACHE (/var/lib/sss/db). Deleting it -- a common
# SSSD fix -- or leaving and re-joining drops them, and every migrated person
# would come back with a new UID that owns none of their files. So: sssd pulls in
# it-domain-reapply.service every time it starts, which re-adds whatever is
# missing from the records and restarts sssd once (never twice in 10 minutes).
#
# Built for the ADM-Toolkit: no terminal needed with --yes, a whole batch in one
# session (one SSH connection per box), sssd restarted ONCE per batch (never per
# account), and one line per account, exactly six tab-separated fields (tabs and
# line breaks inside a field are replaced with spaces):
#   RESULT <op> <local> <domain> <outcome> <detail>
# outcome:
#   migrated | unmigrated | reapplied | would-migrate | already | ok -- done, or nothing to do
#   absent  -- that local account is not on this box (normal for a fleet-wide list)
#   skipped -- try again later (someone is logged in, a process is running)
#   failed  -- needs a person (unknown domain user, bad name, UID clash, tool refused)
# Exit: 1 if anything failed, else 3 if anything was skipped, else 0.
# ---------------------------------------------------------------------------
MIG_DIR="${IT_DOMAIN_MIG_DIR:-/etc/stig-build/domain-migrations}"
DOMAIN_CONF="${IT_DOMAIN_CONF:-/etc/stig-build/domain.conf}"
SSSD_CONF="${IT_DOMAIN_SSSD_CONF:-/etc/sssd/sssd.conf}"
CRON_DIR="${IT_DOMAIN_CRON_DIR:-/var/spool/cron/crontabs}"
LINGER_DIR="${IT_DOMAIN_LINGER_DIR:-/var/lib/systemd/linger}"
AS_DIR="${IT_DOMAIN_AS_DIR:-/var/lib/AccountsService/users}"
REAPPLY_UNIT=/etc/systemd/system/it-domain-reapply.service
REAPPLY_DROPIN=/etc/systemd/system/sssd.service.d/it-domain-reapply.conf
REAPPLY_STAMP=/run/it-domain-reapply.stamp
LOCAL_RE='^[a-z_][a-z0-9_.-]*$'
DOM_RE='^[A-Za-z0-9._-]+(@[A-Za-z0-9.-]+)?$'
N_FAIL=0; N_SKIP=0

clean() { printf '%s' "$1" | tr '\t\r\n' '   '; }
result() {   # op local domain outcome detail
  printf 'RESULT\t%s\t%s\t%s\t%s\t%s\n' "$(clean "$1")" "$(clean "$2")" "$(clean "$3")" "$(clean "$4")" "$(clean "$5")"
  logline "$1 $2 -> $3: $4${5:+ ($5)}"
  logger -p auth.notice -t it-domain -- "op=$1 local=$2 domain=$3 outcome=$4 by=${SUDO_USER:-root}${5:+ detail=\"$(clean "$5")\"}" 2>/dev/null || true
  case "$4" in failed) N_FAIL=$((N_FAIL+1)) ;; skipped) N_SKIP=$((N_SKIP+1)) ;; esac
}
mig_exit() { [ "$N_FAIL" -gt 0 ] && return 1; [ "$N_SKIP" -gt 0 ] && return 3; return 0; }

# Would SSSD let this domain user log in through PAM service $2? This is the
# account phase only (no password): it sees realm permit / simple_allow_* and
# the AD GPO logon rights. 0 = allowed, 1 = refused (reason on stdout),
# 2 = could not tell (no sssctl, or output not understood) -- never a refusal.
acct_allowed() {
  local out line
  command -v sssctl >/dev/null 2>&1 || return 2
  out=$(sssctl user-checks -a acct -s "$2" "$1" 2>&1) || true
  line=$(printf '%s\n' "$out" | grep -m1 'pam_acct_mgmt:')
  case "$line" in
    *": Success"*) return 0 ;;
    "") return 2 ;;
    *) printf '%s' "${line#*pam_acct_mgmt: }"; return 1 ;;
  esac
}

local_pw()   { getent -s files passwd "$1"; }
dom_pw()     { getent -s sss passwd "$1"; }               # the DOMAIN entry, never a same-named local one
running()    { pgrep -u "$1" >/dev/null 2>&1; }          # by UID
groups_of()  { getent -s files group | awk -F: -v u="$1" '{n=split($4,m,","); for(i=1;i<=n;i++) if (m[i]==u) {print $1; break}}' | paste -sd, -; }
field()      { sed -n "s/^$2=//p" "$1" | head -1; }
rec_of()     { printf '%s/%s.rec' "${MIG_DIR:?}" "$1"; }
done_recs()  { local r; for r in "${MIG_DIR:?}"/*.rec; do [ -e "$r" ] && grep -qx 'state=done' "$r" && printf '%s\n' "$r"; done; }
sssd_reload(){ systemctl restart sssd >/dev/null 2>&1; sss_cache -E >/dev/null 2>&1 || true; sleep 2; }
name_mode()  { field "$DOMAIN_CONF" names 2>/dev/null | grep -x short || echo full; }
# sss_override wants an unambiguous name; user@realm is accepted in either name mode.
ov_name()    { case "$1" in *@*) printf '%s' "$1" ;; *) printf '%s@%s' "$1" "$(joined_realm | tr '[:upper:]' '[:lower:]')" ;; esac; }

# The name the override was made under. Records from the first version of
# migrate (fff2822) have no ovname= line; derive it the same way migrate did.
rec_ov() { local o; o=$(field "$1" ovname); [ -n "$o" ] || o=$(ov_name "$(field "$1" domain)"); printf '%s' "$o"; }

# Per-user state that is keyed by NAME, moved from one name to the other.
move_named() {   # from to
  local d
  [ "$1" = "$2" ] && return 0
  for d in "$CRON_DIR" "$LINGER_DIR" "$AS_DIR"; do
    [ -e "$d/$1" ] && [ ! -e "$d/$2" ] && mv "$d/$1" "$d/$2"
  done
  return 0
}

confirm_or_yes() {   # yes-flag, prompt
  [ "$1" -eq 1 ] && return 0
  [ -t 0 ] || die "no terminal to confirm on -- add --yes"
  printf '  %s [y/N] ' "$2"; local a; read -r a
  case "$a" in [Yy]*) return 0 ;; *) die "aborted -- nothing changed" ;; esac
}

reapply_hook() {   # on | off
  if [ "$1" = on ]; then
    [ -e "$REAPPLY_UNIT" ] && [ -e "$REAPPLY_DROPIN" ] && return 0
    install -d -m 0755 "$(dirname "$REAPPLY_DROPIN")"
    printf '%s\n' '# Written by it-domain migrate -- do not edit by hand.' '[Unit]' \
      'Description=Re-add it-domain migration overrides SSSD has lost' 'After=sssd.service' '' \
      '[Service]' 'Type=oneshot' 'ExecStart=/usr/local/sbin/it-domain reapply --from-sssd' 'TimeoutStartSec=180' > "$REAPPLY_UNIT"
    printf '%s\n' '# Written by it-domain migrate -- do not edit by hand.' '[Unit]' 'Wants=it-domain-reapply.service' > "$REAPPLY_DROPIN"
  else
    [ -n "$(done_recs)" ] && return 0
    rm -f -- "${REAPPLY_UNIT:?}" "${REAPPLY_DROPIN:?}"
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
}

# Name format for domain users. Full (user@domain) is realmd's default; short
# (user) has to be set after every join, so it is remembered in $DOMAIN_CONF.
sssd_set() {   # key value -- in every [domain/...] section
  local tmp
  [ -r "$SSSD_CONF" ] || return 1
  tmp=$(mktemp) || return 1
  awk -v k="$1" -v v="$2" '
    function flush() { if (indom && !seen) print k " = " v }
    /^\[/ { flush(); indom = ($0 ~ /^\[domain\//); seen = 0; print; next }
    indom && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { print k " = " v; seen = 1; next }
    { print }
    END { flush() }' "$SSSD_CONF" > "$tmp" && cat "$tmp" > "$SSSD_CONF"
  rm -f -- "${tmp:?}"
}
apply_name_mode() {   # short | full -- plus the RDP logon-right mapping
  if [ "$1" = short ]; then
    sssd_set use_fully_qualified_names False && sssd_set fallback_homedir /home/%u || return 1
  else
    sssd_set use_fully_qualified_names True && sssd_set fallback_homedir /home/%u@%d || return 1
  fi
  # sssd's GPO access control knows sshd and cockpit as remote logons, not
  # xrdp; an unmapped service gets ad_gpo_default_right, so RDP can be refused
  # while the console works. Map it to "Allow log on through Remote Desktop
  # Services", which is what an RDP logon is.
  if [ -e /etc/pam.d/xrdp-sesman ]; then
    sssd_set ad_gpo_map_remote_interactive +xrdp-sesman || return 1
  fi
  return 0
}
cmd_names() {
  local want="${1:-}"
  case "$want" in
    "") say "Domain user names on this box: $(name_mode)"; return 0 ;;
    short|full) ;;
    *) die "usage: it-domain names [short|full]" ;;
  esac
  if [ -n "$(done_recs)" ] && [ "$want" != "$(name_mode)" ]; then
    die "$(done_recs | wc -l) migrated account(s) depend on the current name format -- unmigrate them first"
  fi
  install -d -m 0700 "$(dirname "$DOMAIN_CONF")"
  printf 'names=%s\n' "$want" > "$DOMAIN_CONF"
  if [ -n "$(joined_realm)" ]; then
    apply_name_mode "$want" || die "could not edit $SSSD_CONF"
    sssd_reload
    ok "domain users now use $want names"
  else
    ok "recorded: $want names -- applied at the next it-domain join"
  fi
  logline "names $want"
}

cmd_migrate() {
  local yes=0 dry=0 a pairs=()
  for a in "$@"; do
    case "$a" in
      --yes|-y) yes=1 ;; --dry-run|-n) dry=1 ;;
      *=*) pairs+=("$a") ;;
      *) die "not LOCAL=DOMAIN-USER: $a" ;;
    esac
  done
  [ "${#pairs[@]}" -gt 0 ] || die "usage: it-domain migrate [--yes] [--dry-run] LOCAL=DOMAIN-USER ..."
  [ -n "$(joined_realm)" ] || die "not joined to a domain -- run it-domain join first"
  grep -qE '^passwd:.*[[:space:]]sss([[:space:]]|$)' /etc/nsswitch.conf || die "/etc/nsswitch.conf has no 'sss' for passwd -- the join did not finish"
  command -v sss_override >/dev/null 2>&1 || die "sss_override is missing (package sssd-tools)"
  install -d -m 0700 "${MIG_DIR:?}"

  # 1. check everything before changing anything
  local p l d pw dpw dcanon uid gid home shell duid other rec seen=" "
  local L=() D=() U=() G=() H=() S=()
  for p in "${pairs[@]}"; do
    l="${p%%=*}"; d="${p#*=}"
    if ! [[ $l =~ $LOCAL_RE ]] || ! [[ $d =~ $DOM_RE ]]; then result migrate "$l" "$d" failed "not a valid user name"; continue; fi
    rec=$(rec_of "$l")
    if [ -e "$rec" ]; then result migrate "$l" "$d" already "migrated to $(field "$rec" domain) on $(field "$rec" date)"; continue; fi
    pw=$(local_pw "$l") || { result migrate "$l" "$d" absent "no local account named $l on this box"; continue; }
    IFS=: read -r _ _ uid gid _ home shell <<<"$pw"
    if [ "$uid" -lt 1000 ] || [ "$uid" -gt 65533 ]; then result migrate "$l" "$d" failed "UID $uid is not a person's account"; continue; fi
    case "$shell" in */nologin|*/false) result migrate "$l" "$d" failed "no login shell ($shell) -- a service account"; continue ;; esac
    # An all-digit short name cannot work: getent (and every getpwnam caller
    # that tries the UID first) reads it as a UID, and systemd rejects it as a
    # user name. Full names (680005236@domain) are fine.
    case "$d" in *@*) ;; *[!0-9]*) ;; *)
      result migrate "$l" "$d" failed "an all-digit short name breaks lookups and systemd logins -- use full names (it-domain names full)"; continue ;;
    esac
    dpw=$(dom_pw "$d") || { result migrate "$l" "$d" failed "domain user not found -- check the name: it-domain test $d"; continue; }
    dcanon=${dpw%%:*}; duid=$(cut -d: -f3 <<<"$dpw")
    case "$dcanon" in *@*) ;; *[!0-9]*) ;; *)
      result migrate "$l" "$dcanon" failed "an all-digit short name breaks lookups and systemd logins -- use full names (it-domain names full)"; continue ;;
    esac
    # Removing the local entry of someone the domain will not let in locks
    # them out of this box entirely. The console first, then RDP if it is here:
    # xrdp-sesman is not in sssd's default GPO service map, so it can be denied
    # while console logins work (fix: ad_gpo_map_remote_interactive = +xrdp-sesman).
    local why svc denied=""
    for svc in login $( [ -e /etc/pam.d/xrdp-sesman ] && echo xrdp-sesman ); do
      why=$(acct_allowed "$dcanon" "$svc"); [ $? -eq 1 ] && denied="$denied $svc ($why)"
    done
    if [ -n "$denied" ]; then
      result migrate "$l" "$dcanon" failed "the domain would refuse $dcanon at:$denied -- check realm permit / AD logon rights first; migrating now would lock them out"
      continue
    fi
    other=$(getent -s sss passwd "$uid" 2>/dev/null | cut -d: -f1)
    if [ -n "$other" ] && [ "$other" != "$dcanon" ]; then result migrate "$l" "$dcanon" failed "UID $uid already belongs to domain user $other"; continue; fi
    case "$seen" in *" $l "*|*" $dcanon "*) result migrate "$l" "$dcanon" failed "named twice in this batch"; continue ;; esac
    if running "$uid"; then result migrate "$l" "$dcanon" skipped "$l has running processes (logged in, or a lingering service) -- log them out first"; continue; fi
    if running "$duid"; then result migrate "$l" "$dcanon" skipped "$dcanon is logged in -- log them out first"; continue; fi
    seen="$seen$l $dcanon "
    L+=("$l"); D+=("$dcanon"); U+=("$uid"); G+=("$gid"); H+=("$home"); S+=("$shell")
  done
  local n=${#L[@]} i
  if [ "$n" -eq 0 ]; then mig_exit; return; fi
  if [ "$dry" -eq 1 ]; then
    for i in "${!L[@]}"; do
      result migrate "${L[$i]}" "${D[$i]}" would-migrate "keeps UID ${U[$i]}, GID ${G[$i]}, home ${H[$i]}; groups: $(groups_of "${L[$i]}")"
    done
    mig_exit; return
  fi
  confirm_or_yes "$yes" "Migrate $n account(s)? Their local entries are removed (homes and files stay)."

  # 2. record each account, then add its override
  local ok=() sh
  for i in "${!L[@]}"; do
    l=${L[$i]}; rec=$(rec_of "$l"); sh=$(getent -s files shadow "$l")
    ( umask 077
      printf 'local=%s\ndomain=%s\novname=%s\nuid=%s\ngid=%s\nhome=%s\nshell=%s\ngroups=%s\nstate=override\ndate=%s\nby=%s\npasswd=%s\nshadow=%s\n' \
        "$l" "${D[$i]}" "$(ov_name "${D[$i]}")" "${U[$i]}" "${G[$i]}" "${H[$i]}" "${S[$i]}" "$(groups_of "$l")" \
        "$(date -Is)" "${SUDO_USER:-root}" "$(local_pw "$l")" "$sh" > "$rec" )
    if command sss_override user-add "$(ov_name "${D[$i]}")" -u "${U[$i]}" -g "${G[$i]}" -h "${H[$i]}" -s "${S[$i]}" >/dev/null 2>&1; then
      ok+=("$i")
    else
      rm -f -- "${rec:?}"; result migrate "$l" "${D[$i]}" failed "sss_override refused the override"
    fi
  done
  [ "${#ok[@]}" -gt 0 ] || { mig_exit; return; }

  # 3. ONE sssd restart for the batch, then prove each override took
  sssd_reload
  local done_i=() again=0 got
  for i in "${ok[@]}"; do
    got=$(dom_pw "${D[$i]}" | cut -d: -f3)
    if [ "$got" = "${U[$i]}" ]; then done_i+=("$i"); else
      command sss_override user-del "$(ov_name "${D[$i]}")" >/dev/null 2>&1; rec=$(rec_of "${L[$i]}"); rm -f -- "${rec:?}"; again=1
      result migrate "${L[$i]}" "${D[$i]}" failed "after the override ${D[$i]} still resolves to UID ${got:-nothing} -- undone"
    fi
  done

  # 4. the local entry goes FIRST (userdel also strips its name from every
  # group, which would undo a same-named domain user's memberships), then the
  # private group comes back, then the domain user joins the same groups.
  local g gs bad_g pg
  for i in "${done_i[@]}"; do
    l=${L[$i]}; d=${D[$i]}; rec=$(rec_of "$l"); gs=$(field "$rec" groups); bad_g=""
    pg=$(getent -s files group "${G[$i]}" | cut -d: -f1)
    if ! userdel "$l" >/dev/null 2>&1; then
      command sss_override user-del "$(ov_name "$d")" >/dev/null 2>&1; rm -f -- "${rec:?}"; again=1
      result migrate "$l" "$d" failed "userdel refused (is $l logged in now?) -- undone"
      continue
    fi
    # noble's userdel has no -K and drops the private group with the user;
    # put it back at the same GID, which the override and every file use.
    if [ -n "$pg" ] && ! getent -s files group "${G[$i]}" >/dev/null; then
      groupadd -g "${G[$i]}" "$pg" >/dev/null 2>&1 || bad_g="$bad_g (private group $pg)"
    fi
    command sss_cache -E >/dev/null 2>&1 || true
    for g in ${gs//,/ }; do gpasswd -a "$d" "$g" >/dev/null 2>&1 || bad_g="$bad_g $g"; done
    move_named "$l" "$d"
    sed -i 's/^state=.*/state=done/' "$rec"
    result migrate "$l" "$d" migrated "UID ${U[$i]} and home ${H[$i]} kept; groups: ${gs:-none}${bad_g:+; NOT added to:$bad_g}"
  done
  if [ "$again" -eq 1 ]; then sssd_reload; else sss_cache -E >/dev/null 2>&1; fi
  [ "${#done_i[@]}" -gt 0 ] && reapply_hook on
  command sss_override user-export "${MIG_DIR:?}/sss-overrides.export" >/dev/null 2>&1 || warn "could not export the overrides to $MIG_DIR"
  mig_exit
}

# Re-add every recorded override SSSD no longer has. Run by hand, and by
# it-domain-reapply.service whenever sssd starts (--from-sssd: restart sssd
# without waiting, and never twice inside 10 minutes -- no restart loop).
cmd_reapply() {
  local from_sssd=0 a r l d uid cur todo=()
  for a in "$@"; do case "$a" in --from-sssd) from_sssd=1 ;; esac; done
  [ -n "$(done_recs)" ] || return 0
  [ -n "$(joined_realm)" ] || { [ "$from_sssd" -eq 1 ] || warn "not joined -- nothing to re-apply to"; return 0; }
  while IFS= read -r r; do
    l=$(field "$r" local); d=$(field "$r" domain); uid=$(field "$r" uid)
    cur=$(dom_pw "$d" | cut -d: -f3)
    if [ "$cur" = "$uid" ]; then [ "$from_sssd" -eq 1 ] || result reapply "$l" "$d" ok "UID $uid in place"; continue; fi
    if [ -z "$cur" ]; then result reapply "$l" "$d" failed "domain user does not resolve -- is the domain reachable?"; continue; fi
    command sss_override user-del "$(rec_ov "$r")" >/dev/null 2>&1
    if command sss_override user-add "$(rec_ov "$r")" -u "$uid" -g "$(field "$r" gid)" -h "$(field "$r" home)" -s "$(field "$r" shell)" >/dev/null 2>&1; then
      todo+=("$r")
    else
      result reapply "$l" "$d" failed "sss_override refused (resolves to UID $cur, should be $uid)"
    fi
  done < <(done_recs)
  [ "${#todo[@]}" -gt 0 ] || { mig_exit; return; }
  if [ "$from_sssd" -eq 1 ]; then
    if [ -n "$(find "$REAPPLY_STAMP" -mmin -10 2>/dev/null)" ]; then
      for r in "${todo[@]}"; do result reapply "$(field "$r" local)" "$(field "$r" domain)" failed "override re-added, but sssd was already restarted for this less than 10 minutes ago -- run: it-domain reapply"; done
      mig_exit; return
    fi
    touch "$REAPPLY_STAMP"
    systemctl --no-block restart sssd >/dev/null 2>&1
    for r in "${todo[@]}"; do result reapply "$(field "$r" local)" "$(field "$r" domain)" reapplied "UID $(field "$r" uid) restored; sssd restarting"; done
    mig_exit; return
  fi
  sssd_reload
  for r in "${todo[@]}"; do
    l=$(field "$r" local); d=$(field "$r" domain); uid=$(field "$r" uid)
    if [ "$(dom_pw "$d" | cut -d: -f3)" = "$uid" ]; then result reapply "$l" "$d" reapplied "UID $uid restored"
    else result reapply "$l" "$d" failed "still not UID $uid after the restart"; fi
  done
  mig_exit
}

cmd_unmigrate() {
  local yes=0 a names=() l rec
  for a in "$@"; do case "$a" in --yes|-y) yes=1 ;; -*) die "unknown option $a" ;; *) names+=("$a") ;; esac; done
  [ "${#names[@]}" -gt 0 ] || die "usage: it-domain unmigrate [--yes] LOCAL ..."
  local todo=()
  for l in "${names[@]}"; do
    [[ $l =~ $LOCAL_RE ]] || { result unmigrate "$l" "" failed "not a valid user name"; continue; }
    rec=$(rec_of "$l")
    [ -r "$rec" ] || { result unmigrate "$l" "" absent "no migration record for $l on this box"; continue; }
    if running "$(field "$rec" uid)"; then result unmigrate "$l" "$(field "$rec" domain)" skipped "UID $(field "$rec" uid) has running processes -- log them out first"; continue; fi
    todo+=("$l")
  done
  [ "${#todo[@]}" -gt 0 ] || { mig_exit; return; }
  confirm_or_yes "$yes" "Put ${#todo[@]} local account(s) back?"

  local d g
  for l in "${todo[@]}"; do
    rec=$(rec_of "$l"); d=$(field "$rec" domain)
    for g in $(field "$rec" groups | tr ',' ' '); do gpasswd -d "$d" "$g" >/dev/null 2>&1; done
    command sss_override user-del "$(rec_ov "$rec")" >/dev/null 2>&1
  done
  sssd_reload     # the UID must be free before useradd will take it

  local pwl shl gecos hash lastchg min max warnd inact exp uid holder err
  for l in "${todo[@]}"; do
    rec=$(rec_of "$l"); d=$(field "$rec" domain); uid=$(field "$rec" uid)
    if [ "$(field "$rec" state)" = "done" ] && ! local_pw "$l" >/dev/null; then
      pwl=$(field "$rec" passwd); shl=$(field "$rec" shadow)
      gecos=$(cut -d: -f5 <<<"$pwl")
      IFS=: read -r _ hash lastchg min max warnd inact exp _ <<<"$shl"
      holder=$(getent passwd "$uid" | cut -d: -f1)
      if [ -n "$holder" ]; then
        result unmigrate "$l" "$d" failed "UID $uid is still held by $holder -- the override was not removed. Run: sss_override user-del $(rec_ov "$rec"); systemctl restart sssd; then unmigrate again. Nothing else was changed"
        continue
      fi
      if ! err=$(useradd -u "$uid" -g "$(field "$rec" gid)" -d "$(field "$rec" home)" -M -N \
             -s "$(field "$rec" shell)" -c "$gecos" "$l" 2>&1); then
        result unmigrate "$l" "$d" failed "useradd refused: ${err:-no reason given}. The override is removed; the record is kept in $rec"
        continue
      fi
      [ -n "$hash" ] && usermod -p "$hash" "$l" >/dev/null 2>&1
      chage -d "${lastchg:--1}" -m "${min:--1}" -M "${max:--1}" -W "${warnd:--1}" -I "${inact:--1}" -E "${exp:--1}" "$l" >/dev/null 2>&1
      [ -n "$(field "$rec" groups)" ] && usermod -a -G "$(field "$rec" groups)" "$l" >/dev/null 2>&1
      move_named "$d" "$l"
    fi
    mv "$rec" "$rec.undone-$(date +%Y%m%d-%H%M%S)"
    result unmigrate "$l" "$d" unmigrated "local account back with UID $uid"
  done
  reapply_hook off
  command sss_override user-export "${MIG_DIR:?}/sss-overrides.export" >/dev/null 2>&1 || true
  mig_exit
}

# --tsv: one line per record, for the ADM-Toolkit, so nothing reads a .rec file
# (they hold password hashes). Read-only: nothing is logged or changed.
#   RESULT <TAB> migrations <TAB> local <TAB> domain <TAB> state <TAB> detail
# state: done | incomplete | override-missing. No records -> no lines, exit 0.
migrations_tsv() {
  local r uid cur st det
  for r in "${MIG_DIR:?}"/*.rec; do
    [ -e "$r" ] || continue
    uid=$(field "$r" uid); cur=$(dom_pw "$(field "$r" domain)" | cut -d: -f3)
    if [ "$(field "$r" state)" != "done" ]; then st=incomplete; det="interrupted before the local entry was removed; UID $uid"
    elif [ "$cur" != "$uid" ]; then st=override-missing; det="should be UID $uid, resolves to ${cur:-nothing} -- run: it-domain reapply"
    else st="done"; det="UID $uid"; fi
    det="$det; home $(field "$r" home); migrated $(field "$r" date) by $(field "$r" by)"
    printf 'RESULT\tmigrations\t%s\t%s\t%s\t%s\n' "$(clean "$(field "$r" local)")" "$(clean "$(field "$r" domain)")" "$st" "$(clean "$det")"
  done
  return 0
}

cmd_migrations() {
  [ "${1:-}" = --tsv ] && { migrations_tsv; return; }
  local r n=0 bad=0 cur
  head2 "Accounts migrated to the domain on $(hostname)  (names: $(name_mode))"
  for r in "${MIG_DIR:?}"/*.rec; do
    [ -e "$r" ] || continue
    cur=$(dom_pw "$(field "$r" domain)" | cut -d: -f3)
    printf '  %-22s -> %-34s UID %-6s %s  %s\n' "$(field "$r" local)" "$(field "$r" domain)" \
      "$(field "$r" uid)" "$(field "$r" date | cut -c1-10)" \
      "$( if [ "$(field "$r" state)" != "done" ]; then echo '(INCOMPLETE)'; elif [ "$cur" != "$(field "$r" uid)" ]; then echo "(OVERRIDE MISSING: resolves to ${cur:-nothing})"; fi )"
    [ "$(field "$r" state)" = "done" ] && [ "$cur" != "$(field "$r" uid)" ] && bad=$((bad+1))
    n=$((n+1))
  done
  [ "$n" -eq 0 ] && say "  ${DIM}none${R}"
  [ "$bad" -gt 0 ] && { say ""; warn "$bad override(s) missing from SSSD -- run: sudo it-domain reapply"; }
  say ""
}

case "${1:-status}" in
  ""|status)   cmd_status ;;
  preflight)   shift; cmd_preflight "${1:-}" ;;
  stage)       cmd_stage ;;
  join)        shift; cmd_join "$@" ;;
  test)        shift; cmd_test "${1:-}" ;;
  leave)       cmd_leave ;;
  pam-restore) cmd_pam_restore ;;
  migrate)     shift; cmd_migrate "$@"; exit $? ;;
  unmigrate)   shift; cmd_unmigrate "$@"; exit $? ;;
  migrations)  shift; cmd_migrations "${1:-}" ;;
  reapply)     shift; cmd_reapply "$@"; exit $? ;;
  names)       shift; cmd_names "${1:-}" ;;
  log)         shift; [ -r "$LOG" ] || die "no log at $LOG"; tail -n "${1:-40}" "$LOG" ;;
  -h|--help)   awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0" ;;
  *) die "unknown command: $1  (try --help)" ;;
esac
