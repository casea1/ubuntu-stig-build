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
#   it-domain join DOMAIN        preflight, back up PAM, join, verify
#   it-domain test USER          look a domain user up and show what PAM would do
#   it-domain leave              unjoin, and restore the PAM backup
#   it-domain pam-restore        put the pre-join PAM stack back (recovery)
#   it-domain migrate [--yes] [--dry-run] LOCAL=user@domain ...
#                                each person keeps their UID, home and files and
#                                signs in with the domain account (sss_override)
#   it-domain unmigrate [--yes] LOCAL ...   put the local account(s) back
#   it-domain migrations         who has been migrated on this box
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
  local dom="${1:-}" admin="${2:-}"
  [ -n "$dom" ] || die "usage: it-domain join <domain.example.mil> [admin-user]"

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
  printf '  Leave %s? Local accounts are unaffected. [y/N] ' "$r"; read -r a
  case "$a" in [Yy]*) ;; *) die "aborted" ;; esac
  realm leave "$r" && ok "left $r" || bad "realm leave failed"
  printf '  Restore the pre-join PAM stack from backup? [Y/n] '; read -r a
  case "$a" in [Nn]*) warn "PAM left as-is" ;; *) cmd_pam_restore ;; esac
  logline "left $r"
}

# ---------------------------------------------------------------------------
# migrate / unmigrate -- a local account's person becomes their domain account,
# keeping the local UID, GID and home through an sss_override. Nothing is
# chown'd or copied: every file the person owns is already owned by that UID.
#
# The local passwd ENTRY is removed (userdel without -r; the private group is
# recreated at the same GID), not merely locked. With both present, `files` answers getpwuid()
# first, so sudo, id and logind would see the locked local name and sudo would
# refuse the person. Everything needed to recreate it exactly -- the passwd and
# shadow lines and the local groups -- is kept in $MIG_DIR/<local>.rec, and
# `unmigrate` puts it back. local_users_migrated in site.yml stops the pull
# recreating an account local_accounts manages.
#
# Built for the ADM-Toolkit: no terminal needed with --yes, a whole batch in one
# session (one SSH connection per box), sssd restarted ONCE per batch (never per
# account), and one tab-separated line per account:
#   RESULT <op> <local> <domain> <outcome> <detail>
# outcome: migrated | would-migrate | already | skipped | failed | unmigrated
# Exit: 0 nothing failed or skipped, 1 something failed, 3 only skips.
# ---------------------------------------------------------------------------
MIG_DIR="${IT_DOMAIN_MIG_DIR:-/etc/stig-build/domain-migrations}"
SITE_YML="${IT_DOMAIN_SITE_YML:-/opt/it/site.yml}"
CRON_DIR="${IT_DOMAIN_CRON_DIR:-/var/spool/cron/crontabs}"
LINGER_DIR="${IT_DOMAIN_LINGER_DIR:-/var/lib/systemd/linger}"
AS_DIR="${IT_DOMAIN_AS_DIR:-/var/lib/AccountsService/users}"
LOCAL_RE='^[a-z_][a-z0-9_.-]*$'
DOM_RE='^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+$'
N_FAIL=0; N_SKIP=0

result() {   # op local domain outcome detail
  printf 'RESULT\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5"
  logline "$1 $2 -> $3: $4${5:+ ($5)}"
  logger -p auth.notice -t it-domain -- "op=$1 local=$2 domain=$3 outcome=$4 by=${SUDO_USER:-root}${5:+ detail=\"$5\"}" 2>/dev/null || true
  case "$4" in failed) N_FAIL=$((N_FAIL+1)) ;; skipped) N_SKIP=$((N_SKIP+1)) ;; esac
}
mig_exit() { [ "$N_FAIL" -gt 0 ] && return 1; [ "$N_SKIP" -gt 0 ] && return 3; return 0; }

local_pw()   { getent -s files passwd "$1"; }
running()    { pgrep -u "$1" >/dev/null 2>&1; }       # by UID
groups_of()  { getent -s files group | awk -F: -v u="$1" '{n=split($4,m,","); for(i=1;i<=n;i++) if (m[i]==u) {print $1; break}}' | paste -sd, -; }
field()      { sed -n "s/^$2=//p" "$1" | head -1; }
rec_of()     { printf '%s/%s.rec' "${MIG_DIR:?}" "$1"; }
sssd_reload(){ systemctl restart sssd >/dev/null 2>&1; sss_cache -E >/dev/null 2>&1 || true; sleep 2; }

