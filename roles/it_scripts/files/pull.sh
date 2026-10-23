#!/usr/bin/env bash
# it-pull -- re-run the baseline from the repo, without the curl and without
# remembering flags.
#
# A LIGHT pull is the default and is what you want for a config change or a new
# it-* script: no apt work, no image builds, no benchmark evaluation, and it
# never touches a running container. The heavy paths are one word away.
#
#   it-pull              light: config, scripts, hardening re-assert  (the default)
#   it-pull full         + packages/images + a fresh usg audit and SCAP scan
#   it-pull scripts      the script-shipping roles only -- fastest way to ship one
#   it-pull ai           light + the Docker/compose stacks (ai nodes; see below)
#   it-pull check        Ansible --check. Changes nothing, but see the warning it
#                        prints: check mode cannot run a command, so a task that
#                        READS state gets no answer and the play can conclude the
#                        opposite of the truth. `it-pull status` is the reliable
#                        answer to "what is coming".
#   it-pull status       where this box pulls from, what it runs, and -- when it
#                        is behind -- the exact commits and files a pull brings in
#   it-pull log          follow / re-read the last run's output
#   it-pull load [PATH]  AIR-GAPPED: adopt a baseline repo carried in on media.
#                        Mirrors it to /srv/baseline.git and points this box at
#                        it, so `it-pull` works with no network. Auto-detects.
#                        Asks you to type YES first. `--yes` skips that ONE
#                        step for automation over SSH with no tty -- nothing
#                        else is skipped. `it-pull load --help` has the detail.
#
# NEITHER `light` NOR `full` TOUCHES DOCKER. The ai-runtime and ai-gpu tags are
# skipped by both, so an AI node can take STIG, audit and script updates with
# its containers left alone. `it-pull ai` is the deliberate opt-in that
# rewrites the compose files and can recreate containers.
#
# What `light` leaves out, and why that is safe:
#   packages   -- apt installs and image builds. A package-list change needs `full`.
#   evidence   -- `usg audit` and `oscap xccdf eval`. Those run on a box's first
#                 build, on the weekly oscap-scan timer, and on `it-stig run`.
#                 (This is group_vars usg_audit_on_pull / scap_scan_on_pull, so
#                 a plain ansible-pull gets the same treatment; `full` overrides.)
#
# The repo and branch are read off the ansible-pull checkout, so a box built
# from a mirror keeps using that mirror. The DEPLOYMENT PROFILE is read from
# /etc/stig-build/profile and passed back to ansible-pull -- nothing else
# persists it, and without it group_vars would default an EMI laptop to the
# development profile and rebuild it as one. Override for one run with
#   sudo it-pull --profile emi          (also: sudo REPO_URL=... BRANCH=... it-pull)
# and --profile PERSISTS it into /opt/it/site.yml, so a hand-typed ansible-pull
# builds the box the same way. Changing it asks you to type the name back.
# or put REPO_URL / BRANCH in /etc/stig-build/pull.conf (plain KEY=value).
set -uo pipefail
[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

UNIT="stig-pull"
STATE_DIR="/var/lib/it-pull"
PROFILE_FILE="/etc/stig-build/profile"
CONF_FILE="/etc/stig-build/pull.conf"

# Last-resort default only. Every other source is preferred, because the URL
# the box is actually checked out from is the one proven to work on its network.
DEFAULT_REPO="https://git.asplab.com/ASPLAB/ubuntu-stig-build.git"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; G=$'\033[32m'; Y=$'\033[33m'; RD=$'\033[31m'; R=$'\033[0m'
else B=""; DIM=""; G=""; Y=""; RD=""; R=""; fi

die() { printf '%s\n' "$*" >&2; exit 1; }

# Is a pull in flight? Deliberately NOT `systemctl is-active stig-pull`: the unit
# is transient and --collect frees it the moment it stops, so every query after
# that makes systemd log "Failed to open /run/systemd/transient/stig-pull.service"
# into the journal. On a box whose journal is audit evidence, a status command
# should not write errors into it. The process is the honest test anyway, and it
# also catches an ansible-pull someone started by hand.
pull_running() { pgrep -f '[a]nsible-pull' >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Where does this box pull from?
# ---------------------------------------------------------------------------
getkey() {  # $1 = key, $2 = file -> value on stdout, empty if unset
  [ -r "$2" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$2" | tail -1 | tr -d "\"'" | tr -d '\r'
}
getkey_or() { local v; v=$(getkey "$1" "$2"); [ -n "$v" ] && printf '%s' "$v" || printf '%s' "$3"; }

CHECKOUT="/root/.ansible/pull/$(hostname -s 2>/dev/null || hostname)"
[ -d "$CHECKOUT/.git" ] || CHECKOUT=""

resolve_repo() {
  local v
  [ -n "${REPO_URL:-}" ] && { printf '%s' "$REPO_URL"; return; }         # this run
  v=$(getkey REPO_URL "$CONF_FILE");  [ -n "$v" ] && { printf '%s' "$v"; return; }   # local override
  if [ -n "$CHECKOUT" ]; then                                            # the live checkout
    v=$(git -C "$CHECKOUT" config --get remote.origin.url 2>/dev/null)
    [ -n "$v" ] && { printf '%s' "$v"; return; }
  fi
  v=$(getkey baseline_repo "$PROFILE_FILE")                              # last pull recorded it
  [ -n "$v" ] && [ "$v" != unknown ] && { printf '%s' "$v"; return; }
  printf '%s' "$DEFAULT_REPO"
}
resolve_branch() {
  local v
  [ -n "${BRANCH:-}" ] && { printf '%s' "$BRANCH"; return; }
  v=$(getkey BRANCH "$CONF_FILE"); [ -n "$v" ] && { printf '%s' "$v"; return; }
  v=$(getkey baseline_branch "$PROFILE_FILE")
  [ -n "$v" ] && [ "$v" != unknown ] && { printf '%s' "$v"; return; }
  printf 'main'
}
REPO="$(resolve_repo)"
BR="$(resolve_branch)"

# WHICH PROFILE IS THIS BOX? bootstrap.sh passes -e deployment_profile=<x> and
# nothing persists it: group_vars defaults to `development`, so an ansible-pull
# run WITHOUT that -e silently rebuilds an EMI laptop as a development
# workstation -- which turns off usb_storage_enabled, the dta carve-out and the
# camera/mic lockdown. it_scripts records the profile it was built with in
# /etc/stig-build/profile on every run, so pass that back. If it cannot be
# determined, REFUSE rather than let the default reprofile the box.
SITE_YML="${SITE_YML:-/opt/it/site.yml}"

# site.yml is the AUTHORITY, and that is the point. Reading the profile back
# from /etc/stig-build/profile alone only carries forward whatever the last run
# happened to record -- if a run got it wrong once, every later run inherits the
# mistake. site.yml is loaded by local.yml's pre_tasks above group_vars, so a
# profile written there is applied by ANY path: it-pull, a hand-typed
# ansible-pull, the stig-build timer. That is what makes the setting stick.
site_profile() { sed -nE 's/^deployment_profile[[:space:]]*:[[:space:]]*//p' "$SITE_YML" 2>/dev/null \
                 | tail -1 | tr -d "\"' " ; }

# Does site.yml still parse? A broken one does not degrade gracefully: local.yml
# loads it in pre_tasks, include_vars fails, and the WHOLE pull stops before any
# role runs -- which is how a stray hand-appended line stopped an AI node dead.
# Ansible carries PyYAML, so this is the same parser that will judge it.
yaml_ok() {   # $1 = file -> 0 and silent, or 1 with the parser's complaint
  [ -s "$1" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  python3 -c 'import sys, yaml
try:
    yaml.safe_load(open(sys.argv[1]))
except Exception as e:
    print(str(e).splitlines()[0]); sys.exit(1)' "$1" 2>&1
}

# WHERE the document ends, which is not where the parser gives up.
#
# A YAML parser reports the line it could not continue from, and for this class
# of fault that is always BELOW the cause -- on dev-ai2 it named line 41 while
# the offending line was in the twenties. Worse, the obvious search is a red
# herring: a bare `...` or `---` will do this, but so will ANY construct that
# completes the document by itself, and the one that actually happened (a key
# that lost its colon, so its value became a top-level scalar) matches no such
# grep at all.
#
# So: ask the parser for the first document's ROOT NODE and print it. If that is
# a Scalar, the file's whole first document is one bare value and the line is
# named exactly.
yaml_why() {   # $1 = file -> prints the analysis, never fails
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$1" <<'PYWHY' 2>/dev/null || true
import sys, yaml
p = sys.argv[1]
lines = open(p, errors="replace").read().splitlines()
ev = []
try:
    for e in yaml.parse(open(p, errors="replace")):
        ev.append(e)
        if isinstance(e, yaml.DocumentEndEvent):
            break
except Exception:
    pass
root = None
for i, e in enumerate(ev):
    if isinstance(e, yaml.DocumentStartEvent) and i + 1 < len(ev):
        root = ev[i + 1]
        break
if root is None:
    sys.exit(0)
a = root.start_mark.line
b = getattr(root, "end_mark", root.start_mark).line
kind = type(root).__name__.replace("Event", "")
print()
print("  The first YAML document is a %s at lines %d-%d, and it ENDS there." % (kind, a + 1, b + 1))
if kind == "Scalar":
    print("  A bare value with no key is a complete document on its own, so everything")
    print("  below it is a second document. That line almost certainly lost its colon.")
else:
    print("  The document closes there, so everything below it is unreachable.")
print()
for i in range(max(0, a - 3), min(len(lines), b + 3)):
    print("  %s %4d: %s" % (">>" if a <= i <= b else "  ", i + 1, lines[i]))
PYWHY
}

PROFILE_ARG=""                       # --profile, parsed below with the others
SITE_PROFILE="$(site_profile)"
RECORDED_PROFILE="$(getkey deployment_profile "$PROFILE_FILE")"

# ---------------------------------------------------------------------------
# The modes. This is the whole point of the script: the skip-tags and -e
# strings live HERE, once, instead of in somebody's shell history.
# ---------------------------------------------------------------------------
NO_AI="ai-runtime,ai-gpu"

mode_args() {
  case "$1" in
    light)   printf '%s' "--skip-tags packages,$NO_AI" ;;
    full)    printf '%s' "--skip-tags $NO_AI -e usg_audit_on_pull=always -e scap_scan_on_pull=always" ;;
    scripts) printf '%s' "--tags scripts" ;;
    ai)      printf '%s' "--skip-tags packages" ;;
    check)   printf '%s' "--check --diff --skip-tags packages,$NO_AI" ;;
  esac
}
mode_desc() {
  case "$1" in
    light)   echo "no apt, no image builds, no scan, no container touched" ;;
    full)    echo "packages and images, plus a fresh usg audit and SCAP scan (still no container touched)" ;;
    # --tags matches per TASK, not per role, so this is every task tagged
    # 'scripts' wherever it lives -- it_scripts, powerstrux, and remote_desktop's
    # it-rdp. Anything NOT tagged (an xrdp.ini key, say) needs a light pull.
    scripts) echo "every script-shipping task (it_scripts, powerstrux, it-rdp)" ;;
    ai)      echo "${Y}INCLUDES the AI runtime -- rewrites compose files and may recreate containers${R}" ;;
    check)   echo "dry run -- reports what would change, changes nothing" ;;
  esac
}

