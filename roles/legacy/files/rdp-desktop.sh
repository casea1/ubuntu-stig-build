#!/usr/bin/env bash
# it-xrdp -- RDP (xrdp) and the XFCE desktop on a legacy 22.04 VM. Opt-in per VM.
#
# Usage:
#   it-xrdp                       status: packages, services, port, desktop
#   it-xrdp check [xfce|gnome]    what this VM needs and whether its apt sources
#                                 can supply it. Changes nothing.
#       --update                  apt-get update first (otherwise apt's last view)
#   it-xrdp enable [xfce|gnome]   check, then turn it on (site.yml) and pull
#   it-xrdp default xfce|gnome    the desktop users get unless they pick their own
#                                 (it-desktop); takes effect at the next RDP login
#   it-xrdp disable               turn it off: the pull stops xrdp, which ENDS
#                                 every RDP session on the VM. Packages stay.
#
# The package lists live here and nowhere else: the pull asks this script what
# to install (check --machine), so the check and the install cannot disagree.
#
# GNOME is offered only where it is already installed. A full Ubuntu desktop is
# a gigabyte of packages to put on a VM that is being retired; XFCE is the
# small one, and the reason this exists.
set -uo pipefail

SITE_YML=/opt/it/site.yml
DEFAULT_FILE=/etc/default/it-rdp-desktop
MARKER=/etc/stig-build/legacy-rdp

CORE=(xrdp xorgxrdp ssl-cert)
XFCE=(xfce4-session xfwm4 xfce4-panel xfdesktop4 xfce4-settings xfce4-terminal
      thunar xfce4-screensaver xfce4-notifyd)

if [ -t 1 ]; then
  B=$'\e[1m'; DIM=$'\e[2m'; R=$'\e[0m'; RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'
else
  B=""; DIM=""; R=""; RED=""; GRN=""; YEL=""
fi
say()  { printf '%s\n' "$*"; }
head2(){ printf '\n%s%s%s\n' "$B" "$*" "$R"; }
ok()   { printf '  %s%s%s\n' "$GRN" "$*" "$R"; }
warn() { printf '  %s%s%s\n' "$YEL" "$*" "$R"; }
bad()  { printf '  %s%s%s\n' "$RED" "$*" "$R"; }
die()  { printf '%s%s%s\n' "$RED" "$*" "$R" >&2; exit 1; }
usage(){ awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }

site_value() {  # key -> its value in site.yml, or empty
  sed -nE "s/^$1[[:space:]]*:[[:space:]]*\"?([^\"#]*)\"?.*/\1/p" "$SITE_YML" 2>/dev/null \
    | tail -1 | tr -d '[:space:]'
}
site_set() {  # key value
  install -d -o root -g "$(stat -c %G /opt/it 2>/dev/null || echo sudo)" -m 2770 /opt/it 2>/dev/null || true
  touch "$SITE_YML"
  if grep -qE "^$1[[:space:]]*:" "$SITE_YML"; then
    sed -i -E "s|^$1[[:space:]]*:.*|$1: $2|" "$SITE_YML"
  else
    printf '\n# Set by it-xrdp.\n%s: %s\n' "$1" "$2" >> "$SITE_YML"
  fi
}

want_desktop() {  # [arg] -> xfce|gnome
  local d="${1:-}"
  [ -n "$d" ] || d=$(site_value legacy_rdp_desktop)
  case "${d:-xfce}" in
    xfce|gnome) printf '%s' "${d:-xfce}" ;;
    *) die "desktop must be xfce or gnome, not '$d'" ;;
  esac
}

installed_ver() { dpkg-query -W -f='${Status} ${Version}' "$1" 2>/dev/null \
                    | sed -n 's/^install ok installed //p'; }
candidate()     { apt-cache policy "$1" 2>/dev/null | sed -n 's/^ *Candidate: //p'; }
have_gnome()    { [ -x /usr/bin/gnome-session ]; }
sessions()      { local n; n=$(pgrep -c -x xrdp-chansrv 2>/dev/null); echo "${n:-0}"; }