# The names the pull must not recreate: local_users_migrated: ["a", "b"]
site_migrated() {
  sed -n 's/^local_users_migrated:[[:space:]]*\[\(.*\)\][[:space:]]*$/\1/p' "$SITE_YML" 2>/dev/null \
    | tr ',' '\n' | tr -d ' "'"'" | grep -v '^$'
}
site_migrated_set() {   # the full list, one name per line, on stdin
  local list tmp
  list=$(grep -v '^$' | sort -u | sed 's/.*/"&"/' | paste -sd, - | sed 's/,/, /g')
  [ -e "$SITE_YML" ] || { install -d -m 2770 "$(dirname "$SITE_YML")"; : > "$SITE_YML"; }
  tmp=$(mktemp) || return 1
  grep -v -e '^local_users_migrated:' -e '^# it-domain migrate:' "$SITE_YML" > "$tmp"
  [ -n "$list" ] && printf '# it-domain migrate: these people sign in with their domain account now; local_accounts must not recreate them.\nlocal_users_migrated: [%s]\n' "$list" >> "$tmp"
  cat "$tmp" > "$SITE_YML"      # cat keeps the file's owner and mode
  rm -f -- "${tmp:?}"
}

# Per-user state that is keyed by NAME, moved from one name to the other.
move_named() {   # from to
  local d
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

cmd_migrate() {
  local yes=0 dry=0 a pairs=()
  for a in "$@"; do
    case "$a" in
      --yes|-y) yes=1 ;; --dry-run|-n) dry=1 ;;
      *=*) pairs+=("$a") ;;
      *) die "not LOCAL=user@domain: $a" ;;
    esac
  done
  [ "${#pairs[@]}" -gt 0 ] || die "usage: it-domain migrate [--yes] [--dry-run] LOCAL=user@domain ..."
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
    pw=$(local_pw "$l") || { result migrate "$l" "$d" skipped "no local account named $l"; continue; }
    IFS=: read -r _ _ uid gid _ home shell <<<"$pw"
    if [ "$uid" -lt 1000 ] || [ "$uid" -gt 65533 ]; then result migrate "$l" "$d" skipped "UID $uid is not a person's account"; continue; fi
    case "$shell" in */nologin|*/false) result migrate "$l" "$d" skipped "no login shell ($shell)"; continue ;; esac
    dpw=$(getent passwd "$d") || { result migrate "$l" "$d" skipped "domain user not found -- check the name: it-domain test $d"; continue; }
    dcanon=${dpw%%:*}; duid=$(cut -d: -f3 <<<"$dpw")
    case "$dcanon" in *@*) ;; *) result migrate "$l" "$d" skipped "$d resolves to '$dcanon' -- keep use_fully_qualified_names on"; continue ;; esac
    other=$(getent -s sss passwd "$uid" 2>/dev/null | cut -d: -f1)
    if [ -n "$other" ] && [ "$other" != "$dcanon" ]; then result migrate "$l" "$dcanon" skipped "UID $uid already belongs to domain user $other"; continue; fi
    case "$seen" in *" $l "*|*" $dcanon "*) result migrate "$l" "$dcanon" skipped "named twice in this batch"; continue ;; esac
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
      printf 'local=%s\ndomain=%s\nuid=%s\ngid=%s\nhome=%s\nshell=%s\ngroups=%s\nstate=override\ndate=%s\nby=%s\npasswd=%s\nshadow=%s\n' \
        "$l" "${D[$i]}" "${U[$i]}" "${G[$i]}" "${H[$i]}" "${S[$i]}" "$(groups_of "$l")" "$(date -Is)" "${SUDO_USER:-root}" \
        "$(local_pw "$l")" "$sh" > "$rec" )
    if sss_override user-add "${D[$i]}" -u "${U[$i]}" -g "${G[$i]}" -h "${H[$i]}" -s "${S[$i]}" >/dev/null 2>&1; then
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
    got=$(getent passwd "${D[$i]}" | cut -d: -f3)
    if [ "$got" = "${U[$i]}" ]; then done_i+=("$i"); else
      command sss_override user-del "${D[$i]}" >/dev/null 2>&1; rec=$(rec_of "${L[$i]}"); rm -f -- "${rec:?}"; again=1
      result migrate "${L[$i]}" "${D[$i]}" failed "after the override ${D[$i]} still resolves to UID ${got:-nothing} -- undone"
    fi
  done

  # 4. groups, then the local entry goes; name-keyed state follows the person
  local g gs bad_g pg
  for i in "${done_i[@]}"; do
    l=${L[$i]}; d=${D[$i]}; rec=$(rec_of "$l"); gs=$(field "$rec" groups); bad_g=""
    for g in ${gs//,/ }; do gpasswd -a "$d" "$g" >/dev/null 2>&1 || bad_g="$bad_g $g"; done
    pg=$(getent -s files group "${G[$i]}" | cut -d: -f1)
    if ! userdel "$l" >/dev/null 2>&1; then
      for g in ${gs//,/ }; do gpasswd -d "$d" "$g" >/dev/null 2>&1; done
      command sss_override user-del "$d" >/dev/null 2>&1; rm -f -- "${rec:?}"; again=1
      result migrate "$l" "$d" failed "userdel refused (is $l logged in now?) -- undone"
      continue
    fi
    # noble's userdel has no -K and drops the private group with the user;
    # put it back at the same GID, which the override and every file use.
    if [ -n "$pg" ] && ! getent -s files group "${G[$i]}" >/dev/null; then
      groupadd -g "${G[$i]}" "$pg" >/dev/null 2>&1 || bad_g="$bad_g (private group $pg not recreated)"
    fi
    move_named "$l" "$d"
    sed -i 's/^state=.*/state=done/' "$rec"
    { site_migrated; echo "$l"; } | site_migrated_set
    result migrate "$l" "$d" migrated "UID ${U[$i]} and home ${H[$i]} kept; groups: ${gs:-none}${bad_g:+; NOT added to:$bad_g}"
  done
  if [ "$again" -eq 1 ]; then sssd_reload; else sss_cache -E >/dev/null 2>&1; fi
  command sss_override user-export "${MIG_DIR:?}/sss-overrides.export" >/dev/null 2>&1 || warn "could not export the overrides to $MIG_DIR"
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
    [ -r "$rec" ] || { result unmigrate "$l" "" skipped "no migration record for $l"; continue; }
    if running "$(field "$rec" uid)"; then result unmigrate "$l" "$(field "$rec" domain)" skipped "UID $(field "$rec" uid) has running processes -- log them out first"; continue; fi
    todo+=("$l")
  done
  [ "${#todo[@]}" -gt 0 ] || { mig_exit; return; }
  confirm_or_yes "$yes" "Put ${#todo[@]} local account(s) back?"

  local d g
  for l in "${todo[@]}"; do
    rec=$(rec_of "$l"); d=$(field "$rec" domain)
    for g in $(field "$rec" groups | tr ',' ' '); do gpasswd -d "$d" "$g" >/dev/null 2>&1; done
    command sss_override user-del "$d" >/dev/null 2>&1
  done
  sssd_reload     # the UID must be free before useradd will take it

  local pwl shl gecos hash lastchg min max warnd inact exp uid
  for l in "${todo[@]}"; do
    rec=$(rec_of "$l"); d=$(field "$rec" domain); uid=$(field "$rec" uid)
    if [ "$(field "$rec" state)" = "done" ] && ! local_pw "$l" >/dev/null; then
      pwl=$(field "$rec" passwd); shl=$(field "$rec" shadow)
      gecos=$(cut -d: -f5 <<<"$pwl")
      IFS=: read -r _ hash lastchg min max warnd inact exp _ <<<"$shl"
      if ! useradd -u "$uid" -g "$(field "$rec" gid)" -d "$(field "$rec" home)" -M -N \
             -s "$(field "$rec" shell)" -c "$gecos" "$l" >/dev/null 2>&1; then
        result unmigrate "$l" "$d" failed "useradd refused UID $uid -- the override is gone; recreate $l by hand from $rec"
        continue
      fi
      [ -n "$hash" ] && usermod -p "$hash" "$l" >/dev/null 2>&1
      chage -d "${lastchg:--1}" -m "${min:--1}" -M "${max:--1}" -W "${warnd:--1}" -I "${inact:--1}" -E "${exp:--1}" "$l" >/dev/null 2>&1
      [ -n "$(field "$rec" groups)" ] && usermod -a -G "$(field "$rec" groups)" "$l" >/dev/null 2>&1
      move_named "$d" "$l"
    fi
    site_migrated | grep -vx "$l" | site_migrated_set
    mv "$rec" "$rec.undone-$(date +%Y%m%d-%H%M%S)"
    result unmigrate "$l" "$d" unmigrated "local account back with UID $uid"
  done
  command sss_override user-export "${MIG_DIR:?}/sss-overrides.export" >/dev/null 2>&1 || true
  mig_exit
}

cmd_migrations() {
  local r n=0
  head2 "Accounts migrated to the domain on $(hostname)"
  for r in "${MIG_DIR:?}"/*.rec; do
    [ -e "$r" ] || continue
    printf '  %-22s -> %-34s UID %-6s %s  %s\n' "$(field "$r" local)" "$(field "$r" domain)" \
      "$(field "$r" uid)" "$(field "$r" date | cut -c1-10)" "$( [ "$(field "$r" state)" = "done" ] || echo '(INCOMPLETE)')"
    n=$((n+1))
  done
  [ "$n" -eq 0 ] && say "  ${DIM}none${R}"
  say ""
}

case "${1:-status}" in
  ""|status)   cmd_status ;;
  preflight)   shift; cmd_preflight "${1:-}" ;;
  stage)       cmd_stage ;;
  join)        shift; cmd_join "${1:-}" "${2:-}" ;;
  test)        shift; cmd_test "${1:-}" ;;
  leave)       cmd_leave ;;
  pam-restore) cmd_pam_restore ;;
  migrate)     shift; cmd_migrate "$@"; exit $? ;;
  unmigrate)   shift; cmd_unmigrate "$@"; exit $? ;;
  migrations)  cmd_migrations ;;
  log)         shift; [ -r "$LOG" ] || die "no log at $LOG"; tail -n "${1:-40}" "$LOG" ;;
  -h|--help)   awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0" ;;
  *) die "unknown command: $1  (try --help)" ;;
esac
