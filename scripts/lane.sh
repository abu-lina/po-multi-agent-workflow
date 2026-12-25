# shellcheck shell=bash
# Lane helpers for the foreman + crew workflow (docs/agents/foreman.md).
# Source from ~/.zshrc:  source ~/your-project/scripts/lane.sh
#
#   lane <issue> [slug] [claude] [model] [--background]   lanes are Claude-only; Copilot is an advisor (scripts/advisor)
#   lane_done <issue> [--force]           remove a merged lane
#   lane_status                           one line per lane: branch + PR state + CI + SIGNAL + MODE + MAIN
#   scripts/lane reply <issue> "<answer>" resume a stopped background lane
#   scripts/lane log <issue> [lines]      tail a background lane's .lane.log
#
# Sourced by zsh, this file defines only thin wrappers that run scripts/lane,
# so all logic runs under bash. scripts/lane sources it under bash for the
# real functions below.

if [ -n "${ZSH_VERSION:-}" ]; then
  # The zsh-only expansion lives in eval so bash and shellcheck never parse it.
  _lane_wrapper_bin="$(eval 'print -r -- ${${(%):-%x}:A:h}')/lane"
  function lane { "$_lane_wrapper_bin" start "$@"; }
  function lane_done { "$_lane_wrapper_bin" 'done' "$@"; }
  function lane_status { "$_lane_wrapper_bin" status "$@"; }
  return 0
fi

_lane_root() {
  git rev-parse --show-toplevel 2>/dev/null
}

_lane_dir() {
  local root="$1" issue="$2" lane_dir
  for lane_dir in "$root/.worktrees/$issue-"*/; do
    [[ -d "$lane_dir" ]] || continue
    printf '%s\n' "${lane_dir%/}"
    return 0
  done
}

_lane_port() {
  echo $((3000 + $1 % 1000))
}

_lane_base() {
  git fetch -q origin main || return 1
  printf '%s\n' origin/main
}

_lane_check_main() {
  # Block dirty checkouts and ensure local main is in sync with origin/main.
  local git_dir unpushed behind
  git_dir="$(git rev-parse --git-dir)" || return 1
  # Refuse rather than delete: the state may hold conflict resolutions and a rebase todo list (#69).
  local op=""
  if [[ -f "$git_dir/rebase-apply/applying" ]]; then
    op=am
  elif [[ -d "$git_dir/rebase-merge" || -d "$git_dir/rebase-apply" ]]; then
    op=rebase
  elif [[ -f "$git_dir/MERGE_HEAD" ]]; then
    op=merge
  fi
  if [[ -n "$op" ]]; then
    printf '%s in progress in the main checkout; finish it, or run "git %s --abort" if it is stale, before starting a lane; --abort discards the conflict resolutions and todo list made so far\n' "$op" "$op" >&2
    return 1
  fi
  # Block lane start when there are uncommitted changes outside .worktrees/.
  local dirty
  dirty="$(git status --porcelain | grep -Ev '^\?\? \.worktrees/')" || true
  if [[ -n "$dirty" ]]; then
    printf 'uncommitted changes in the main checkout; commit or stash before starting a lane:\n%s\n' "$dirty" >&2
    return 1
  fi

  if ! git rev-parse --verify main >/dev/null 2>&1; then
    printf 'no local main branch; run "git checkout main" once to create it\n' >&2
    return 1
  fi
  unpushed="$(git log --oneline refs/remotes/origin/main..refs/heads/main)" || return 1
  behind="$(git log --oneline refs/heads/main..refs/remotes/origin/main)" || return 1
  if [[ -n "$unpushed" && -n "$behind" ]]; then
    printf 'local main and origin/main have diverged; resolve manually before starting a lane\n' >&2
    return 1
  fi
  if [[ -n "$behind" ]]; then
    local n
    n="$(printf '%s\n' "$behind" | wc -l | tr -d ' ')"
    # update-ref on the checked-out branch moves HEAD but leaves index and files stale (#67).
    if [[ "$(git symbolic-ref -q --short HEAD)" == main ]]; then
      # merge silently overwrites an ignored local file at a path origin/main starts tracking.
      # --no-renames: a rename onto the path must count as an add. Fails closed on git errors;
      # check-ignore exits 1 when nothing matches.
      local top clobbered
      top="$(git rev-parse --show-toplevel)" || return 1
      clobbered="$(
        set -o pipefail
        git -C "$top" diff -z --no-renames --name-only --diff-filter=A HEAD refs/remotes/origin/main |
          { git -C "$top" check-ignore -z --stdin; (( $? <= 1 )); } |
          while IFS= read -r -d '' f; do
            if [[ -e "$top/$f" || -L "$top/$f" ]]; then printf '  %s\n' "$f"; fi
          done
      )" || { printf 'could not check incoming files against local ignored files; not fast-forwarding\n' >&2; return 1; }
      if [[ -n "$clobbered" ]]; then
        printf 'origin/main adds files you have locally as ignored files; move them aside before starting a lane:\n%s\n' "$clobbered" >&2
        return 1
      fi
      git merge -q --ff-only refs/remotes/origin/main ||
        { printf 'could not fast-forward local main to origin/main\n' >&2; return 1; }
    else
      # Unlike update-ref, fetch refuses when main is checked out in another worktree.
      git fetch -q . refs/remotes/origin/main:refs/heads/main || {
        printf 'could not fast-forward local main to origin/main; if main is checked out in another worktree, update it there\n' >&2
        return 1
      }
    fi
    printf 'fast-forwarded local main by %s commit(s)\n' "$n"
    return 0
  fi
  [[ -z "$unpushed" ]] && return 0
  printf 'local main is ahead of origin/main; push these commits before starting a lane:\n%s\n' "$unpushed" >&2
  return 1
}