# ---------------------------------------------------------------------------
# status / log
# ---------------------------------------------------------------------------
last_line() {
  local rc when mode
  [ -r "$STATE_DIR/last.rc" ] || { printf '%sno it-pull run recorded on this box%s' "$DIM" "$R"; return; }
  rc=$(cat "$STATE_DIR/last.rc" 2>/dev/null)
  mode=$(cat "$STATE_DIR/last.mode" 2>/dev/null || echo '?')
  when=$(date -r "$STATE_DIR/last.rc" '+%Y-%m-%d %H:%M' 2>/dev/null)
  if [ "$rc" = 0 ]; then printf '%slast run: %s (%s) OK%s' "$G" "$when" "$mode" "$R"
  else printf '%slast run: %s (%s) FAILED rc=%s -- see `it-pull log`%s' "$RD" "$when" "$mode" "$rc" "$R"; fi
}

do_status() {
  printf '%sit-pull status%s  (%s)\n\n' "$B" "$R" "$(hostname)"
  printf '  repo      : %s\n' "$REPO"
  printf '  branch    : %s\n' "$BR"
  printf '  checkout  : %s\n' "${CHECKOUT:-none yet -- the first it-pull clones it}"
  printf '  profile   : %s\n' "${PROFILE_NAME:-unknown}"
  if [ -n "$SITE_PROFILE" ]; then
    printf '              persisted in %s\n' "$SITE_YML"
  else
    printf '              %sNOT persisted%s -- only %s records it, so a hand-typed\n' "$Y" "$R" "$PROFILE_FILE"
    printf '              ansible-pull with no -e would rebuild this box as `development`.\n'
    printf '              Fix once: sudo it-pull --profile %s\n' "${PROFILE_NAME:-<name>}"
  fi
  local yerr
  if ! yerr=$(yaml_ok "$SITE_YML"); then
    printf '  %sBROKEN%s    : %s does not parse as YAML -- the NEXT PULL WILL FAIL\n' "$RD" "$R" "$SITE_YML"
    printf '              %s\n' "$yerr"
    printf '              Fix or remove the offending line, then re-check: it-pull status\n'
  fi
  if [ -n "$SITE_PROFILE" ] && [ -n "$RECORDED_PROFILE" ] && [ "$SITE_PROFILE" != "$RECORDED_PROFILE" ]; then
    printf '              %sMISMATCH%s -- site.yml says %s, the last run built %s.\n' \
           "$RD" "$R" "$SITE_PROFILE" "$RECORDED_PROFILE"
    printf '              The next pull will build %s.\n' "$SITE_PROFILE"
  fi
  printf '  running   : %s\n' "$(getkey_or baseline_revision "$PROFILE_FILE" unknown)"

  if [ -n "$CHECKOUT" ]; then
    local local_sha remote_sha
    local_sha=$(git -C "$CHECKOUT" rev-parse --short HEAD 2>/dev/null)
    # Ask the server without fetching: cheap, and it cannot disturb the
    # checkout. A closed-network box just reports unreachable.
    remote_sha=$(GIT_TERMINAL_PROMPT=0 timeout 15 git -C "$CHECKOUT" ls-remote --heads origin "$BR" 2>/dev/null \
                 | awk 'NR==1{print substr($1,1,7)}')
    if [ -z "$remote_sha" ]; then
      printf '  remote    : %sunreachable%s -- %s\n' "$Y" "$R" "$REPO"
      printf '              Expected on a closed network. A pull will fail until it is reachable.\n'
    elif [ "$local_sha" = "$remote_sha" ]; then
      printf '  remote    : %sup to date (%s)%s\n' "$G" "$remote_sha" "$R"
    else
      printf '  remote    : %sbehind%s -- box %s, origin/%s %s   ->  run: it-pull\n' \
             "$Y" "$R" "$local_sha" "$BR" "$remote_sha"
      # What is actually coming. THIS is the honest answer to "what would a pull
      # change" -- Ansible check mode is not (see `it-pull check`). A fetch only
      # moves refs; it never touches the checkout's working tree, so reading
      # this cannot half-apply anything.
      if GIT_TERMINAL_PROMPT=0 timeout 30 git -C "$CHECKOUT" fetch --quiet origin "$BR" 2>/dev/null; then
        local n
        n=$(git -C "$CHECKOUT" rev-list --count HEAD..FETCH_HEAD 2>/dev/null)
        printf '\n  Incoming commits (%s):\n' "${n:-?}"
        git -C "$CHECKOUT" log --oneline --no-decorate -15 HEAD..FETCH_HEAD 2>/dev/null | sed 's/^/    /'
        [ "${n:-0}" -gt 15 ] 2>/dev/null && printf '    ... and %s more\n' "$((n-15))"
        printf '\n  Files they touch:\n'
        git -C "$CHECKOUT" diff --stat HEAD FETCH_HEAD 2>/dev/null | tail -12 | sed 's/^/    /'
      fi
    fi
  fi

  printf '\n  %s\n' "$(last_line)"
  pull_running \
    && printf '  %sA pull is running right now.%s  Follow it: it-pull log\n' "$Y" "$R"

  printf '\n  Evidence -- deliberately NOT part of a routine pull:\n'
  # is-enabled prints "not-found" AND exits non-zero, so a `|| echo` fallback
  # printed both. Capture it and normalise.
  local timer; timer=$(systemctl is-enabled oscap-scan.timer 2>/dev/null || true)
  case "${timer:-}" in ''|not-found) timer="NOT INSTALLED" ;; esac
  printf '    weekly scan : oscap-scan.timer %s\n' "$timer"
  printf '    on demand   : sudo it-stig run\n'
}

