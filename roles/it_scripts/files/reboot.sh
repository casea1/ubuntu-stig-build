#!/usr/bin/env bash
# it-reboot -- restart this workstation, for the people who use it.
#
# Engineers in the sentry group may run it (a sudoers grant that names each form
# below exactly); admins can as well. Bare-metal development and EMI boxes only.
#
# Usage:
#   it-reboot            ask for a reason, warn, restart in 1 minute
#   it-reboot --now      restart straight away (only when nobody else is on)
#   it-reboot --force    others are logged in: warn them, restart in 1 minute
#   it-reboot cancel     cancel a restart that it-reboot scheduled
#   it-reboot status     who is logged in, and any restart already scheduled
#
# What it refuses, and why:
#   - a baseline pull or apt/dpkg is running. A restart mid-ansible leaves a
#     half-applied baseline; mid-dpkg, a half-configured package.
#   - anyone ELSE is logged in, unless --force. These boxes are shared, and a
#     restart ends every RDP and SSH session on them, unsaved work included.
#     Only people count (UID 1000-65533): gdm is not someone.
#   - cancelling a restart it-reboot did not schedule. That one is an admin's.
#
# Every request is logged to the journal and auth.log with the caller and the
# reason (`journalctl -t it-reboot`); sudo logs the command itself.
#
# ---------------------------------------------------------------------------
set -uo pipefail
[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

DELAY_MIN=1
SCHED=/run/systemd/shutdown/scheduled
MARK=/run/it-reboot.scheduled
WHO="${SUDO_USER:-root}"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\e[1m'; DIM=$'\e[2m'; R=$'\e[0m'; RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'
else B=""; DIM=""; R=""; RED=""; GRN=""; YEL=""; fi
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %s%s%s\n' "$GRN" "$*" "$R"; }
warn() { printf '  %s%s%s\n' "$YEL" "$*" "$R"; }
die()  { printf '%s%s%s\n' "$RED" "$*" "$R" >&2; exit 1; }
log()  { logger -p auth.notice -t it-reboot -- "$*"; }
usage(){ awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }

# "<user> <uid> <tty-or-type>" for every live session of a person, one per line.
sessions() {
  local id name uid state class type tty
  for id in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}'); do
    name=$(loginctl show-session "$id" -p Name --value 2>/dev/null)
    uid=$(loginctl show-session "$id" -p User --value 2>/dev/null)
    state=$(loginctl show-session "$id" -p State --value 2>/dev/null)
    class=$(loginctl show-session "$id" -p Class --value 2>/dev/null)
    type=$(loginctl show-session "$id" -p Type --value 2>/dev/null)
    tty=$(loginctl show-session "$id" -p TTY --value 2>/dev/null)
    [ "$class" = user ] || continue
    [ "$state" = closing ] && continue
    case "$uid" in ''|*[!0-9]*) continue ;; esac
    [ "$uid" -ge 1000 ] && [ "$uid" -le 65533 ] || continue
    printf '%s %s %s\n' "$name" "$uid" "${tty:-$type}"
  done | sort -u
}

# The other people on the box: everyone but the caller, one name per line.
others() { sessions | awk -v me="$WHO" '$1 != me { print $1 }' | sort -u; }

# Why a restart must wait, or nothing.
busy() {
  systemctl is-active --quiet stig-pull 2>/dev/null && { say "a baseline pull (it-pull) is running -- see: sudo it-pull status"; return; }
  pgrep -x ansible-pull >/dev/null 2>&1 && { say "ansible-pull is running"; return; }
  pgrep -x 'apt|apt-get|dpkg|unattended-upgr' >/dev/null 2>&1 && { say "apt/dpkg is installing packages"; return; }
}

scheduled() { [ -r "$SCHED" ] && grep -q '^MODE=' "$SCHED"; }

scheduled_text() {
  local usec mode
  usec=$(sed -n 's/^USEC=//p' "$SCHED" 2>/dev/null)
  mode=$(sed -n 's/^MODE=//p' "$SCHED" 2>/dev/null)
  printf '%s at %s' "${mode:-shutdown}" "$(date -d "@$(( ${usec:-0} / 1000000 ))" '+%H:%M:%S' 2>/dev/null || echo '?')"
}

# A desktop pop-up in every graphical session, the caller's included. wall from
# `shutdown` reaches terminals and SSH; an RDP desktop never sees it.
notify_desktops() {
  local title="$1" body="$2" name uid what
  command -v notify-send >/dev/null 2>&1 || return 0
  sessions | while read -r name uid what; do
    case "$what" in x11|wayland) ;; *) continue ;; esac
    [ -S "/run/user/$uid/bus" ] || continue
    timeout 5 runuser -u "$name" -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
      notify-send -u critical -a "it-reboot" "$title" "$body" >/dev/null 2>&1 || true
  done
}