# A relative core.hooksPath (husky: .husky/_) resolves against each worktree root, and the
# generated hooks directory is git-ignored, so a new worktree needs its own copy.
_lane_setup_hooks() {
  local root="$1" dir="$2" hooks
  hooks="$(git -C "$root" config --get core.hooksPath)" || return 0
  [[ -n "$hooks" && "$hooks" != /* && -d "$root/$hooks" ]] || return 0
  case "/$hooks/" in
    */./* | */../*)
      echo "skipping git hooks copy: core.hooksPath '$hooks' must not contain . or .. segments" >&2
      return 0
      ;;
  esac
  [[ -e "$dir/$hooks" ]] && return 0
  mkdir -p "$dir/$(dirname -- "$hooks")" || return 1
  cp -R "$root/$hooks" "$dir/$hooks"
}

# An inherited GH_HOST that matches no remote makes gh refuse to run. env -u scopes
# the unset to gh; a bare unset would leak into the shell that sourced this file.
_lane_gh() {
  env -u GH_HOST gh "$@"
}

_lane_type() {
  case "$(_lane_gh issue view "$1" --json labels --jq '[.labels[].name|select(startswith("type:"))][0]')" in
    type:feature) echo feat ;;
    type:bugfix | type:hotfix | type:security) echo fix ;;
    type:refactor) echo refactor ;;
    *) echo chore ;;
  esac
}

# A UI issue: a label with ui or frontend as a segment (area:ui, type:ui), or a UI area
# from docs/agents/skills.md (area:map, area:dashboard, area:admin).
# Returns 2 when gh fails, so the caller can say the check didn't run.
_lane_is_ui() {
  local ui
  ui="$(_lane_gh issue view "$1" --json labels --jq '[.labels[].name | select(test("(^|[:/-])(ui|frontend)($|[:/-])") or test("^area:(map|dashboard|admin)$"))] | length > 0')" || return 2
  [[ "$ui" == true ]]
}

# Lane bot token (#121): one keychain item, read only by the process that becomes claude. Tests may point
# elsewhere only with LANE_TEST_MODE=1, so a stray variable can't swap the item or the security binary.
_LANE_KC_SERVICE=po-lane-bot; _LANE_SECURITY_BIN=/usr/bin/security
if [[ "${LANE_TEST_MODE:-}" == 1 ]]; then
  _LANE_KC_SERVICE="${LANE_KEYCHAIN_SERVICE:-$_LANE_KC_SERVICE}"; _LANE_SECURITY_BIN="${LANE_SECURITY_BIN:-$_LANE_SECURITY_BIN}"
fi

# Look up the item; extra args go to security (-w prints the token). 10 s cap: a locked keychain can't hang a lane.
_lane_kc() {
  /usr/bin/perl -e 'alarm shift; exec @ARGV' 10 "$_LANE_SECURITY_BIN" find-generic-password \
    -s "$_LANE_KC_SERVICE" -a "${USER:-$(id -un)}" "$@" 2>/dev/null
}

# Before anything is made: no token warns, or refuses with LANE_REQUIRE_BOT=1.
_lane_bot_check() {
  _lane_kc > /dev/null && return 0
  if [[ "${LANE_REQUIRE_BOT:-}" == 1 ]]; then
    printf 'refusing: no lane bot token and LANE_REQUIRE_BOT=1; the owner runs scripts/lane token\n' >&2
    return 1
  fi
  printf "warning: no lane bot token, so the lane runs with the owner's login; run scripts/lane token\n" >&2
}

# Export the bot identity into this process only; call it in the subshell or process that execs claude.
# GH_TOKEN goes through the environment, never argv. The empty helper drops every inherited one (the
# owner's osxkeychain or gh helper), then gh answers git with GH_TOKEN.
# An unreadable token (timeout, malformed) fails closed with LANE_REQUIRE_BOT=1; a missing one was checked at start.
_lane_bot_export() {
  local tok rc=0
  tok="$(_lane_kc -w)" || rc=$?
  if [[ "$rc" == 142 || ( -n "$tok" && ! "$tok" =~ ^[A-Za-z0-9_]+$ ) ]]; then
    printf 'lane bot token: keychain read timed out or the token is malformed; run scripts/lane token --check\n' >&2
    [[ "${LANE_REQUIRE_BOT:-}" == 1 ]] && return 1
    return 0
  fi
  [[ -n "$tok" ]] || { [[ "${LANE_REQUIRE_BOT:-}" == 1 ]] && return 1; return 0; }
  # shortcut: replaces any GIT_CONFIG_COUNT entries the caller exported; append at its offset if someone needs them.
  export GH_TOKEN="$tok" GIT_CONFIG_COUNT=2 \
    GIT_CONFIG_KEY_0=credential.https://github.com.helper GIT_CONFIG_VALUE_0='' \
    GIT_CONFIG_KEY_1=credential.https://github.com.helper GIT_CONFIG_VALUE_1='!gh auth git-credential'
}

# scripts/lane token: security prompts for the token itself (hidden, typed twice), so it is never an
# argument. --check names the login it belongs to and never prints it.
lane_token() {
  local tok login
  case "${1:-}" in
    "")
      printf 'Paste the lane bot classic token (only the repo scope, no workflow) at the keychain prompt.\nA fine-grained token works only once the repos move to an organization.\n'
      "$_LANE_SECURITY_BIN" add-generic-password -U -s "$_LANE_KC_SERVICE" -a "${USER:-$(id -un)}" -w ||
        { printf 'could not store the lane bot token\n' >&2; return 1; }
      lane_token --check ;;
    --check)
      tok="$(_lane_kc -w)"
      [[ -n "$tok" ]] || { printf 'lane bot token: not set; run scripts/lane token\n' >&2; return 1; }
      login="$(GH_TOKEN="$tok" env -u GH_HOST gh api user --jq .login 2>/dev/null | tr -dc 'A-Za-z0-9-')"
      [[ -n "$login" ]] || { printf 'lane bot token: set, but gh api user failed with it (expired or revoked?); run scripts/lane token\n' >&2; return 1; }
      printf 'lane bot token: set, login %s\n' "$login" ;;
    *) printf 'usage: scripts/lane token [--check]\n' >&2; return 2 ;;
  esac
}

# scripts/lane pr-edit: a lane edits only its own PR's title or body. The number comes from the current
# branch, the body file must resolve (symlinks too) inside the worktree, and no other gh flag passes
# through. The --flag=value form keeps a value like "--base" a value.
lane_pr_edit() {
  local flag="${1:-}" val="${2:-}" top n
  [[ $# == 2 && ( "$flag" == --title || "$flag" == --body-file ) && -n "$val" ]] ||
    { printf 'usage: scripts/lane pr-edit --title <title> | --body-file <file>\n' >&2; return 2; }
  if [[ "$flag" == --body-file ]]; then
    if ! top="$(realpath "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null)" || [[ -z "$top" ]]; then
      printf 'pr-edit: not inside a git worktree\n' >&2; return 1
    fi
    if [[ ! -f "$val" ]] || ! val="$(realpath "$val")"; then
      printf 'pr-edit: no such file: %s\n' "$val" >&2; return 1
    fi
    [[ "$val" == "$top"/* ]] || { printf 'pr-edit: body file must be inside the worktree (%s)\n' "$top" >&2; return 1; }
  fi
  n="$(gh pr view --json number --jq .number 2>/dev/null)"
  [[ "$n" =~ ^[0-9]+$ ]] || { printf 'pr-edit: no PR for the current branch\n' >&2; return 1; }
  gh pr edit "$n" "$flag=$val"
}

# Model names such as opus, claude-sonnet-4-5 or opus[1m]; never a leading -, which claude would read as a flag.
_LANE_MODEL_RE='^[A-Za-z0-9][][A-Za-z0-9._-]*$'

_lane_check_rex() {
  [[ -n "${REX_SESSION:-}" ]] || { printf 'REX_SESSION is not set; run lane from a Rex terminal\n' >&2; return 1; }
  [[ -n "${REX_BLOCK:-}" ]] || { printf 'REX_BLOCK is not set; run lane from a Rex terminal\n' >&2; return 1; }
  [[ "$REX_SESSION" =~ ^[a-zA-Z0-9_:-]+$ ]] || { printf 'REX_SESSION contains invalid characters\n' >&2; return 1; }
  [[ "$REX_BLOCK" =~ ^[a-zA-Z0-9_:-]+$ ]] || { printf 'REX_BLOCK contains invalid characters\n' >&2; return 1; }
}

# Point the lane's Stop hook at the current foreman pane via a file the agent can't edit (#118).
# Written first, so a lane that breaks its .env.lane can't stop it; the .env.lane copy is display only.
_lane_set_coords() {
  local coordsfile coords
  coordsfile="$(_lane_coordsfile "$1")" || return 1
  coords="$(printf 'REX_SESSION_ID=%s\nFOREMAN_BLOCK=%s' "$REX_SESSION" "$REX_BLOCK")"
  # rm, then noclobber, so a planted symlink is never written through.
  [[ ! -L "${coordsfile%/*}" ]] && (umask 077; mkdir -p "${coordsfile%/*}") && chmod 700 "${coordsfile%/*}" &&
    rm -f "$coordsfile" && (umask 077; set -C; printf '%s\n' "$coords" > "$coordsfile") || return 1
  # -i.bak, not -i '': GNU sed reads '' as the script (#128).
  sed -i.bak '/^REX_SESSION_ID=/d;/^FOREMAN_BLOCK=/d' "$1/.env.lane" && rm -f "$1/.env.lane.bak" &&
    printf '%s\n' "$coords" >> "$1/.env.lane"
}

# The foreman's Rex session for this lane, from the trusted coords file.
_lane_coords_session() {
  grep -m1 '^REX_SESSION_ID=' "$(_lane_coordsfile "$1")" 2>/dev/null | cut -d= -f2-
}

_lane_coordsfile() {
  local git_dir
  git_dir="$(git -C "${1%/.worktrees/*}" rev-parse --absolute-git-dir)" || return 1
  printf '%s/lane-coords/%s\n' "$git_dir" "${1##*/}"
}

_lane_env() {
  grep "^$2=" "$1/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-
}

# The runner PID lives in the main checkout's git dir, outside the worktree: LANE_PID in
# .env.lane is agent-writable and only for display.
_lane_pidfile() {
  local git_dir
  git_dir="$(git -C "${1%/.worktrees/*}" rev-parse --absolute-git-dir)" || return 1
  printf '%s/lane-pids/%s\n' "$git_dir" "${1##*/}"
}

# PID of this lane's live background runner. A PID only counts when its command line is
# this lane's runner, so a reused PID is never taken for it.
_lane_bg_pid() {
  local dir="$1" pid
  pid="$(cat "$(_lane_pidfile "$dir")" 2>/dev/null)"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  [[ "$(ps -ww -o command= -p "$pid" 2>/dev/null)" == *_lane_bg_run*" $dir "* ]] || return 1
  printf '%s\n' "$pid"
}

# All descendants of a PID, so tool processes such as dev servers stop with the lane.
_lane_tree() {
  local c
  for c in $(pgrep -P "$1"); do printf '%s\n' "$c"; _lane_tree "$c"; done
}

# True while the runner's process group or any of the given PIDs is alive.
_lane_alive() {
  local p
  pgrep -g "$1" > /dev/null && return 0
  for p in "$@"; do kill -0 "$p" 2>/dev/null && return 0; done
  return 1
}

# Process group of a runner that died (kill -9, OOM) but left claude or a dev server behind.
# A runner that exits removes its pidfile, so one left behind may name a reused PID: the group
# only counts while some member, such as the orphaned claude, has its cwd in the lane.
_lane_orphan_group() {
  local dir="$1" pid
  pid="$(cat "$(_lane_pidfile "$dir")" 2>/dev/null)"
  [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 )) || return 1
  ! kill -0 "$pid" 2>/dev/null && pgrep -g "$pid" > /dev/null || return 1
  _lane_cwd_in "$dir" -g "$pid" || return 1
  printf '%s\n' "$pid"
}