do_log() {
  if pull_running; then
    printf '%sFollowing the run in progress. Ctrl-C stops WATCHING, not the run.%s\n' "$DIM" "$R"
    journalctl -u "$UNIT" -f --no-pager -o cat
  else
    journalctl -u "$UNIT" --no-pager -o cat -n "${LOG_LINES:-200}"
  fi
}

# ---------------------------------------------------------------------------
# The run.
#
# Detached as a transient systemd unit, exactly as bootstrap.sh does it: a full
# pull can restart GDM, which kills anything launched from a GUI terminal and
# leaves the box half-configured. Detached means closing the terminal -- or
# losing the RDP session the pull just bounced -- cannot break the run.
# ---------------------------------------------------------------------------
persist_profile() {   # $1 = profile name -> written into site.yml, idempotently
  local want="$1"
  install -d -m 2770 -o root -g "$(stat -c %G /opt/it 2>/dev/null || echo sudo)" \
    "$(dirname "$SITE_YML")" 2>/dev/null || true
  touch "$SITE_YML" 2>/dev/null || { warn_no_site; return 0; }
  cp -a "$SITE_YML" "$SITE_YML.pre-it-pull" 2>/dev/null || true
  if grep -qE '^deployment_profile[[:space:]]*:' "$SITE_YML" 2>/dev/null; then
    sed -i -E "s|^deployment_profile[[:space:]]*:.*|deployment_profile: $want|" "$SITE_YML"
  else
    printf '\n# Written by it-pull. Which profile this box is. local.yml loads this\n# above group_vars, so ANY ansible-pull builds it the same way.\ndeployment_profile: %s\n' \
      "$want" >> "$SITE_YML"
  fi
  # Never leave site.yml unparseable: the next pull would stop in pre_tasks,
  # before any role runs, and the cause would be this command.
  local yerr
  if ! yerr=$(yaml_ok "$SITE_YML"); then
    if [ -f "$SITE_YML.pre-it-pull" ]; then
      mv -f "$SITE_YML.pre-it-pull" "$SITE_YML"
      die "writing the profile would have left $SITE_YML unparseable, so it was restored:
  $yerr
Fix the file by hand, then run this again."
    fi
    die "$SITE_YML does not parse as YAML: $yerr"
  fi
  rm -f "$SITE_YML.pre-it-pull"
  printf '    profile persisted to %s\n' "$SITE_YML"
}
warn_no_site() {
  printf '%s    could not write %s -- the profile is passed for THIS run only%s\n' \
    "$Y" "$SITE_YML" "$R"
}