ask_reason() {
  local r=""
  [ -r /dev/tty ] || die "it-reboot asks for a reason -- run it from a terminal."
  while [ -z "$r" ]; do
    printf '  Reason for the restart: ' >/dev/tty
    IFS= read -r r </dev/tty || die "aborted"
    r=$(printf '%s' "$r" | tr -d '\000-\037\177' | cut -c1-200)
    r="${r#"${r%%[![:space:]]*}"}"
  done
  printf '%s' "$r"
}

cmd_status() {
  local s
  printf '\n%sLogged in%s\n' "$B" "$R"
  s=$(sessions)
  if [ -n "$s" ]; then printf '%s\n' "$s" | awk '{ printf "  %-20s %s\n", $1, $3 }'
  else say "  ${DIM}nobody${R}"; fi
  printf '\n%sRestart%s\n' "$B" "$R"
  if scheduled; then
    say "  scheduled: $(scheduled_text)"
    [ -r "$MARK" ] && say "  by it-reboot: $(cat "$MARK")" || say "  ${DIM}not by it-reboot -- an admin scheduled it${R}"
  else
    say "  ${DIM}none scheduled${R}"
  fi
  s=$(busy); [ -n "$s" ] && { printf '\n'; warn "a restart would be refused now: $s"; }
  printf '\n'
}

cmd_cancel() {
  scheduled || { rm -f "$MARK"; die "No restart is scheduled."; }
  [ -r "$MARK" ] || die "That restart was not scheduled by it-reboot ($(scheduled_text)). Ask an admin."
  shutdown -c "Restart cancelled by $WHO." || die "shutdown -c failed."
  log "user=$WHO action=cancel scheduled=\"$(cat "$MARK")\""
  rm -f "$MARK"
  notify_desktops "Restart cancelled" "$WHO cancelled the restart."
  ok "Cancelled."
}

cmd_reboot() {
  local mode="$1" why reason who_else n
  why=$(busy)
  [ -n "$why" ] && die "Not now: $why. Try again when it has finished."
  scheduled && die "A restart is already scheduled ($(scheduled_text)). See: it-reboot status"

  who_else=$(others)
  n=$(printf '%s' "$who_else" | grep -c . || true)
  if [ "$n" -gt 0 ]; then
    if [ "$mode" != force ]; then
      say ""
      warn "Other people are logged in, and a restart ends their sessions:"
      printf '%s\n' "$who_else" | sed 's/^/      /'
      say ""
      say "  Ask them first. To restart anyway, with a 1-minute warning to them:"
      say "      it-reboot --force"
      exit 1
    fi
  elif [ "$mode" = force ]; then
    mode=delay
  fi

  reason=$(ask_reason) || exit 1
  if [ "$mode" = now ]; then
    log "user=$WHO action=reboot-now reason=\"$reason\""
    say "  Restarting now."
    systemctl reboot
    exit $?
  fi

  printf '%s, %s: %s\n' "$WHO" "$(date '+%F %T')" "$reason" > "$MARK"
  log "user=$WHO action=reboot-in-${DELAY_MIN}m force=$([ "$mode" = force ] && echo yes || echo no) others=\"$(printf '%s' "$who_else" | paste -sd, -)\" reason=\"$reason\""
  if ! shutdown -r "+$DELAY_MIN" "Restart in $DELAY_MIN minute, requested by $WHO: $reason. Save your work." 2>/dev/null; then
    rm -f "$MARK"; die "shutdown refused to schedule the restart."
  fi
  notify_desktops "Restart in $DELAY_MIN minute" "$WHO is restarting this machine: $reason. Save your work now."
  ok "Restart scheduled in $DELAY_MIN minute. Everyone logged in has been warned."
  say "  ${DIM}Changed your mind?  it-reboot cancel${R}"
}

case "${1:-}" in
  "")        cmd_reboot delay ;;
  --now)     cmd_reboot now ;;
  --force)   cmd_reboot force ;;
  cancel)    cmd_cancel ;;
  status)    cmd_status ;;
  -h|--help) usage ;;
  *)         die "unknown option: $1  (try: it-reboot --help)" ;;
esac
