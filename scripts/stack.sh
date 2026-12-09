#!/bin/bash
# ---------------------------------------------------------------------------
# stack.sh — run every service, frontend and asset server listed in spechub.conf
#
#   ./scripts/stack.sh start            # start everything, in group order (static → backend → frontend)
#   ./scripts/stack.sh start api web    # start only some services
#   ./scripts/stack.sh start backend    # groups: static | backend | frontend | all
#   ./scripts/stack.sh stop [names...]
#   ./scripts/stack.sh restart [names...]
#   ./scripts/stack.sh status
#   ./scripts/stack.sh logs [names...]  # tail -f
#   ./scripts/stack.sh install [names...]   # run each service's install command
#   ./scripts/stack.sh list
#   ./scripts/stack.sh service-for <repo-dir>   # service name(s) whose git root is <repo-dir>, one per line (used by dispatch.sh)
#   ./scripts/stack.sh is-running <name>        # prints the pid, exit 0, when the service is running
#   ./scripts/stack.sh repos                    # name|dir|kind|git-root|path-in-repo|git-root-under-REPOS_ROOT for every service
#   ./scripts/stack.sh root                     # the resolved REPOS_ROOT
#
#   -w, --worktree <branch>   run services from their git worktree for
#                             <branch> instead of the main checkout, e.g.
#                               ./scripts/stack.sh start -w feature/site-texts
#                             A service with no worktree for that branch falls
#                             back to its main checkout. A static server whose
#                             dir is inside a repo follows that repo's worktree
#                             (so it serves what the worktree's service writes).
#                             Same as STACK_WORKTREE=feature/site-texts.
#
# The service table lives in spechub.conf (name|dir|start|port|label|group|install). A service `dir`
# is either a git repo root or a directory inside one (monorepo): worktrees are always made of the
# git root, and the service runs from the same relative path inside the worktree.
# Ports: every service is started with PORT=<port + PORT_OFFSET> in its environment, and `{port}` in
# a start command is replaced by the same number. PORT_OFFSET (default 0) and any extra services
# belong in the gitignored spechub.local.conf, so several instances of the whole stack can run side
# by side on one machine, each from its own hub (scripts/instance.sh creates one).
# Processes run detached in their own process group; PIDs live in .run/ and
# output in .logs/. Nothing is installed or written outside those two dirs.
# Windows runs the same script from Git Bash: npm is told to run package.json scripts through
# this bash instead of cmd.exe (so `PORT=… cmd` and `${PORT:-3001}` work), ports are read with
# netstat instead of lsof, and stop kills the native process tree (npm → cmd.exe → node).
# ---------------------------------------------------------------------------
set -u
set -m   # each background job gets its own process group -> clean tree kill

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="$(cd "$SCRIPT_DIR/.." && pwd)"
CONF="$WORKSPACE/spechub.conf"
[ -f "$CONF" ] || { echo "spechub.conf not found in $WORKSPACE — run scripts/bootstrap.sh init <repos-root> first (or copy spechub.conf.example)." >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF"
# Per-instance overrides (PORT_OFFSET, REPOS_ROOT, extra SERVICES rows) — gitignored.
# shellcheck disable=SC1091
[ -f "$WORKSPACE/spechub.local.conf" ] && . "$WORKSPACE/spechub.local.conf"
ROOT="${REPOS_ROOT:-$WORKSPACE/..}"
case "$ROOT" in /*) ;; *) ROOT="$(cd "$WORKSPACE/$ROOT" && pwd)" || { echo "REPOS_ROOT not found: $WORKSPACE/$REPOS_ROOT" >&2; exit 1; } ;; esac
PORT_OFFSET="${PORT_OFFSET:-0}"
case "$PORT_OFFSET" in ''|*[!0-9]*) echo "PORT_OFFSET must be a non-negative integer (got '$PORT_OFFSET')" >&2; exit 1 ;; esac
# One process table per instance: run from a hub worktree (the staged program runner's
# <hub>-worktrees/program-<name>), the pids and logs are still the main checkout's, so every copy of this
# script sees — and stops — the same processes. HUB_COORD_DIR overrides the lookup.
coord_dir() {
  [ -n "${HUB_COORD_DIR:-}" ] && { (cd "$HUB_COORD_DIR" && pwd); return; }
  local common; common="$(cd "$WORKSPACE" && git rev-parse --git-common-dir 2>/dev/null)" || { echo "$WORKSPACE"; return; }
  case "$common" in /*) ;; *) common="$WORKSPACE/$common" ;; esac
  case "$(basename "$common")" in .git) (cd "$(dirname "$common")" && pwd) ;; *) echo "$WORKSPACE" ;; esac
}
COORD_DIR="$(coord_dir)"
RUN_DIR="$COORD_DIR/.run"
LOG_DIR="$COORD_DIR/.logs"
# Set by --worktree/-w or STACK_WORKTREE. Empty = use the main checkouts.
WORKTREE="${STACK_WORKTREE:-}"
mkdir -p "$RUN_DIR" "$LOG_DIR"

# Tool managers often live off PATH in a bare shell.
for p in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin" "$HOME/.cargo/bin" "$HOME/go/bin"; do
  case ":$PATH:" in *":$p:"*) ;; *) [ -d "$p" ] && PATH="$p:$PATH" ;; esac
done
export PATH
export BROWSER=none          # keep dev servers from opening browser tabs
export FORCE_COLOR=1

# --- platform ------------------------------------------------------------------
# Git Bash / MSYS on Windows. npm would hand package.json scripts to cmd.exe, where
# `PORT=… react-scripts start` and `${PORT:-3001}` are not syntax: npm's script-shell is set to
# this bash (macOS/Linux keep /bin/sh). lsof does not exist (netstat does), and the recorded pid
# is an MSYS bash whose native children outlive a signal — see port_pid and win_kill_tree.
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) WINDOWS=1 ;; *) WINDOWS=0 ;; esac
if [ "$WINDOWS" = 1 ]; then
  BASH_EXE="$(command -v bash)"; [ -f "$BASH_EXE.exe" ] && BASH_EXE="$BASH_EXE.exe"
  npm_config_script_shell="$(cygpath -w "$BASH_EXE")"; export npm_config_script_shell
fi

# --- registry (from spechub.conf) -----------------------------------------------
SERVICE_TABLE="$(printf '%s\n' "$SERVICES" | grep -v '^[[:space:]]*#' | grep '|')"
group_names() { printf '%s\n' "$SERVICE_TABLE" | awk -F'|' -v g="$1" '$6==g {print $1}' | tr '\n' ' '; }
STATIC_SERVICES="$(group_names static)"
BACKEND_SERVICES="$(group_names backend)"
FRONTEND_SERVICES="$(group_names frontend)"
START_ORDER="$STATIC_SERVICES $BACKEND_SERVICES $FRONTEND_SERVICES"   # also display order
ALL_SERVICES="$START_ORDER"
[ -n "$(echo "$ALL_SERVICES" | tr -d ' ')" ] || { echo "spechub.conf lists no services (group must be static, backend or frontend)." >&2; exit 1; }

C_RESET=$'\033[0m'; C_DIM=$'\033[2m'; C_RED=$'\033[31m'
C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_BOLD=$'\033[1m'

meta()  { printf '%s\n' "$SERVICE_TABLE" | grep "^$1|"; }
field() { meta "$1" | cut -d'|' -f"$2"; }
# Main checkout directory, ignoring any --worktree.
svc_base_dir() {
  local d; d="$(field "$1" 2)"; d="${d/#\~/$HOME}"
  case "$d" in /*) echo "$d" ;; *) echo "$ROOT/$d" ;; esac
}
# Git root of a service's main checkout (the service dir itself, or the monorepo that contains it).
svc_git_root() {
  local base; base="$(svc_base_dir "$1")"
  git -C "$base" rev-parse --show-toplevel 2>/dev/null || echo "$base"
}
# Path of the service inside its repo ("" when the service is the repo root).
svc_subpath() {
  local base root; base="$(cd "$(svc_base_dir "$1")" 2>/dev/null && pwd -P)" || { echo ""; return; }
  root="$(cd "$(svc_git_root "$1")" && pwd -P)"
  case "$base" in "$root") echo "" ;; "$root"/*) echo "${base#$root/}" ;; *) echo "" ;; esac
}
# Where a branch's worktree lives — matches scripts/dispatch.sh:
#   <repo-parent>/<repo-name>-worktrees/<branch with / replaced by ->[/<path-in-repo>]
svc_worktree_dir() {
  local root sub; root="$(svc_git_root "$1")"; sub="$(svc_subpath "$1")"
  printf '%s/%s-worktrees/%s%s\n' "$(dirname "$root")" "$(basename "$root")" \
    "$(printf '%s' "$WORKTREE" | tr '/' '-')" "${sub:+/$sub}"
}
# The directory a service actually runs from. Falls back to the main checkout
# when no worktree exists for that branch, so a partial feature still starts.
# Static servers follow too: their dir (e.g. a service's uploads/ or data/ folder) is where
# the repo's code service writes files, and a service running from a worktree writes into the
# worktree's copy. A static dir outside any git repo has no worktree path and stays put.
svc_dir() {
  local wt
  if [ -n "$WORKTREE" ]; then
    wt="$(svc_worktree_dir "$1")"
    if [ -d "$wt" ]; then echo "$wt"; return; fi
  fi
  svc_base_dir "$1"
}
on_worktree() { [ "$(svc_dir "$1")" != "$(svc_base_dir "$1")" ]; }
# Start command with {port} replaced by the effective port.
svc_cmd()     { local c p; c="$(field "$1" 3)"; p="$(svc_port "$1")"; printf '%s\n' "${c//\{port\}/$p}"; }
# Effective port: the spechub.conf port shifted by this instance's PORT_OFFSET.
svc_port()    { local p; p="$(field "$1" 4)"; case "$p" in ''|*[!0-9]*) echo "$p" ;; *) echo $((p + PORT_OFFSET)) ;; esac; }
svc_label()   { field "$1" 5; }
svc_group()   { field "$1" 6; }
svc_install() { field "$1" 7; }
svc_kind()    { [ "$(svc_group "$1")" = static ] && echo static || echo code; }
pid_file()  { echo "$RUN_DIR/$1.pid"; }
log_file()  { echo "$LOG_DIR/$1.log"; }
in_group()  { case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

die() { echo "${C_RED}$*${C_RESET}" >&2; exit 1; }

# expand groups / validate names; no args -> all
resolve() {
  if [ "$#" -eq 0 ]; then echo "$ALL_SERVICES"; return; fi
  local out="" a
  for a in "$@"; do
    case "$a" in
      all)                     out="$out $ALL_SERVICES" ;;
      backend|back|services)   out="$out $BACKEND_SERVICES" ;;
      frontend|front|fronts)   out="$out $FRONTEND_SERVICES" ;;
      static|assets|files)     out="$out $STATIC_SERVICES" ;;
      *)
        if [ -n "$(meta "$a")" ]; then out="$out $a"
        else die "Unknown service '$a'. Try: $ALL_SERVICES (or static|backend|frontend|all)"; fi ;;
    esac
  done
  echo "$out" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' '
}

running_pid() {           # echoes pid if the recorded process is alive
  local f; f="$(pid_file "$1")"
  [ -f "$f" ] || return 1
  local pid; pid="$(cat "$f" 2>/dev/null)"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || { rm -f "$f"; return 1; }
  echo "$pid"
}

# Pid listening on TCP port $1 (a Windows pid on Windows), or nothing.
port_pid() {
  if [ "$WINDOWS" = 1 ]; then
    netstat -ano 2>/dev/null | awk -v p="$1" '$1 == "TCP" && $4 == "LISTENING" && $2 ~ (":" p "$") {print $5; exit}'
  else
    lsof -ti "tcp:$1" -sTCP:LISTEN 2>/dev/null | head -1
  fi
}
# Windows: the pid file holds the MSYS pid of the bash that exec'd the start command; npm, cmd.exe
# and node run under it as native processes that a signal to the group never reaches. ps maps the
# MSYS pid to its Windows pid (the WINPID column), and taskkill /T takes the whole tree down.
win_pid() { ps -p "$1" 2>/dev/null | awk -v p="$1" '{for (i = 1; i <= NF; i++) if ($i == p) {print $(i + 3); exit}}'; }
win_kill_tree() {
  local w; w="$(win_pid "$1")"
  [ -z "$w" ] || taskkill //T //F //PID "$w" >/dev/null 2>&1   # `//`: Git Bash would turn /T into a path
  kill -KILL "$1" 2>/dev/null
  return 0
}

# Announce which services actually moved, and which silently fell back. Silence
# here would be the trap: you would test the main checkout believing otherwise.
worktree_banner() {
  [ -n "$WORKTREE" ] || return 0
  local n on="" off=""
  for n in $1; do
    if on_worktree "$n"; then on="$on $n"; else off="$off $n"; fi
  done
  if [ -n "$on" ]; then
    echo "  ${C_YELLOW}worktree${C_RESET} $WORKTREE ${C_DIM}→${C_RESET}${on}"
  else
    echo "  ${C_RED}✗${C_RESET} no worktree found for '$WORKTREE' on any selected service"
  fi
  [ -n "$off" ] && echo "  ${C_DIM}main checkout (no such worktree) →${off}${C_RESET}"
  return 0
}

# Dependency sanity check before starting: only what the install command implies.
deps_missing() {  # deps_missing <name> <dir> — prints a hint when deps are clearly absent
  local inst; inst="$(svc_install "$1")"
  case "$inst" in
    npm*|yarn*|pnpm*|npx*) [ -d "$2/node_modules" ] || echo "no node_modules" ;;
    pip*|poetry*|uv*)      [ -d "$2/.venv" ] || [ -d "$2/venv" ] || [ -n "${VIRTUAL_ENV:-}" ] || echo "no .venv (or active virtualenv)" ;;
    bundle*)               [ -d "$2/vendor" ] || command -v bundle >/dev/null 2>&1 || echo "bundler not installed" ;;
    composer*)             [ -d "$2/vendor" ] || echo "no vendor/" ;;
  esac
  return 0
}

start_one() {
  local name="$1" dir cmd port pid owner hint
  dir="$(svc_dir "$name")"; cmd="$(svc_cmd "$name")"; port="$(svc_port "$name")"

  if pid="$(running_pid "$name")"; then
    echo "  ${C_YELLOW}•${C_RESET} $name already running (pid $pid)"; return 0
  fi
  if [ ! -d "$dir" ]; then
    echo "  ${C_RED}✗${C_RESET} $name — path not found: $dir"; return 1
  fi
  hint="$(deps_missing "$name" "$dir")"
  if [ -n "$hint" ]; then
    echo "  ${C_RED}✗${C_RESET} $name — $hint; run: $0 install $name"; return 1
  fi
  owner="$(port_pid "$port")"
  if [ -n "$owner" ]; then
    echo "  ${C_RED}✗${C_RESET} $name — port $port already in use by pid $owner"; return 1
  fi

  : > "$(log_file "$name")"
  # shellcheck disable=SC2086  # $cmd is a trusted, space-separated command line
  ( cd "$dir" && export PORT="$port" && set -f && exec $cmd ) >>"$(log_file "$name")" 2>&1 </dev/null &
  pid=$!
  echo "$pid" > "$(pid_file "$name")"
  local wt_note=""
  on_worktree "$name" && wt_note=" · ${C_YELLOW}worktree $WORKTREE${C_RESET}${C_DIM}"
  echo "  ${C_GREEN}▸${C_RESET} $name  ${C_DIM}pid $pid · port $port$wt_note · $(log_file "$name")${C_RESET}"
}

stop_one() {
  local name="$1" pid port owner
  port="$(svc_port "$name")"
  if pid="$(running_pid "$name")"; then
    if [ "$WINDOWS" = 1 ]; then win_kill_tree "$pid"
    else kill -TERM "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null; fi
    local i=0
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.5; i=$((i+1)); done
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    fi
    rm -f "$(pid_file "$name")"
    echo "  ${C_GREEN}■${C_RESET} $name stopped"
  else
    owner="$(port_pid "$port")"
    if [ -n "$owner" ]; then
      echo "  ${C_YELLOW}•${C_RESET} $name not tracked, but port $port held by pid $owner — leaving it alone"
    else
      echo "  ${C_DIM}·${C_RESET} $name not running"
    fi
  fi
}

cmd_start() {
  local names phase n started_any=0
  names="$(resolve "$@")"
  echo "${C_BOLD}Starting${C_RESET}"
  offset_banner
  worktree_banner "$names"
  for phase in "$STATIC_SERVICES" "$BACKEND_SERVICES" "$FRONTEND_SERVICES"; do
    local phase_has=0
    for n in $names; do in_group "$n" "$phase" && phase_has=1; done
    [ "$phase_has" -eq 1 ] || continue
    [ "$started_any" -eq 1 ] && sleep 2   # let the previous tier come up first
    for n in $names; do in_group "$n" "$phase" && start_one "$n"; done
    started_any=1
  done
  echo
  echo "${C_DIM}A port opens once its service has compiled (NestJS, Next.js: 30–60 s; status shows 'starting' meanwhile).${C_RESET}"
  echo "${C_DIM}Follow with: $0 status · $0 logs${C_RESET}"
}

cmd_stop()    { echo "${C_BOLD}Stopping${C_RESET}"; local n; for n in $(resolve "$@"); do stop_one "$n"; done; }
cmd_restart() { cmd_stop "$@"; echo; cmd_start "$@"; }

offset_banner() { [ "$PORT_OFFSET" = 0 ] || echo "  ${C_YELLOW}instance${C_RESET} ports shifted by +$PORT_OFFSET ${C_DIM}(spechub.local.conf)${C_RESET}"; }

cmd_status() {
  offset_banner
  worktree_banner "$ALL_SERVICES"
  printf "%-24s %-42s %-6s %-9s %-8s %s\n" SERVICE NAME PORT STATE PID PORT-STATE
  local n pid state port listen up
  for n in $ALL_SERVICES; do
    port="$(svc_port "$n")"
    if [ -n "$(port_pid "$port")" ]; then up=1; listen="${C_GREEN}listening${C_RESET}"; else up=0; listen="${C_DIM}closed${C_RESET}"; fi
    if pid="$(running_pid "$n")"; then
      # Alive but not listening yet: 'starting' while the pid file is under two minutes old (compiling,
      # connecting); after that it is 'running' with a closed port — read the log.
      if [ "$up" = 1 ] || [ -z "$(find "$(pid_file "$n")" -mmin -2 2>/dev/null)" ]; then state="${C_GREEN}running${C_RESET}"; else state="${C_YELLOW}starting${C_RESET}"; fi
    else pid="-"; state="${C_DIM}stopped${C_RESET}"; fi
    printf "%-24s %-42s %-6s %-20s %-8s %s\n" "$n" "$(svc_label "$n")" "$port" "$state" "$pid" "$listen"
  done
}

cmd_logs() {
  local names files n; names="$(resolve "$@")"; files=""
  for n in $names; do [ -f "$(log_file "$n")" ] && files="$files $(log_file "$n")"; done
  [ -n "$files" ] || die "No logs yet — start something first."
  # shellcheck disable=SC2086
  tail -n 40 -f $files
}

cmd_install() {
  local n dir inst
  for n in $(resolve "$@"); do
    inst="$(svc_install "$n")"
    [ -n "$inst" ] && [ "$inst" != "-" ] || continue
    dir="$(svc_dir "$n")"
    [ -d "$dir" ] || { echo "${C_RED}✗${C_RESET} $n — missing $dir"; continue; }
    echo "${C_BOLD}$inst → $n${C_RESET} ($dir)"
    # shellcheck disable=SC2086
    ( cd "$dir" && set -f && $inst ) || echo "${C_RED}✗${C_RESET} $n install failed"
  done
}

cmd_list() {
  local n
  for n in $ALL_SERVICES; do
    local mark=""; on_worktree "$n" && mark="${C_YELLOW}[wt]${C_RESET} "
    printf "%-24s %-42s http://localhost:%-5s %s\n" "$n" "$(svc_label "$n")" "$(svc_port "$n")" "$mark${C_DIM}$(svc_dir "$n")${C_RESET}"
  done
}

# --- plumbing used by scripts/dispatch.sh --------------------------------------
cmd_service_for() {   # every code service whose git root is <dir> (one per line); exit 1 if none
  local want n found=0
  want="$(cd "$1" 2>/dev/null && pwd -P)" || exit 1
  for n in $ALL_SERVICES; do
    [ "$(svc_kind "$n")" = code ] || continue
    [ "$(cd "$(svc_git_root "$n")" 2>/dev/null && pwd -P)" = "$want" ] && { echo "$n"; found=1; }
  done
  [ "$found" = 1 ]
}
cmd_is_running() { [ -n "$(meta "$1")" ] || die "Unknown service '$1'"; running_pid "$1"; }   # prints the pid
# Git root relative to REPOS_ROOT when it lies inside it (the form prompts write as `Target repo`), else absolute.
svc_git_root_rel() {
  local g r; g="$(svc_git_root "$1")"; r="$(cd "$ROOT" && pwd -P)"; g="$(cd "$g" 2>/dev/null && pwd -P || echo "$g")"
  case "$g" in "$r"/*) echo "${g#$r/}" ;; *) echo "$g" ;; esac
}
cmd_repos() { local n; for n in $ALL_SERVICES; do printf '%s|%s|%s|%s|%s|%s\n' "$n" "$(svc_base_dir "$n")" "$(svc_kind "$n")" "$(svc_git_root "$n")" "$(svc_subpath "$n")" "$(svc_git_root_rel "$n")"; done; }
cmd_root() { echo "$ROOT"; }

usage() { sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'; }

# Pull -w/--worktree out of the arguments wherever it appears, so it composes
# with every subcommand and with service names.
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -w|--worktree)
      shift; [ "$#" -gt 0 ] || die "--worktree needs a branch name"
      WORKTREE="$1"; shift ;;
    --worktree=*) WORKTREE="${1#*=}"; shift ;;
    -w=*)         WORKTREE="${1#*=}"; shift ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

case "${1:-help}" in
  start)   shift; cmd_start "$@" ;;
  stop)    shift; cmd_stop "$@" ;;
  restart) shift; cmd_restart "$@" ;;
  status|ps) cmd_status ;;
  logs|tail) shift; cmd_logs "$@" ;;
  install) shift; cmd_install "$@" ;;
  list|ls) cmd_list ;;
  service-for) shift; cmd_service_for "${1:?repo dir}" ;;
  is-running)  shift; cmd_is_running "${1:?service name}" ;;
  repos)       cmd_repos ;;
  root)        cmd_root ;;
  help|-h|--help) usage ;;
  *) usage; exit 1 ;;
esac