# One line per package: PKG <name> INSTALLED|AVAILABLE|MISSING <detail>.
# `apt-get -s install`, never `apt-cache policy` alone: a candidate is not the
# same as installable -- a dependency the mirror lacks fails the transaction.
classify() {
  local p="$1" v out
  v=$(installed_ver "$p")
  if [ -n "$v" ]; then printf 'PKG %s INSTALLED %s\n' "$p" "$v"; return; fi
  if out=$(apt-get -s -qq --no-install-recommends install "$p" 2>&1); then
    printf 'PKG %s AVAILABLE %s (+%s with dependencies)\n' "$p" "$(candidate "$p")" \
      "$(printf '%s\n' "$out" | grep -c '^Inst ')"
  else
    printf 'PKG %s MISSING %s\n' "$p" \
      "$(printf '%s\n' "$out" | grep -m1 -E '^E:|but it is not|has no installation candidate|Unable to locate' \
         | sed 's/^E: //' | cut -c1-160)"
  fi
}

cmd_check() {
  local desktop="" machine=0 update=0 a
  for a in "$@"; do
    case "$a" in
      --machine) machine=1 ;;
      --update)  update=1 ;;
      xfce|gnome) desktop=$a ;;
      *) die "check: unknown argument '$a'" ;;
    esac
  done
  desktop=$(want_desktop "$desktop")
  [ "$update" = 1 ] && { [ "$machine" = 1 ] || say "apt-get update ..."; apt-get update -qq >/dev/null 2>&1 \
    || warn "apt-get update failed -- the result is apt's last view of the sources"; }

  local pkgs=("${CORE[@]}") lines missing=0 gnome_missing=0
  [ "$desktop" = xfce ] && pkgs+=("${XFCE[@]}")
  [ "$desktop" = gnome ] && ! have_gnome && gnome_missing=1
  lines=$(for p in "${pkgs[@]}"; do classify "$p"; done)
  grep -q ' MISSING ' <<<"$lines" && missing=1

  # The whole set together: what apt would actually add, dependencies included.
  local todo all=""
  todo=$(awk '$3=="AVAILABLE"{print $2}' <<<"$lines")
  [ -n "$todo" ] && [ "$missing" = 0 ] \
    && all=$(apt-get -s -qq --no-install-recommends install $todo 2>/dev/null | awk '/^Inst /{print $2}')

  if [ "$machine" = 1 ]; then
    printf '%s\n' "$lines"
    [ "$gnome_missing" = 1 ] && echo "GNOME MISSING gnome-session is not installed"
    if [ "$missing" = 1 ] || [ "$gnome_missing" = 1 ]; then echo "RESULT MISSING"; else echo "RESULT OK"; fi
    return 0
  fi

  head2 "RDP with $desktop on $(hostname) -- what it needs"
  while read -r _ p state detail; do
    case "$state" in
      INSTALLED) ok   "$(printf '%-20s installed   %s' "$p" "$detail")" ;;
      AVAILABLE) say  "  $(printf '%-20s to install  %s' "$p" "$detail")" ;;
      MISSING)   bad  "$(printf '%-20s NOT AVAILABLE -- %s' "$p" "$detail")" ;;
    esac
  done <<<"$lines"
  if [ "$gnome_missing" = 1 ]; then
    bad "GNOME is not installed on this VM, so it cannot be the RDP desktop."
    say "  Use XFCE (it-xrdp check xfce). A GNOME desktop is ~1 GB of packages"
    say "  (ubuntu-desktop-minimal) and is deliberately not installed by this."
  fi
  if [ -n "$all" ]; then
    head2 "Packages apt would install ($(wc -l <<<"$all"), dependencies included)"
    printf '%s\n' "$all" | paste -sd' ' | fold -s -w 76 | sed 's/^/  /'
  fi
  head2 "Verdict"
  if [ "$missing" = 1 ]; then
    bad "The VM's apt sources cannot supply everything. Add these to the JAMMY"
    bad "tree of the mirror (the ADM media mirrors 22.04 and 24.04 separately):"
    awk '$3=="MISSING"{print "    " $2}' <<<"$lines"
    say "  A package listed above as available can still fail on a dependency the"
    say "  mirror lacks -- its line names it. Nothing was changed."
    return 1
  elif [ "$gnome_missing" = 1 ]; then
    return 1
  elif [ -z "$todo" ]; then
    ok "Everything is installed."
  else
    ok "Everything can be installed from this VM's apt sources."
  fi
  say "  Turn it on: sudo it-xrdp enable $desktop"
}

pull() {
  local p; p=$(command -v it-pull || echo /usr/local/sbin/it-pull)
  [ -x "$p" ] || die "it-pull is not installed -- is this VM bootstrapped?"
  "$p"
}

cmd_enable() {
  local desktop; desktop=$(want_desktop "${1:-}")
  cmd_check "$desktop" --update || die "Not enabled -- fix what is listed above first."
  site_set legacy_rdp_enabled true
  site_set legacy_rdp_desktop "$desktop"
  ok "legacy_rdp_enabled: true, legacy_rdp_desktop: $desktop in $SITE_YML"
  say "  Running the pull, which installs and starts it ..."
  pull
}