# True when some process lsof selects (-g <pgid> or -p <pid>) has its cwd in the lane.
_lane_cwd_in() {
  lsof -a "$2" "$3" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' |
    awk -v d="$1" '$0 == d || index($0, d "/") == 1 { ok = 1 } END { exit !ok }'
}

# PIDs of a claude on this session the lane owns: in the dead runner's group or with its cwd in
# the lane (resumed by hand there). Only claude has the flag before the id: the runner and its
# watchdog (which outlives a killed runner) carry the bare id. LC_ALL=C: pgrep fails on non-UTF-8.
_lane_session_claude() {
  local dir="$1" sid="$2" pgid p
  pgid="$(_lane_orphan_group "$dir")"
  for p in $(LC_ALL=C pgrep -f -- "(--session-id|--resume)[ =]$sid"); do
    if [[ -n "$pgid" && "$(ps -o pgid= -p "$p" | tr -d ' ')" == "$pgid" ]] || _lane_cwd_in "$dir" -p "$p"; then
      printf '%s\n' "$p"
    fi
  done
}

# The runner or orphan group leader, its descendants and its group.
_lane_owned_pids() {
  local pid
  pid="$(_lane_bg_pid "$1")" || pid="$(_lane_orphan_group "$1")" || return 0
  printf '%s\n' "$pid"; _lane_tree "$pid"; pgrep -g "$pid"
}

# The runner leads its own process group (_lane_bg_launch). Kill by group and by tree,
# since a tool may start its own group: SIGTERM, wait 2 s, then SIGKILL with a fresh tree.
_lane_bg_stop() {
  local pid kids p i=0
  # First line is the runner or orphan group leader, the rest its tree and group.
  { read -r pid; kids="$(cat)"; } <<< "$(_lane_owned_pids "$1")"
  [[ -n "$pid" ]] || return 0
  # shellcheck disable=SC2086 # one PID per word
  kill -TERM -- "-$pid" "$pid" $kids 2>/dev/null
  # shellcheck disable=SC2086
  while (( i < 20 )) && _lane_alive "$pid" $kids; do sleep 0.1; i=$((i + 1)); done
  # Fresh: the runner may be gone by now, so also walk from the first snapshot.
  # shellcheck disable=SC2046,SC2086
  kill -KILL -- "-$pid" "$pid" $kids $(for p in "$pid" $kids; do _lane_tree "$p"; done) 2>/dev/null
  return 0
}

# running, dead (killed: no signal file from this run) or exited.
_lane_bg_state() {
  local dir="$1"
  _lane_bg_pid "$dir" > /dev/null && { echo running; return; }
  # The Stop hook writes one of these when a run ends; the agent's own .lane-signal proves nothing.
  if [[ -e "$dir/.lane-signal-sent" || -e "$dir/.lane-signal-undelivered" ]]; then
    echo exited
  else
    echo dead
  fi
}