galaxy_refresh() {
  # requirements.yml almost never changes, but when it does, ansible-pull will
  # not install the new collection for you -- the play just fails on a missing
  # module. Install it AFTER the run (the checkout is current by then) so the
  # next pull is sound, and say so rather than leaving a mystery failure.
  local req="$CHECKOUT/requirements.yml" sum old
  # legacy.yml runs on the collections bundled with 22.04's ansible package and
  # never reads this file -- every legacy VM warned on every pull for nothing.
  [ "$PLAYBOOK" = legacy.yml ] && return 0
  [ -n "$CHECKOUT" ] && [ -r "$req" ] || return 0
  sum=$(sha256sum "$req" | awk '{print $1}')
  old=$(cat "$STATE_DIR/requirements.sha" 2>/dev/null || echo "")
  [ "$sum" = "$old" ] && return 0
  printf '%srequirements.yml changed -- installing roles/collections...%s\n' "$DIM" "$R"
  if ansible-galaxy install -r "$req" >/dev/null 2>&1; then
    printf '%s' "$sum" > "$STATE_DIR/requirements.sha"
    echo "  done. If this run failed on a missing module, re-run it-pull."
  # Offline, which is most of the fleet: Galaxy is unreachable, but the
  # collections installed at build time usually already satisfy the new file
  # (a changed range, not a new collection). --offline asks exactly that, and
  # is recorded so the box stops warning on every pull.
  elif ansible-galaxy collection install -r "$req" --offline >/dev/null 2>&1; then
    printf '%s' "$sum" > "$STATE_DIR/requirements.sha"
    echo "  Galaxy unreachable, but the installed collections already satisfy it."
  else
    printf '%s  the installed collections do not satisfy requirements.yml, and Galaxy is\n' "$Y"
    printf '  unreachable from here. See: ansible-galaxy collection list%s\n' "$R"
  fi
}