cmd_disable() {
  local n; n=$(sessions)
  [ "$n" -gt 0 ] && warn "$n RDP session(s) are open. The pull stops xrdp, and they END."
  site_set legacy_rdp_enabled false
  ok "legacy_rdp_enabled: false in $SITE_YML"
  pull
}

cmd_default() {
  local d="${1:-}"
  case "$d" in xfce|gnome) : ;; *) die "usage: it-xrdp default xfce|gnome" ;; esac
  [ "$d" = gnome ] && ! have_gnome && die "GNOME is not installed on this VM."
  [ "$d" = xfce ] && [ ! -x /usr/bin/startxfce4 ] && die "XFCE is not installed yet: sudo it-xrdp enable xfce"
  site_set legacy_rdp_desktop "$d"
  # Now AND for good: the session reads this file; the pull would rewrite it.
  if [ -f "$DEFAULT_FILE" ]; then
    sed -i -E "s/^desktop=.*/desktop=$d/" "$DEFAULT_FILE"
  fi
  ok "Default RDP desktop: $d (users who chose their own with it-desktop keep theirs)."
  say "  It takes effect at each user's next RDP login -- sign out, do not just"
  say "  close the window: reconnecting resumes the old session unchanged."
}

cmd_status() {
  local desktop; desktop=$(want_desktop "")
  head2 "RDP on $(hostname)"
  printf '  %-22s %s\n' "enabled (site.yml)" "$(site_value legacy_rdp_enabled || true)"
  [ -n "$(site_value legacy_rdp_enabled)" ] || printf '  %s\n' "${DIM}(not set -- off)${R}"
  [ -f "$MARKER" ] && say "  set up by this baseline: yes" || say "  set up by this baseline: no"
  local u
  for u in xrdp xrdp-sesman; do
    if systemctl cat "$u" >/dev/null 2>&1; then
      printf '  %-22s %s / %s\n' "$u" "$(systemctl is-active "$u" 2>/dev/null)" \
        "$(systemctl is-enabled "$u" 2>/dev/null)"
    else
      printf '  %-22s %s\n' "$u" "not installed"
    fi
  done
  if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE ':3389$'; then ok "listening on 3389"
  else
    warn "nothing listening on 3389"
    # The reason, so nobody has to go and find it.
    if [ -x /usr/sbin/xrdp ]; then
      [ -e /var/log/xrdp.log ] || warn "/var/log/xrdp.log is missing -- xrdp (user xrdp) cannot create it"
      say "  ${DIM}last words from xrdp / xrdp-sesman:${R}"
      journalctl -u xrdp -u xrdp-sesman -b --no-pager -n 6 -o cat 2>/dev/null | sed 's/^/    /'
    fi
  fi
  printf '  %-22s %s\n' "open RDP sessions" "$(sessions)"
  printf '  %-22s %s\n' "default desktop" \
    "$(sed -n 's/^desktop=//p' "$DEFAULT_FILE" 2>/dev/null || true)${DIM} (site.yml: $desktop)${R}"
  printf '  %-22s %s\n' "XFCE installed" "$([ -x /usr/bin/startxfce4 ] && echo yes || echo no)"
  if [ -r /etc/xdg/autostart/gui-consent-banner.desktop ]; then
    if command -v zenity >/dev/null 2>&1; then ok "DCSA consent dialog at every RDP login"
    else warn "DCSA consent dialog installed but zenity is MISSING -- it is skipped (add zenity to the jammy mirror)"; fi
  fi
  printf '  %-22s %s\n' "GNOME installed" "$(have_gnome && echo yes || echo no)"
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
    ufw status 2>/dev/null | grep -E '^3389' | sed 's/^/  ufw: /' || warn "ufw is active and has no 3389 rule"
  fi
  say ""
  say "  ${DIM}What it needs: it-xrdp check [xfce|gnome]   Users pick: it-desktop xfce|gnome${R}"
}

[ "${1:-}" = -h ] || [ "${1:-}" = --help ] || [ "${1:-}" = help ] && { usage; exit 0; }
[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

case "${1:-status}" in
  status)  cmd_status ;;
  check)   shift; cmd_check "$@" ;;
  enable)  shift; cmd_enable "$@" ;;
  disable) cmd_disable ;;
  default) shift; cmd_default "$@" ;;
  *) usage; exit 2 ;;
esac