# Detached runner: claude -p, then report an exit without a signal or with a denied tool.
_lane_bg_launch() {
  local issue="$1" dir="$2" model="$3" sid="$4" mode="$5" prompt="$6" self pid pidfile log="$2/.lane.log"
  # The length check first: a longer number overflows bash arithmetic.
  if ! { [[ "${LANE_TIMEOUT:-7200}" =~ ^[1-9][0-9]{0,5}$ ]] && (( ${LANE_TIMEOUT:-7200} <= 604800 )); }; then
    printf 'lane #%s: LANE_TIMEOUT must be whole seconds from 1 to 604800 (7 days), got %q\n' "$issue" "$LANE_TIMEOUT" >&2
    return 1
  fi
  # The agent can plant a FIFO (the runner's >> would block) or a symlink (it would append through it).
  if [[ -L "$log" || ( -e "$log" && ! -f "$log" ) ]]; then
    printf 'lane #%s: %s is not a regular file; remove it and retry\n' "$issue" "$log" >&2
    return 1
  fi
  pidfile="$(_lane_pidfile "$dir")" || return 1
  if [[ -L "$pidfile" || -L "${pidfile%/*}" ]]; then
    printf 'lane #%s: %s or its directory is a symlink; remove it and retry\n' "$issue" "$pidfile" >&2
    return 1
  fi
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lane.sh" || return 1
  # set -m: the runner leads its own process group, so _lane_bg_stop reaches every descendant.
  set -m
  # shellcheck disable=SC2016 # expanded by the inner bash
  nohup bash -c 'source "$1"; shift; _lane_bg_run "$@"' _ "$self" "$issue" "$dir" "$model" "$sid" "$mode" "$prompt" < /dev/null > /dev/null 2>&1 &
  pid=$!
  set +m
  # umask, not mkdir -m (SC2174); chmod still fixes an existing dir. rm, then noclobber, so a
  # symlink planted after the check is never written through.
  if ! { (umask 077; mkdir -p "${pidfile%/*}") && chmod 700 "${pidfile%/*}" && rm -f "$pidfile" && (set -C; printf '%s\n' "$pid" > "$pidfile") &&
    sed -i.bak '/^LANE_PID=/d' "$dir/.env.lane" && rm -f "$dir/.env.lane.bak" && printf 'LANE_PID=%s\n' "$pid" >> "$dir/.env.lane"; }; then
    # Nothing could stop a runner whose PID isn't recorded.
    kill -KILL -- "-$pid" 2>/dev/null
    rm -f "$pidfile"
    printf 'could not record the runner PID (LANE_PID) for %s; lane stopped\n' "$dir" >&2
    return 1
  fi
}

# Runner exit: kill what the run left in its group, then remove the pidfile if it is still ours.
_lane_bg_exit() {
  local pidfile="$1" p
  for p in $(pgrep -g $$); do [[ "$p" == "$$" ]] || kill -KILL "$p" 2>/dev/null; done
  [[ "$(cat "$pidfile" 2>/dev/null)" == "$$" ]] && rm -f "$pidfile"
}

_lane_bg_run() {
  local issue="$1" dir="$2" model="$3" sid="$4" mode="$5" prompt="$6" log start=0 denied msg pidfile i=0
  local timeout="${LANE_TIMEOUT:-7200}" started cpid wpid
  pidfile="$(_lane_pidfile "$dir")" || return 1
  # Wait for _lane_bg_launch to record this PID, so a fast exit can't leave a stale pidfile.
  until [[ "$(cat "$pidfile" 2>/dev/null)" == "$$" ]]; do
    (( i++ < 50 )) || return 1
    sleep 0.1
  done
  # shellcheck disable=SC2064 # expand now: the local is gone when the trap fires
  trap "_lane_bg_exit $(printf '%q' "$pidfile")" EXIT
  cd "$dir" || return 1
  log="$dir/.lane.log"
  # Again here: the agent can swap one in after _lane_bg_launch's check. This narrows the window,
  # it doesn't close it: a FIFO planted after this hangs the runner before claude starts, so no
  # Stop hook runs and no signal follows, and the lane shows running until done.
  [[ -L "$log" || ( -e "$log" && ! -f "$log" ) ]] && rm -f "$log"
  [[ -f "$log" ]] && start="$(wc -l < "$log")"
  rm -f .lane-signal-sent
  local id_flag=(--session-id "$sid")
  [[ "$mode" == resume ]] && id_flag=(--resume "$sid")
  # Explicit: a user-level defaultMode of bypassPermissions would skip the project allowlist.
  # LANE_RUNNER: the Stop hook leaves a turn without a signal to this runner's single message.
  # No terminal prompt may hang a headless run: git fails instead of asking, stdin is empty.
  # An ssh command the user set wins: GIT_SSH_COMMAND overrides GIT_SSH and core.sshCommand.
  local ssh=()
  [[ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}" ]] && [[ -z "$(git config core.sshCommand)" ]] &&
    ssh=(GIT_SSH_COMMAND="ssh -o BatchMode=yes")
  started=$SECONDS
  # The subshell holds the bot token and execs, so $! is claude and the runner never has GH_TOKEN.
  ( _lane_bot_export || exit 1; exec env LANE_RUNNER=1 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false "${ssh[@]}" \
    claude -p --permission-mode default "${id_flag[@]}" --model "$model" --output-format stream-json --verbose -- "$prompt" ) < /dev/null >> "$log" 2>&1 &
  cpid=$!
  # Watchdog: after LANE_TIMEOUT, TERM claude and its children, then KILL what is left (a process
  # stopped on a tty read ignores TERM). _lane_bg_exit reaps its leftover sleep with the group.
  # The PPID check: after a kill -9 of the runner, $cpid may name a reused PID.
  # shellcheck disable=SC2086 # one PID per word
  ( sleep "$timeout" && [[ "$(ps -o ppid= -p "$cpid" | tr -d ' ')" == "$$" ]] || exit
    kids="$(_lane_tree "$cpid")"; kill -TERM "$cpid" $kids; sleep 2; kill -KILL "$cpid" $kids ) > /dev/null 2>&1 &
  wpid=$!
  wait "$cpid"
  kill "$wpid" 2>/dev/null
  # A delivered signal ends the run, whatever the exit code.
  [[ -f .lane-signal-sent ]] && return 0
  # shortcut: whole-second clock, so a natural exit in the last second also reads as a timeout.
  if (( SECONDS - started >= timeout )); then
    msg="blocked: lane timed out (see .lane.log)"
  elif [[ -f .lane-signal ]]; then
    # The hook kept the lane's own signal because delivery failed: retry it rather than replace it.
    bash "$(dirname "${BASH_SOURCE[0]}")/hooks/lane-signal-notify.sh" < /dev/null
    return
  else
    # Only this run's result lines; tool output inside them is JSON-escaped, so an agent can't fake one.
    denied="$(tail -n +"$((start + 1))" "$log" |
      jq -R 'fromjson? | select(.type == "result") | (.permission_denials // []) | length' 2>/dev/null |
      awk '{ s += $1 } END { print s + 0 }')"
    msg="blocked: lane process exited (see .lane.log)"
    (( denied > 0 )) && msg="blocked: tool denied, see .lane.log"
  fi
  # rm, then noclobber, so a planted symlink is never written through. The Stop hook delivers it.
  rm -f .lane-signal
  (set -C; printf '%s\n' "$msg" > .lane-signal) 2>/dev/null || return 1
  bash "$(dirname "${BASH_SOURCE[0]}")/hooks/lane-signal-notify.sh" < /dev/null
}