do_run() {
  local mode="$1" args rc runner follower
  args="$(mode_args "$mode")"

  command -v ansible-pull >/dev/null 2>&1 || die \
"ansible-pull is not installed -- this box was never bootstrapped, or ansible was removed.
  sudo apt-get install -y ansible git"

  # PRE-FLIGHT: does site.yml still parse? local.yml loads it in pre_tasks, so a
  # broken one stops the play before a single role runs -- and what the operator
  # sees is a sixty-line Ansible failure with the real complaint buried in a JSON
  # blob. Worse, it is self-sustaining: the fix for whatever broke the file ships
  # THROUGH a pull, and the pull is what cannot run. Caught here it costs one
  # readable line instead.
  #
  # dev-ai2 hit exactly this: a stray `...` (YAML's document-end marker) left in
  # the file by a hand-edit ended the document, so everything after it was a
  # second document with no `---` and the whole node stopped updating.
  local site_err
  if ! site_err=$(yaml_ok "$SITE_YML"); then
    printf '%s%s does not parse as YAML, so this pull would stop before any role ran:%s\n\n  %s\n' \
      "$RD" "$SITE_YML" "$R" "$site_err"
    yaml_why "$SITE_YML"
    die "
Nothing else on this box is wrong. Fix that file, then run this again. Check a
fix before you do:
  sudo python3 -c 'import yaml; yaml.safe_load(open(\"$SITE_YML\")); print(\"ok\")'"
  fi

  # Make the profile STICK. Written into site.yml, which local.yml loads above
  # group_vars, so a hand-typed `ansible-pull` with no -e builds this box the
  # same way it-pull does. Without this, the profile is only as good as the
  # flag on whichever command someone happened to type -- which is how ASP-2
  # came to be building as `development`.
  if [ -n "$PROFILE_NAME" ] && [ "$PROFILE_NAME" != "$SITE_PROFILE" ]; then
    if [ -n "$SITE_PROFILE" ]; then
      printf '%sPROFILE CHANGE%s  %s  ->  %s\n' "$Y" "$R" "$SITE_PROFILE" "$PROFILE_NAME"
      echo   "  This REBUILDS the box under a different profile. Going to or from emi"
      echo   "  changes USB storage, the dta carve-out, the camera/mic lockdown, the"
      echo   "  firewall service set and the installed application set."
      [ -t 0 ] || die "a profile change needs confirmation and there is no terminal -- run it interactively"
      printf '  Type the new profile name to confirm: '
      read -r _confirm
      [ "$_confirm" = "$PROFILE_NAME" ] || die "not confirmed -- nothing was run"
    fi
    persist_profile "$PROFILE_NAME"
  fi

  [ -n "$PROFILE_NAME" ] || die \
"Cannot tell which profile this box was built as, so refusing to run.

/etc/stig-build/profile has no deployment_profile line. Without it ansible-pull
falls back to group_vars' default (development) and REBUILDS this box under the
wrong profile -- on an EMI laptop that turns off USB storage, the dta carve-out
and the camera/mic lockdown.

Pass it explicitly this once:   sudo PROFILE=emi it-pull
(development | ai | baseline | emi | emi-unclass | legacy)"

  pull_running && {
    echo "A pull is already running. Follow it with: it-pull log" >&2; exit 1; }

  mkdir -p "$STATE_DIR"; chmod 0750 "$STATE_DIR"
  printf '%s' "$mode" > "$STATE_DIR/last.mode"
  rm -f "$STATE_DIR/last.rc"

  printf '%s==> it-pull %s%s\n' "$B" "$mode" "$R"
  printf '    %s\n' "$(mode_desc "$mode")"
  printf '    %s  (%s)\n' "$REPO" "$BR"
  printf '    profile: %s\n' "$PROFILE_NAME"
  if [ "$mode" = check ]; then
    printf '    %sAnsible check mode does not run commands, so a task that READS state
' "$Y"
    printf '    with a command gets no answer and the play can conclude the opposite of
'
    printf '    the truth -- then stop at a safety assert. Nothing is changed either way.
'
    printf '    For "what is coming", use: it-pull status%s\n' "$R"
  fi
  echo

  local since; since=$(date '+%Y-%m-%d %H:%M:%S')
  # --wait, in the background, instead of polling `systemctl is-active` in a
  # loop. --collect frees the transient unit the instant it stops, and every
  # query after that makes systemd log "Failed to open
  # /run/systemd/transient/stig-pull.service" -- six of them, in the journal
  # that is this box's audit evidence. --wait blocks until the unit finishes
  # with no polling at all, so there is nothing to log.
  #
  # The exit code still goes to a file: `it-pull status` reads it back on a
  # later invocation, when the unit is long gone.
  systemd-run --unit="$UNIT" --collect --wait \
    /bin/sh -c "ansible-pull -U '$REPO' -C '$BR' -i localhost, $PLAYBOOK \
                  -e deployment_profile='$PROFILE_NAME' $args; \
                rc=\$?; echo \$rc > '$STATE_DIR/last.rc'; exit \$rc" >/dev/null 2>&1 &
  runner=$!

  # journalctl -f never exits on its own; it is killed once the runner returns.
  journalctl -u "$UNIT" -f --no-pager -o cat --since "$since" 2>/dev/null &
  follower=$!
  wait "$runner"
  sleep 2                       # let the follower flush the closing lines
  kill "$follower" 2>/dev/null; wait "$follower" 2>/dev/null

  galaxy_refresh
  rc=$(cat "$STATE_DIR/last.rc" 2>/dev/null || echo "")
  echo
  case "$rc" in
    0)  printf '%s[OK]%s   it-pull %s finished.\n' "$G" "$R" "$mode" ;;
    "") printf '%s[?]%s    no exit code recorded -- check: it-pull log\n' "$Y" "$R" ;;
    *)  printf '%s[FAIL]%s ansible-pull exited %s. Full output: it-pull log\n' "$RD" "$R" "$rc" ;;
  esac
  [ "$mode" = light ] && [ "$rc" = 0 ] && \
    printf '%s        Packages and evidence were skipped by design -- `it-pull full` for those.%s\n' "$DIM" "$R"
  [ "$mode" = check ] && [ "$rc" != 0 ] && \
    printf '%s        A check-mode failure is not a box failure. Read the failing task: a
        probe that could not run is the usual cause, not a real fault.%s\n' "$DIM" "$R"
  return "${rc:-1}"
}

# --profile has to be an ARGUMENT, not an environment variable: the script
# self-elevates with `sudo -- "$0" "$@"`, and sudo's env_reset drops PROFILE=
# on the way through, so `PROFILE=emi it-pull` would silently do nothing.
# (`sudo PROFILE=emi it-pull` does work, and is still honoured.)
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE_ARG="${2:-}"; shift ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
set -- "${ARGS[@]:-}"

# Precedence: --profile, then PROFILE= in the environment, then site.yml (the
# persisted setting), then whatever the last run recorded.
PROFILE_NAME="$PROFILE_ARG"
[ -n "$PROFILE_NAME" ] || PROFILE_NAME="${PROFILE:-}"
[ -n "$PROFILE_NAME" ] || PROFILE_NAME="$SITE_PROFILE"
[ -n "$PROFILE_NAME" ] || PROFILE_NAME="$RECORDED_PROFILE"

case "${PROFILE_NAME:-none}" in
  none|development|ai|baseline|emi|emi-unclass|desktop|server|legacy) : ;;
  *) die "not a deployment profile: '$PROFILE_NAME'
Valid: development | ai | baseline | emi | emi-unclass | legacy" ;;
esac

# `legacy` (the Ubuntu 22.04 VMs) runs its OWN playbook; local.yml is 24.04-only
# and refuses anything else. Each playbook also refuses the other's boxes.
PLAYBOOK=local.yml
[ "$PROFILE_NAME" = legacy ] && PLAYBOOK=legacy.yml
# Say it here, plainly: on 22.04 local.yml does not even parse (its modules are
# newer than 22.04's Ansible 2.10), and legacy.yml refuses 24.04.
_rel="$(. /etc/os-release 2>/dev/null; echo "${VERSION_ID:-}")"
if [ "$_rel" = 22.04 ] && [ -n "$PROFILE_NAME" ] && [ "$PROFILE_NAME" != none ] && [ "$PROFILE_NAME" != legacy ]; then
  die "This box is Ubuntu 22.04: its profile is \`legacy\`, not '$PROFILE_NAME'.
  sudo it-pull --profile legacy"
fi
if [ "$_rel" != 22.04 ] && [ "$PROFILE_NAME" = legacy ]; then
  die "The legacy profile is for Ubuntu 22.04 only; this box is ${_rel:-unknown}."
fi

# ---------------------------------------------------------------------------
# it-pull load -- the offline half.
#
# `it-repo` carries PACKAGES in on media; this carries the BASELINE ITSELF, so
# an air-gapped box can take a new it-* script or a STIG fix without ever
# reaching git.asplab.com. ansible-pull accepts a local path as a git URL, and
# REPO_URL in pull.conf already overrides where this script pulls from -- load
# is the safe, checked way to set it rather than editing that file by hand.
#
# ADMIN ONLY, deliberately, and NOT added to the dta sudoers grant that covers
# `it-repo load`. Packages carried on media are one thing; the baseline is
# executed as root by the next pull, so whoever chooses it chooses what runs on
# the box. On EMI, where the admin cannot mount the media, the two-step is:
# the DTA copies the clone somewhere on disk, the admin loads it from there.
# ---------------------------------------------------------------------------
BASELINE_MIRROR="${BASELINE_MIRROR:-/srv/baseline.git}"