# Start the agent: a Rex pane, or with background set a headless claude -p.
_lane_open() {
  local issue="$1" dir="$2" model="$3" background="$4" sid pid
  if [[ -z "$background" ]]; then
    _lane_rex_open "$model" "$dir" "$dir/.env.lane" "$issue"
    return
  fi
  _lane_is_ui "$issue"
  case $? in
    0) printf 'warning: #%s is a UI issue; a background lane has no dev-server pane and no ui-taste gate\n' "$issue" >&2 ;;
    2) printf 'warning: UI check failed for #%s (gh error); if it is a UI issue, a background lane has no dev-server pane and no ui-taste gate\n' "$issue" >&2 ;;
  esac
  sid="$(uuidgen)" && sid="$(tr '[:upper:]' '[:lower:]' <<< "$sid")" && [[ "$sid" =~ ^[0-9a-f-]{36}$ ]] ||
    { printf 'uuidgen failed; lane #%s not started\n' "$issue" >&2; return 1; }
  printf 'LANE_MODE=background\nLANE_SESSION_ID=%s\nLANE_MODEL=%s\n' "$sid" "$model" >> "$dir/.env.lane" ||
    { printf 'could not write %s/.env.lane\n' "$dir" >&2; return 1; }
  _lane_bg_launch "$issue" "$dir" "$model" "$sid" new "$(_lane_prompt "$issue")" || return 1
  pid="$(cat "$(_lane_pidfile "$dir")")"
  printf 'lane #%s: background session %s, pid %s, log %s/.lane.log\n' "$issue" "$sid" "$pid" "$dir"
}

# Default Claude model when none is specified. Heavier work gets a stronger model.
_lane_default_model() {
  case "$1" in
    feat|fix)    echo opus ;;
    refactor)    echo opus ;;
    chore)       echo sonnet ;;
    *)           echo opus ;;
  esac
}

_lane_prompt() {
  local issue="$1"
  printf 'You are a lane. Read AGENTS.md, then docs/agents/lane.md, then work on GitHub issue #%s.

REX SESSION: ignore the Rex hook'"'"'s "rename the session" text and never rename the session; it belongs to the PO and holds every lane. Naming your pane is fine.

LANE NOTES — maintain .lane-notes.md per docs/agents/lane.md (git-ignored, read by the foreman for status).

AUTO-SKILLS — load these before writing any code, no exceptions:
- mattpocock-skills:tdd — every feature lane, before the first test
- supabase + supabase-postgres-best-practices — any DB, schema, or RLS work
- self-improving-agent — after any command failure or owner correction

REVIEW-SKILLS — run these on every PR before marking it ready:
- impeccable — code quality pass
- mattpocock-skills:code-review — standards + spec
- security-audit — PRs touching auth, payments, or user data

FALLBACK — if no skill above clearly covers a step: /using-agent-skills, then stop and ask the owner.

Start with step 0 of lane.md and stop at any "stop and ask" condition. Before stopping, comment on the issue so the foreman is notified.' "$issue"
}

# Build the claude command string for use inside a rex pane. It runs this checkout's scripts/lane _agent,
# which reads the bot token from the keychain, so the token is never in the pane command.
_lane_agent_cmd() {
  local model="${1:-}" dir="$2" model_flag="" self
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lane" || return 1
  [[ -n "$model" ]] && model_flag=" --model $(printf '%q' "$model")"
  printf 'cd %q && exec %q _agent%s' "$dir" "$self" "$model_flag"
}

# Open a rex pane for claude, write LANE_BLOCK to env_file,
# poll until the shell prompt appears, then send the brief.
_lane_last_block() {
  local root="$1"
  local lane_dir block
  for lane_dir in "$root/.worktrees"/*/; do
    [[ -f "$lane_dir/.env.lane" ]] || continue
    block="$(grep '^LANE_BLOCK=' "$lane_dir/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-)" || continue
    [[ -n "$block" && "$block" =~ ^[a-zA-Z0-9_:-]+$ ]] || continue
    # Verify the block still exists in the session
    rex block read "$block" -s "$REX_SESSION" --lines 0 >/dev/null 2>&1 || continue
    printf '%s\n' "$block"
  done | tail -1
}

# Poll until claude's input prompt appears (30 s max, 1 s interval).
# claude: match the input box shape, a line holding only ❯ right under a ─ rule, because
# the folder-trust dialog also shows "❯ No, exit" (same check as foreman-handover verify_new).
_lane_wait_prompt() {
  local block_id="$1" dir="$2" issue="$3" i=0 capture
  while (( i < 30 )); do
    capture="$(rex capture -s "$REX_SESSION" -b "$block_id" 2>/dev/null)" || capture=""
    if [[ "$capture" == *"trust this folder"* ]]; then
      printf 'claude is showing the folder-trust dialog for %s; trust it once in pane %s, then rerun: lane %s\n' "$dir" "$block_id" "$issue" >&2
      return 1
    fi
    awk '/^─/ { rule = 1; next } rule && /^❯[[:space:]]*$/ { found = 1 } { rule = 0 } END { exit !found }' <<< "$capture" && return 0
    sleep 1
    i=$(( i + 1 ))
  done
  printf 'timed out waiting for prompt in block %s\n' "$block_id" >&2
  return 1
}

_lane_rex_open() {
  local model="$1" dir="$2" env_file="$3" issue="$4"
  local agent_cmd block_id

  agent_cmd="$(_lane_agent_cmd "$model" "$dir")" || return 1

  # Split from the last lane pane so lanes stack side-by-side instead of
  # subdividing the foreman pane into invisibly thin slivers.
  local root anchor
  root="$(_lane_root)" || return 1
  anchor="$(_lane_last_block "$root")"
  [[ -z "$anchor" ]] && anchor="$REX_BLOCK"

  local split_json
  split_json="$(rex split -s "$REX_SESSION" -b "$anchor" --split=right --json -- bash -c "$agent_cmd")" ||
    { printf 'rex split failed\n' >&2; return 1; }
  block_id="$(printf '%s\n' "$split_json" | jq -r '.block_ids[0]')" ||
    { printf 'could not parse block_ids from rex split output: %s\n' "$split_json" >&2; return 1; }
  [[ -n "$block_id" && "$block_id" != "null" ]] ||
    { printf 'rex split returned no block id; output: %s\n' "$split_json" >&2; return 1; }
  [[ "$block_id" =~ ^[a-zA-Z0-9_:-]+$ ]] ||
    { printf 'rex split returned invalid block_id: %s\n' "$block_id" >&2; return 1; }

  printf 'LANE_BLOCK=%s\n' "$block_id" >> "$env_file" ||
    { printf 'could not write LANE_BLOCK to %s\n' "$env_file" >&2; return 1; }

  _lane_wait_prompt "$block_id" "$dir" "$issue" || return 1

  # Send the brief via stdin so multi-line text is delivered as a single paste,
  # not as individual keystrokes (newlines would fire Enter prematurely).
  _lane_prompt "$issue" | rex send -s "$REX_SESSION" -b "$block_id" || return 1

  # Give the terminal time to render before checking for the expansion prompt.
  sleep 1
  local post_send
  post_send="$(rex capture -s "$REX_SESSION" -b "$block_id" 2>/dev/null)" || true
  if printf '%s\n' "$post_send" | grep -q 'paste again to expand'; then
    rex send-key -s "$REX_SESSION" -b "$block_id" enter || return 1
  fi

  rex send-key -s "$REX_SESSION" -b "$block_id" enter || return 1
  printf 'lane #%s: brief sent to block %s\n' "$issue" "$block_id"
}

lane() {
  local background="" arg args=()
  for arg in "$@"; do
    if [[ "$arg" == --background ]]; then background=1; else args+=("$arg"); fi
  done
  set -- "${args[@]}"
  local issue="${1:-}" slug="${2:-}" agent="${3:-claude}" model="${4:-}"
  [[ -z "$issue" ]] && { echo "usage: lane <issue> [slug] [claude] [model] [--background]" >&2; return 1; }
  case "$agent" in
    claude) ;;
    copilot | opencode) echo "Lanes are Claude-only; use scripts/advisor for Copilot" >&2; return 1 ;;
    *) echo "agent must be claude" >&2; return 1 ;;
  esac
  [[ -z "$model" || "$model" =~ $_LANE_MODEL_RE ]] || { printf 'invalid model name: %q\n' "$model" >&2; return 1; }

  _lane_check_rex || return 1
  [[ "$issue" =~ ^[0-9]+$ ]] || { printf 'issue must be a positive integer\n' >&2; return 1; }
  _lane_bot_check || return 1

  local root dir branch port
  root="$(_lane_root)" || { echo "not inside a git repo" >&2; return 1; }
  [[ "$root" == */.worktrees/* ]] && { echo "run lane from the main checkout, not a worktree" >&2; return 1; }
  dir="$(_lane_dir "$root" "$issue")"

  if [[ -n "$dir" ]]; then
    branch="$(git -C "$dir" branch --show-current)"
    if [[ -z "$model" ]]; then
      local existing_type
      existing_type="$(_lane_type "$issue")"
      model="$(_lane_default_model "$existing_type")"
    fi
    # Stop the previous agent (pane or background process) before starting a new one.
    _lane_bg_stop "$dir"
    if [[ -f "$dir/.env.lane" ]]; then
      local old_block old_session
      old_block="$(grep '^LANE_BLOCK=' "$dir/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-)" || true
      old_session="$(_lane_coords_session "$dir")" || true
      if [[ -n "$old_block" && "$old_block" =~ ^[a-zA-Z0-9_:-]+$ ]]; then
        rex block close "$old_block" -s "${old_session:-$REX_SESSION}" 2>/dev/null || true
      fi
      # Clear stale signal state from the previous session (.lane-signal-fallback: pre-#88 worktrees).
      rm -f "$dir/.lane-signal" "$dir/.lane-signal-sent" "$dir/.lane-signal-fallback" "$dir/.lane-signal-undelivered"
      # Update Rex coordinates so the Stop hook targets the current session.
      sed -i.bak '/^LANE_BLOCK=/d;/^LANE_MODE=/d;/^LANE_SESSION_ID=/d;/^LANE_MODEL=/d;/^LANE_PID=/d' "$dir/.env.lane" && rm -f "$dir/.env.lane.bak"
      _lane_set_coords "$dir" || { printf 'could not update Rex coordinates for %s\n' "$dir" >&2; return 1; }
      # Sync Claude Code hooks from main checkout so the worktree runs the latest version.
      [[ -d "$root/scripts/hooks" ]] && cp -f "$root"/scripts/hooks/*.sh "$dir/scripts/hooks/" 2>/dev/null
    fi
    printf 'lane #%s: %s on %s\n' "$issue" "$dir" "$branch"
    _lane_open "$issue" "$dir" "$model" "$background"
    return
  fi

  [[ -z "$slug" ]] && { echo "new lane needs a slug: lane $issue <slug>" >&2; return 1; }
  # At most LANE_MAX (default 5) lanes at once, pane and background alike (docs/agents/foreman.md).
  local open=() d max="${LANE_MAX:-5}"
  [[ "$max" =~ ^[1-9][0-9]*$ ]] || { printf 'LANE_MAX must be a positive integer\n' >&2; return 1; }
  for d in "$root/.worktrees"/[0-9]*-*/; do [[ -d "$d" ]] && open+=("$(basename "$d")"); done
  if (( ${#open[@]} >= max )); then
    printf 'refusing lane #%s: %s lanes are open (%s); finish one with scripts/lane done <issue> first\n' \
      "$issue" "${#open[@]}" "${open[*]}" >&2
    return 1
  fi
  local issue_type
  issue_type="$(_lane_type "$issue")"
  [[ -z "$model" ]] && model="$(_lane_default_model "$issue_type")"
  branch="$issue_type/$issue-$slug"
  dir="$root/.worktrees/$issue-$slug"
  _lane_base >/dev/null || return 1
  _lane_check_main || return 1
  local created_branch=""
  if ! git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    _lane_gh issue develop "$issue" --name "$branch" --base main || return 1
    created_branch=1
  fi
  if ! _lane_add_worktree "$root" "$dir" "$branch" "$issue"; then
    # Only remove what this call created; a pre-existing branch may hold someone's work.
    # The worktree goes too: the resume path trusts any existing dir and would skip
    # .env.lane, hooks and node_modules.
    if [[ -n "$created_branch" ]]; then
      if [[ -d "$dir" ]] && ! git worktree remove --force "$dir"; then
        echo "could not remove half-built worktree $dir; remove it manually" >&2
      fi
      git push -q origin --delete "$branch" ||
        echo "could not delete remote branch $branch; remove it manually" >&2
    fi
    return 1
  fi
  port="$(_lane_port "$issue")"
  printf 'lane #%s: %s on %s, port %s\n' "$issue" "$dir" "$branch" "$port"
  _lane_open "$issue" "$dir" "$model" "$background"
}

_lane_main_dir() {
  local issue="$1" root dir
  [[ "$issue" =~ ^[0-9]+$ ]] || { printf 'issue must be a positive integer\n' >&2; return 1; }
  root="$(_lane_root)" || { echo "not inside a git repo" >&2; return 1; }
  [[ "$root" == */.worktrees/* ]] && { echo "run this from the main checkout, not a worktree" >&2; return 1; }
  dir="$(_lane_dir "$root" "$issue")"
  [[ -n "$dir" ]] || { echo "no worktree for #$issue" >&2; return 1; }
  printf '%s\n' "$dir"
}

lane_reply() {
  local issue="${1:-}" answer="${2:-}" dir pid sid model lock
  [[ -n "$issue" && -n "$answer" ]] || { echo 'usage: scripts/lane reply <issue> "<answer>"' >&2; return 1; }
  dir="$(_lane_main_dir "$issue")" || return 1
  [[ "$(_lane_env "$dir" LANE_MODE)" == background ]] ||
    { printf 'lane #%s is not a background lane; answer it in its pane\n' "$issue" >&2; return 1; }
  _lane_check_rex || return 1
  _lane_bot_check || return 1
  # mkdir is atomic: one reply at a time from the running check until LANE_PID is written.
  lock="$dir/.lane-reply.lock"
  mkdir "$lock" 2>/dev/null ||
    { printf 'lane #%s: another reply is in progress; if none is, remove %s\n' "$issue" "$lock" >&2; return 1; }
  # shellcheck disable=SC2064 # expand now: the local is gone when the trap fires
  trap "rmdir $(printf '%q' "$lock") 2>/dev/null" EXIT
  if pid="$(_lane_bg_pid "$dir")"; then
    printf 'lane #%s is still running (pid %s); wait for its signal, see scripts/lane log %s\n' "$issue" "$pid" "$issue" >&2
    return 1
  fi
  sid="$(_lane_env "$dir" LANE_SESSION_ID)"
  [[ "$sid" =~ ^[0-9a-f-]{36}$ ]] || { printf 'lane #%s has no valid LANE_SESSION_ID in .env.lane\n' "$issue" >&2; return 1; }
  # A runner killed with -9 can leave claude running on this session; a second --resume would fork it.
  pid="$(_lane_session_claude "$dir" "$sid" | tr '\n' ' ')"
  if [[ -n "$pid" ]]; then
    printf 'lane #%s: an orphaned or hand-resumed claude still runs session %s (pid %s); stop it (kill %s) and retry\n' "$issue" "$sid" "${pid% }" "${pid% }" >&2
    return 1
  fi
  rm -f "$dir/.lane-signal" "$dir/.lane-signal-sent" "$dir/.lane-signal-undelivered"
  _lane_set_coords "$dir" || { printf 'could not update Rex coordinates in %s/.env.lane\n' "$dir" >&2; return 1; }
  model="$(_lane_env "$dir" LANE_MODEL)"
  [[ "$model" =~ $_LANE_MODEL_RE ]] || model="$(_lane_default_model "$(_lane_type "$issue")")"
  _lane_bg_launch "$issue" "$dir" "$model" "$sid" resume "$answer" || return 1
  printf 'lane #%s: resumed session %s, pid %s\n' "$issue" "$sid" "$(cat "$(_lane_pidfile "$dir")")"
}

lane_log() {
  local issue="${1:-}" lines="${2:-50}" dir
  [[ "$lines" =~ ^[0-9]+$ ]] || { echo "usage: scripts/lane log <issue> [lines]" >&2; return 1; }
  dir="$(_lane_main_dir "$issue")" || return 1
  # For the error message only; _lane_log_read enforces it on the open descriptor.
  [[ -f "$dir/.lane.log" && ! -L "$dir/.lane.log" ]] || { printf 'lane #%s has no regular .lane.log\n' "$issue" >&2; return 1; }
  # The agent can write .lane.log directly. Cap each line at 500 bytes and the output at 64 KB,
  # drop invalid UTF-8, then strip C0 (but tab and newline), DEL and C1 (U+0080-U+009F).
  _lane_log_read "$dir/.lane.log" "$lines" | LC_ALL=C cut -b 1-500 | head -c 65536 | iconv -c -f UTF-8 -t UTF-8 |
    LC_ALL=C tr -d '\000-\010\013-\037\177' | LC_ALL=C sed $'s/\xc2[\x80-\x9f]//g'
}

# tail -n of a regular file only. The agent can swap the file after lane_log's check, so open
# once and check the open descriptor: O_NONBLOCK so a FIFO can't block, O_NOFOLLOW so a symlink fails.
_lane_log_read() {
  # shellcheck disable=SC2016 # perl variables
  perl -MFcntl -e 'my $f; sysopen($f, $ARGV[0], O_RDONLY | O_NONBLOCK | O_NOFOLLOW) && -f $f or exit 1;
    open(STDIN, "<&", $f) or exit 1; exec "tail", "-n", $ARGV[1]' "$1" "$2"
}

# Create and populate the worktree for a lane whose remote branch already exists.
_lane_add_worktree() {
  local root="$1" dir="$2" branch="$3" issue="$4" port
  git fetch -q origin "$branch" || return 1
  git worktree add "$dir" "$branch" || return 1

  # Copy .env.local so the dev server has real credentials — it is gitignored and never
  # present in a fresh worktree. Warn but don't fail if it doesn't exist in the main checkout.
  if [ -f ".env.local" ]; then
    cp ".env.local" "$dir/.env.local"
  else
    echo "warning: no .env.local in main checkout — dev server in worktree will lack credentials" >&2
  fi

  # Branch created from origin/main tracks it; point at the lane's own remote branch.
  git -C "$dir" branch --set-upstream-to="origin/$branch" "$branch" >/dev/null ||
    { echo "could not set upstream of $branch to origin/$branch" >&2; return 1; }

  port="$(_lane_port "$issue")"
  cat >"$dir/.env.lane" <<EOF || { echo "could not write $dir/.env.lane" >&2; return 1; }
PORT=$port
PLAYWRIGHT_BASE_URL=http://127.0.0.1:$port
ISSUE=$issue
EOF
  _lane_set_coords "$dir" || { echo "could not write the Rex coordinates for $dir" >&2; return 1; }

  if [[ -d "$root/node_modules" ]]; then
    cp -c -R "$root/node_modules" "$dir/node_modules" 2>/dev/null ||
      cp -R "$root/node_modules" "$dir/node_modules" ||
      { echo "could not clone node_modules into $dir" >&2; return 1; }
  fi
  _lane_setup_hooks "$root" "$dir" || { echo "could not copy git hooks into $dir" >&2; return 1; }
}

lane_register() {
  local issue="${1:-}" block_id="${2:-}"
  [[ -z "$issue" || -z "$block_id" ]] && { echo "usage: lane_register <issue> <block_id>" >&2; return 1; }

  local root dir
  root="$(_lane_root)" || return 1
  [[ "$root" == */.worktrees/* ]] && { echo "run lane register from the main checkout" >&2; return 1; }
  dir="$(_lane_dir "$root" "$issue")"
  [[ -n "$dir" ]] || { echo "no worktree for #$issue" >&2; return 1; }
  [[ "$block_id" =~ ^[a-zA-Z0-9_:-]+$ ]] || { echo "invalid block_id: must contain only alphanumeric, -, :, _" >&2; return 1; }
  printf 'LANE_BLOCK=%s\n' "$block_id" >> "$dir/.env.lane"
}

lane_done() {
  local issue="${1:-}" force="${2:-}"
  [[ -z "$issue" ]] && { echo "usage: lane_done <issue> [--force]" >&2; return 1; }

  local root dir branch port cleanup_failed=0
  root="$(_lane_root)" || return 1
  [[ "$root" == */.worktrees/* ]] && { echo "run lane_done from the main checkout" >&2; return 1; }
  dir="$(_lane_dir "$root" "$issue")"
  [[ -n "$dir" ]] || { echo "no worktree for #$issue"; return 0; }
  branch="$(git -C "$dir" branch --show-current)"
  [[ -z "$branch" ]] && { printf 'worktree %s is detached; resolve manually\n' "$dir" >&2; return 1; }
  port="$(_lane_port "$issue")"

  local lane_block="" rex_session_id=""
  if [[ -f "$dir/.env.lane" ]]; then
    lane_block="$(grep '^LANE_BLOCK=' "$dir/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-)" || true
    rex_session_id="$(_lane_coords_session "$dir")" || true
  fi

  if [[ "$force" != "--force" ]]; then
    local state
    state="$(_lane_gh pr view "$branch" --json state --jq .state 2>/dev/null)"
    [[ "$state" != "MERGED" ]] && { echo "PR for $branch is '${state:-missing}', not MERGED. Use --force only after the owner agrees." >&2; return 1; }
    # .worktrees/ is excluded via .gitignore; lane-local files need explicit grep exclusion
    git -C "$dir" status --porcelain | grep -Evq '^.. \.(env\.lane|lane\.log|lane-signal(-sent|-undelivered|-fallback)?)$' &&
      { echo "$dir has uncommitted changes" >&2; return 1; }
    if git -C "$root" rev-parse --verify -q "origin/$branch" >/dev/null; then
      [[ -n "$(git -C "$root" log "origin/$branch..$branch" --oneline)" ]] && { echo "$dir has unpushed commits" >&2; return 1; }
    fi
  fi
  # Check the port before stopping the runner, so a refusal leaves the lane running.
  # The lane's own dev server doesn't count; it stops with the runner.
  if [[ "$force" != "--force" ]]; then
    local procs p
    procs="$(_lane_owned_pids "$dir")"
    for p in $(lsof -t -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null); do
      grep -qx "$p" <<< "$procs" || { echo "a process still listens on :$port" >&2; return 1; }
    done
  fi
  _lane_bg_stop "$dir"
  if [[ "$force" != "--force" ]] && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "a process still listens on :$port" >&2
    return 1
  fi

  # Close the lane pane before removing the worktree so .env.lane is still readable on retry.
  if [[ -n "$lane_block" ]]; then
    rex block close "$lane_block" -s "${rex_session_id:-${REX_SESSION:-}}" 2>/dev/null || true
  fi

  # Git's force option removes ignored build output such as .next and node_modules.
  if [[ -d "$dir" ]] && ! git worktree remove --force "$dir"; then
    echo "could not remove git worktree $dir" >&2
    cleanup_failed=1
  fi
  rm -f "$(_lane_pidfile "$dir")" "$(_lane_coordsfile "$dir")"
  if ! git worktree prune; then
    echo "could not prune git worktrees" >&2
    cleanup_failed=1
  fi
  if ! git branch -D "$branch"; then
    echo "could not delete branch $branch" >&2
    cleanup_failed=1
  fi
  [[ "$cleanup_failed" == 0 ]] || return 1
  echo "lane #$issue removed"
}

# MAIN column: "-" up to date, "BEHIND <n>", "CONFLICT" if a trial merge conflicts, "?" when it can't tell.
# Read-only: merge-tree writes loose objects but no ref, index or worktree; nothing fetches.
_lane_main_sync() {
  local root="$1" ref="refs/heads/$2" behind rc
  behind="$(git -C "$root" rev-list --count "$ref..refs/remotes/origin/main" 2>/dev/null)" || { echo "?"; return; }
  [[ "$behind" == 0 ]] && { echo "-"; return; }
  git -C "$root" merge-tree --write-tree refs/remotes/origin/main "$ref" > /dev/null 2>&1
  rc=$?
  # shortcut: one trial merge, not a per-commit replay; a rebase can still conflict on an intermediate commit.
  case "$rc" in
    0) echo "BEHIND $behind" ;;
    1) echo CONFLICT ;;
    *) echo "?" ;;
  esac
}

lane_status() {
  local root worktrees worktree branch pr_info pr_state ci_status signal mode
  root="$(_lane_root)" || { echo "not inside a git repo" >&2; return 1; }

  printf 'WORKTREE\tBRANCH\tPR\tCI\tSIGNAL\tMODE\tMAIN\n'
  worktrees="$(git worktree list --porcelain 2>/dev/null)" || return 1

  worktree="" branch=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      worktree\ *)
        worktree="${line#worktree }"
        branch=""
        ;;
      branch\ refs/heads/*)
        branch="${line#branch refs/heads/}"
        ;;
      "")
        if [[ "$worktree" == */.worktrees/* ]]; then
          # Written by scripts/hooks/lane-signal-notify.sh when the foreman pane wasn't reached.
          signal="-"
          # LEGACY: started by a lane.sh older than #118, so the hook still uses .env.lane coords.
          [[ -e "$(_lane_coordsfile "$worktree")" ]] || signal="LEGACY"
          [[ -f "$worktree/.lane-signal-undelivered" ]] && signal="UNDELIVERED"
          mode=pane
          [[ "$(_lane_env "$worktree" LANE_MODE)" == background ]] && mode="background:$(_lane_bg_state "$worktree")"
          if [[ -z "$branch" ]]; then
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$worktree" "detached" "-" "-" "$signal" "$mode" "?"
          else
            pr_info="$(_lane_gh pr view "$branch" --json state,statusCheckRollup 2>/dev/null)"
            if [[ -n "$pr_info" ]]; then
              pr_state="$(printf '%s\n' "$pr_info" | jq -r '.state // "none"')"
              ci_status="$(printf '%s\n' "$pr_info" | jq -r '
                [.statusCheckRollup[]? | .conclusion // .status] |
                if length == 0 then "none"
                elif all(. == "SUCCESS") then "pass"
                elif any(. == "FAILURE") then "fail"
                else "pending" end')"
            else
              pr_state="none"
              ci_status="-"
            fi
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$worktree" "$branch" "$pr_state" "$ci_status" "$signal" "$mode" "$(_lane_main_sync "$root" "$branch")"
          fi
        fi
        worktree="" branch=""
        ;;
    esac
  done < <(printf '%s\n\n' "$worktrees")
  local rc=$?

  # An open advisor has no worktree; show it so the foreman sees it (docs/agents/advisor.md).
  # lane.sh sourced from zsh only defines wrappers that run scripts/lane under bash, so BASH_SOURCE is set here.
  bash "$(dirname "${BASH_SOURCE[0]}")/advisor" list 2>/dev/null
  return "$rc"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  command="${1:-}"
  [[ $# -gt 0 ]] && shift
  case "$command" in
    status) lane_status "$@" ;;
    start)  lane "$@" ;;
    done)   lane_done "$@" ;;
    register) lane_register "$@" ;;
    reply)  lane_reply "$@" ;;
    log)    lane_log "$@" ;;
    token)  lane_token "$@" ;;
    *)
      printf 'usage: scripts/lane.sh {status|token [--check]|start <issue> <slug> [claude] [model] [--background]|reply <issue> <answer>|log <issue> [lines]|register <issue> <block_id>|done <issue> [--force]}\n' >&2
      exit 2
      ;;
  esac
fi