# Same shape as it-repo's scan. Deliberately a second copy rather than a shared
# file: that script is dta-facing and lives in /usr/local/sbin, this one is
# admin-only under /opt/it, and neither has to agree with the other to be right.
media_mounts() {
  local mp
  { for mp in /media/*/* /media/* /run/media/*/* /mnt/* /mnt; do
      [ -d "$mp" ] && mountpoint -q "$mp" 2>/dev/null && printf '%s\n' "$mp"
    done
    lsblk -rno MOUNTPOINT,RM,TRAN 2>/dev/null \
      | awk '$1 != "" && $1 != "/" && ($2 == "1" || $3 == "usb") {print $1}'
  } | sort -u
}

# Is this a clone of THIS baseline? Checked by content, not by name: a directory
# called ubuntu-stig-build.git proves nothing, and adopting the wrong repo means
# running someone else's playbook as root on the next pull.
is_baseline_repo() {   # $1 = candidate git dir
  git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || return 1
  git -C "$1" cat-file -e "refs/heads/$BR:local.yml" 2>/dev/null || return 1
  git -C "$1" cat-file -e "refs/heads/$BR:roles/it_scripts" 2>/dev/null || return 1
  return 0
}

find_baselines() {   # $1 = where to look -> candidate git dirs
  { find "$1" -maxdepth 5 -type d \( -name '*.git' -o -name '.git' \) -not -path '*/.*/*' 2>/dev/null
    find "$1" -maxdepth 4 -type d -name 'ubuntu-stig-build*' 2>/dev/null
  } | while read -r d; do
        [ "$(basename "$d")" = .git ] && d=$(dirname "$d")
        is_baseline_repo "$d" && printf '%s\n' "$d"
      done | sort -u
}

describe_repo() {   # $1 = git dir -> one line about its head
  git -C "$1" log -1 --format='%h  %ad  %s' --date=short "$BR" 2>/dev/null | cut -c1-90
}

load_usage() {
  cat <<'USAGE'
it-pull load [PATH] [--yes]

Adopt a baseline repo carried in on media (or handed over by any other means)
and point this box at it, so `it-pull` works with no network.

  PATH        a `git clone --mirror` of this baseline. Omit it to scan
              attached media and use the first one found.
  --yes, -y   skip the typed confirmation. For automation only -- see below.

Without --yes this asks you to type YES, because the next pull runs the
adopted repository as root and this is the only moment to look at it.

--yes substitutes for that keystroke and for NOTHING ELSE. The repository is
still validated the same way (a git repo whose branch carries local.yml and
roles/it_scripts), an invalid one is still refused with the same message and
the same exit status, and the mirror, ownership, permissions and pull.conf
write are all unchanged. A caller can only tell adopted from refused by the
exit code, which is the point.

Equivalent to --yes:  IT_PULL_ASSUME_YES=1 it-pull load /path/to/baseline.git

Every adoption is logged to syslog (tag: it-pull), and one made with --yes
says so and names the invoking user, so an automated adoption is
distinguishable from a human one in the audit trail.
USAGE
}

cmd_load() {
  local src="" cands mp n=0 pick assume_yes="${IT_PULL_ASSUME_YES:-0}"

  # --yes may appear before or after PATH; a caller scripting this should not
  # have to care which.
  while [ $# -gt 0 ]; do
    case "$1" in
      -y|--yes)  assume_yes=1; shift ;;
      -h|--help) load_usage; return 0 ;;
      --)        shift; break ;;
      -*)        die "unknown option for load: $1  (try: it-pull load --help)" ;;
      *)         [ -n "$src" ] && die "load takes one PATH, and got two: $src and $1"
                 src="$1"; shift ;;
    esac
  done

  command -v git >/dev/null 2>&1 || die "git is not installed"

  if [ -n "$src" ]; then
    [ -d "$src" ] || die "no such directory: $src"
    is_baseline_repo "$src" || die \
"that is not a clone of this baseline: $src
It must be a git repository whose $BR branch contains local.yml and roles/it_scripts.
Make one on a connected box with:
  git clone --mirror $DEFAULT_REPO baseline.git"
    cands="$src"
  else
    head2_load "Looking for a baseline repo on attached media"
    cands=""
    while read -r mp; do
      [ -n "$mp" ] || continue
      cands="$cands$(find_baselines "$mp")
"
    done <<< "$(media_mounts)"
    cands=$(printf '%s' "$cands" | sed '/^$/d')
    [ -n "$cands" ] || die \
"no baseline repo found on attached media.

On a connected box:   git clone --mirror $DEFAULT_REPO baseline.git
Copy baseline.git onto the media, plug it in, and run this again.
Or point at one directly:  sudo it-pull load /path/to/baseline.git"
  fi

  n=$(printf '%s\n' "$cands" | wc -l)
  pick=$(printf '%s\n' "$cands" | head -1)
  if [ "$n" -gt 1 ]; then
    printf '  %sMore than one candidate found; using the first:%s\n' "$Y" "$R"
    printf '%s\n' "$cands" | sed 's/^/      /'
    printf '\n'
  fi

  head2_load "Plan"
  printf '  from      : %s\n' "$pick"
  printf '  its head  : %s\n' "$(describe_repo "$pick")"
  printf '  into      : %s\n' "$BASELINE_MIRROR"
  printf '  this box  : %s (%s)\n' "${RECORDED_PROFILE:-unknown profile}" \
         "$(getkey_or baseline_revision "$PROFILE_FILE" 'no recorded revision')"
  printf '  after this, `it-pull` reads %s instead of\n              %s\n' \
         "$BASELINE_MIRROR" "$REPO"

  # What is actually being adopted. On an air-gapped box this is the only
  # chance to look before the playbook runs as root.
  if [ -n "$CHECKOUT" ]; then
    local here
    here=$(git -C "$CHECKOUT" rev-parse HEAD 2>/dev/null)
    if [ -n "$here" ] && git -C "$pick" cat-file -e "$here" 2>/dev/null; then
      printf '\n  %sIncoming commits:%s\n' "$B" "$R"
      git -C "$pick" log --oneline --no-decorate -20 "$here..$BR" 2>/dev/null | sed 's/^/      /'
      local ahead; ahead=$(git -C "$pick" rev-list --count "$here..$BR" 2>/dev/null)
      [ "${ahead:-0}" -gt 20 ] 2>/dev/null && printf '      ... and %s more\n' "$((ahead - 20))"
      [ "${ahead:-0}" = 0 ] && printf '      %s(none -- the media is at the same commit this box runs)%s\n' "$DIM" "$R"
    else
      printf '\n  %sThis box'"'"'s current commit is not in that repo, so the change cannot be\n' "$Y"
      printf '  summarised. Check you are adopting the right clone.%s\n' "$R"
    fi
  fi

  # This gate is reached by BOTH routes -- an explicit PATH and the media scan
  # above -- so --yes covers the auto-detected case too.
  #
  # It substitutes for the typed YES and for nothing else: every check, the
  # mirror, the ownership and the pull.conf write below are unchanged, and an
  # invalid repo was already refused further up with the same message and
  # status it has always had.
  if [ "$assume_yes" = 1 ]; then
    printf '\n  %s--yes given: confirmation skipped by %s%s\n' \
      "$Y" "${SUDO_USER:-$(id -un)}" "$R"
    logger -t it-pull -p authpriv.notice \
      "baseline adopted WITHOUT interactive confirmation (--yes) by ${SUDO_USER:-$(id -un)}: $pick -> $BASELINE_MIRROR" \
      2>/dev/null || true
  elif [ -t 0 ]; then
    printf '\n  The next pull runs this repository as root. Type YES to adopt it: '
    local a; read -r a
    [ "$a" = YES ] || die "not confirmed -- nothing was changed"
    logger -t it-pull -p authpriv.notice \
      "baseline adopted after interactive confirmation by ${SUDO_USER:-$(id -un)}: $pick -> $BASELINE_MIRROR" \
      2>/dev/null || true
  else
    die "no terminal to confirm on -- run it interactively (or pass --yes)"
  fi

  head2_load "Mirroring"
  local tmp="${BASELINE_MIRROR}.new.$$"
  rm -rf "$tmp"
  # A fresh mirror rather than a fetch into the old one: it is a small repo, and
  # a clean clone cannot inherit a stale ref or a remote pointing at media that
  # is no longer attached.
  if git clone --quiet --mirror "$pick" "$tmp"; then
    rm -rf "${BASELINE_MIRROR}.old"
    [ -d "$BASELINE_MIRROR" ] && mv "$BASELINE_MIRROR" "${BASELINE_MIRROR}.old"
    mv "$tmp" "$BASELINE_MIRROR"
    rm -rf "${BASELINE_MIRROR}.old"
    chown -R root:root "$BASELINE_MIRROR"
    chmod -R go-w "$BASELINE_MIRROR"
    # A mirror inherits the source's HEAD, which on a repo created before the
    # master->main rename points at a branch that is not there. ansible-pull
    # asks for a named branch and does not care, but a human running
    # `git clone /srv/baseline.git` to look at what was adopted gets an empty
    # checkout and a confusing warning. Point it at the branch we pull.
    git -C "$BASELINE_MIRROR" show-ref --verify --quiet "refs/heads/$BR" \
      && git -C "$BASELINE_MIRROR" symbolic-ref HEAD "refs/heads/$BR"
    printf '  %sOK%s   %s  (%s)\n' "$G" "$R" "$BASELINE_MIRROR" "$(describe_repo "$BASELINE_MIRROR")"
  else
    rm -rf "$tmp"
    die "git clone --mirror failed -- is $pick readable and a real repository?"
  fi

  # Persist it the same way --profile is persisted: in a file every later run
  # reads, so nobody has to remember a flag.
  install -d -m 0700 "$(dirname "$CONF_FILE")"
  touch "$CONF_FILE"; chmod 0600 "$CONF_FILE"
  if grep -qE '^[[:space:]]*REPO_URL[[:space:]]*=' "$CONF_FILE"; then
    sed -i -E "s|^[[:space:]]*REPO_URL[[:space:]]*=.*|REPO_URL=$BASELINE_MIRROR|" "$CONF_FILE"
  else
    printf '# Written by `it-pull load`. This box pulls from carried media, not the network.\nREPO_URL=%s\n' \
      "$BASELINE_MIRROR" >> "$CONF_FILE"
  fi
  printf '  %sOK%s   %s now says REPO_URL=%s\n' "$G" "$R" "$CONF_FILE" "$BASELINE_MIRROR"

  # The existing checkout still points at the old origin. ansible-pull would
  # usually fix that itself; doing it here means `it-pull status` is right
  # immediately rather than after the next run.
  if [ -n "$CHECKOUT" ]; then
    git -C "$CHECKOUT" remote set-url origin "$BASELINE_MIRROR" 2>/dev/null \
      && printf '  %sOK%s   existing checkout repointed\n' "$G" "$R"
  fi

  printf '\n  Now run:  sudo it-pull        (or `full`, for packages and a scan)\n'
  # NOT "delete the REPO_URL line": the first pull from the mirror repoints the
  # checkout's origin at it, and with no REPO_URL this script falls back to that
  # origin -- so the box would keep pulling from the mirror. Verified.
  printf '  To go back to the network:  set REPO_URL=<network url> in %s\n\n' "$CONF_FILE"
}

head2_load() { printf '\n%s%s%s\n' "$B" "$*" "$R"; }

case "${1:-light}" in
  ""|light|quick)    do_run light ;;
  full)              do_run full ;;
  scripts)           do_run scripts ;;
  ai)                do_run ai ;;
  check|dry|dry-run) do_run check ;;
  # "$@", not "${1:-}": that passed only the first remaining word, so
  # `it-pull load /mnt/usb/baseline.git --yes` silently dropped the flag.
  load|adopt)        shift; cmd_load "$@" ;;
  status)            do_status ;;
  log|logs)          do_log ;;
  # The header block, however long it grows. A line range here goes stale the
  # moment anyone edits the comment above it, which is how `load --yes` could
  # have shipped without appearing in help at all.
  help|-h|--help)    awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0" ;;
  *) echo "unknown: $1  (try: it-pull help)" >&2; exit 2 ;;
esac
