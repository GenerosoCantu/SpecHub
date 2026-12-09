#!/usr/bin/env bash
# scripts/program.sh — program runner (WORKFLOW.md → Programs → Program runner). Two modes.
#
# STAGED (the default path): builds a whole stage of a program — one, several or all of its features — with
# no person involved, each feature on top of the previous one, on a program branch; stops at the end of the
# stage (the checkpoint) for the person to verify, send feedback and approve. Nothing reaches the base branch
# until `promote`.
#
#   scripts/program.sh status   <program>                 the board: features, states, current stage, next command
#   scripts/program.sh number   <program>                 reserve a STATUS.md number for every feature of the breakdown not
#                                                         on the board yet (📋 Planned rows, one pushed commit, so the block
#                                                         is contiguous); idempotent. run and derive do it by themselves
#   scripts/program.sh archive  <program> [--dry-run]     every feature closed: move the program file and its features'
#                                                         archive folders into Features/Implemented/{first}-{last}-PROGRAM-{name}/
#                                                         (git mv). promote does it by itself when the last feature closes
#   scripts/program.sh run      <program> --all | <n>...  build a stage with no person (detached; ends at a checkpoint).
#                                                         No numbers: the first unfinished group of the program's
#                                                         **Stages:** line. --dry-run prints the plan, no side effects
#   scripts/program.sh feedback <program> [<n>] "<notes>" the person's feedback at a checkpoint → fixed by the sessions
#                                                         that built each feature, re-checked, merged again (detached)
#   scripts/program.sh approve  <program> <n>...          the person's verification of a stage (prompts → Verified);
#                                                         numbers mandatory
#   scripts/program.sh promote  <program> [--no-push]     merge the program branch into the base branch (repos) and the
#                                                         hub's main, close out every approved feature, merge back
#                                                         (the last promote — every feature closed — also archives the
#                                                         program and removes its worktrees and branches, local and origin)
#   scripts/program.sh discard  <program> [--delete] [--reason "<why>"] [--dry-run]
#                                                         throw away the un-promoted features: parked as Staled, locks
#                                                         released; branches kept as a record unless --delete
#
# LEGACY (one human gate per feature per step; kept until the staged path is proven, then removed):
#   scripts/program.sh derive    <program> [<n>...]       Step 1, headless (Advanced tier, parallel)
#   scripts/program.sh implement <program> [<n>...]       Step 2, headless — GATE 1: running it approves the feature files
#   scripts/program.sh close     <program> <n>... [--note "<deviations you accept>"]
#                                                         Step 4, headless — GATE 2: numbers are your verification
#
# <program> is a file name in Features/ with or without the PROGRAM- prefix and .md. <n> is the feature's
# number in the program's "Feature breakdown" table (or its kebab name).
#
# Where things live (staged):
#   program/<name>        a branch in every service repo the program touches AND in the hub, created from and
#                         refreshed against ORIGIN's base (repos: BASE_BRANCH; hub: HUB_BASE_BRANCH, default main),
#                         each in its own worktree <repo>-worktrees/program-<name> (the hub's:
#                         <hub>-worktrees/program-<name>), so every main checkout stays on its base
#   feature/<name>        one per prompt, branched from program/<name> after the previous feature merged into it
#   hub program branch    spec edits, feature files, prompts and the program's Decisions log; the hub sessions run
#                         in the hub worktree. STATUS.md numbers and LOCKS.md rows stay on the hub's main checkout
#                         (scripts/status.sh and scripts/lock.sh find it themselves)
#   .dispatch/program/<name>/   run state, the supervisor log, the checkpoint reports (gitignored)
#
# One `run`, per feature in breakdown order: refresh (origin base → program branch; a conflict goes to a
# resolver session, unresolved = hard stop) → design (Advanced; open questions decided and written to the
# program's Decisions log) → cascade (Standard; the implement-feature skill up to its gate) → build
# (dispatch.sh run, base = program branch) → agent check (dispatch.sh agent-check, PROGRAM_CHECK_ROUNDS fix
# rounds) → merge into the program branch (pushed; worktrees kept) → reconcile (Standard; close-loop program
# mode, specs only). Then the checkpoint: services from the program branch, a report, a desktop notification.
# Hard stops — the only things that end a stage early: a destructive data migration or anything pointing at
# production or a production database; anything that costs money; a spec lock held outside this program; a merge
# conflict nobody can resolve; a feature failing its agent check after the cap.
#
# The states are read from disk (feature files, prompts, branches), so a half-done program is picked up where
# it stopped: closed features count as approved and promoted; a skeleton feature file (written by the design
# session that imported the canvas) counts as "to design".
#
# Environment overrides (spechub.conf supplies AGENT_CLI, AGENT_BIN and MODEL_*; spechub.local.conf the logins):
#   PROGRAM_CHECK_ROUNDS      fix rounds an agent check may trigger per feature (default: 3)
#   PROGRAM_CHECK_UI          on | off — off skips the agent-login requirement (default: on)
#   PROGRAM_WAIT_SECS         how long a restarted service may take to answer HTTP before the check (default: 180)
#   AGENT_LOGINS              the agent logins (dev-only users; spechub.local.conf only): space-separated prefixes,
#                             each naming a <prefix>_EMAIL / <prefix>_PASSWORD pair, e.g. "AGENT_ADMIN AGENT_USER@web".
#                             A plain prefix is required by every stage with UI / API checks; <prefix>@svc1,svc2 only
#                             when a stage feature touches one of those spechub.conf services
#   AGENT_TEST_SCOPE          optional: the test account / tenant / workspace the agent's data belongs to
#                             Passed to the sessions as environment variables, masked in the runner's logs, never
#                             written into a prompt, a feature file or a report
#   HUB_BASE_BRANCH           the hub's shared branch (default: main)
#   PROGRAM_PARALLEL          legacy derive sessions running at once (default: 3)
#   PROGRAM_MAX_TURNS         cap on agent turns per hub session (default: 200; 0 = unlimited)
#   PROGRAM_PERMISSION_MODE   permission mode of the hub sessions (default: acceptEdits)
#   PROGRAM_ALLOWED_TOOLS     comma-separated pre-approved tools (see DEFAULT_ALLOWED_TOOLS)
#   PROGRAM_RUNS_DIR          where the session logs and run state go (default: <hub>/.dispatch/program, gitignored)
#
# Hub sessions need skills and forked subagents, so AGENT_CLI must be claude. SPECHUB_GUARD is removed from
# their environment: a workflow step never runs with the guard off. Run by a human from a terminal (or started
# detached by the implement-program skill), never from inside a workflow step; always from the hub's main
# checkout.
#
# Compatible with the macOS system bash (3.2).

set -euo pipefail

HUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONF="$HUB_DIR/spechub.conf"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"
# shellcheck disable=SC1091
. "$HUB_DIR/scripts/python.sh"
# shellcheck disable=SC1091
[ -f "$HUB_DIR/spechub.local.conf" ] && . "$HUB_DIR/spechub.local.conf"

FEATURES_DIR="$HUB_DIR/Features"
PROMPTS_DIR="$HUB_DIR/Prompts"
RUNS_DIR="${PROGRAM_RUNS_DIR:-$HUB_DIR/.dispatch/program}"
DISPATCH="$HUB_DIR/scripts/dispatch.sh"
LOCK="$HUB_DIR/scripts/lock.sh"
STACK="$HUB_DIR/scripts/stack.sh"
PARALLEL="${PROGRAM_PARALLEL:-3}"
MAX_TURNS="${PROGRAM_MAX_TURNS:-200}"
[ "$MAX_TURNS" = "0" ] && MAX_TURNS=""
PERMISSION_MODE="${PROGRAM_PERMISSION_MODE:-acceptEdits}"
AGENT_CLI="${AGENT_CLI:-claude}"
MODEL_STANDARD="${MODEL_STANDARD:-sonnet}"
MODEL_ADVANCED="${MODEL_ADVANCED:-opus}"
REPO_BASE="${BASE_BRANCH:-main}"
HUB_BASE="${HUB_BASE_BRANCH:-main}"
CHECK_ROUNDS="${PROGRAM_CHECK_ROUNDS:-3}"
case "$CHECK_ROUNDS" in ''|*[!0-9]*) CHECK_ROUNDS=3 ;; esac
CHECK_UI="${PROGRAM_CHECK_UI:-on}"
PUSH="${MERGE_PUSH:-1}"

# The agent logins reach the sessions through the environment; their values never reach a committed file.
# AGENT_LOGINS="AGENT_ADMIN AGENT_USER@web" — each prefix names a <prefix>_EMAIL / <prefix>_PASSWORD pair.
LOGIN_VARS="AGENT_TEST_SCOPE"
for _p in ${AGENT_LOGINS:-}; do LOGIN_VARS="$LOGIN_VARS ${_p%%@*}_EMAIL ${_p%%@*}_PASSWORD"; done
for _v in $LOGIN_VARS; do
  if eval "[ -n \"\${$_v:-}\" ]"; then eval "export $_v"; fi
done
export HUB_COORD_DIR="$HUB_DIR"

# Pre-approved tools of a headless hub session. Edits are covered by the permission mode; the guard hook
# (scripts/guard.sh) still refuses the contract files and the never-open files. No bare `git push`: the
# hub scripts push what must be pushed (status/lock claims, merges).
DEFAULT_ALLOWED_TOOLS="Read,Edit,Write,MultiEdit,Glob,Grep,LS,Skill,Agent,Task,\
Bash(scripts/*),Bash(./scripts/*),\
Bash(git status*),Bash(git diff*),Bash(git log*),Bash(git show*),Bash(git mv *),Bash(git add *),Bash(git rev-parse *),Bash(git -C *),\
Bash(ls *),Bash(cat *),Bash(head *),Bash(tail *),Bash(grep *),Bash(find *),Bash(wc *),Bash(sed *),Bash(awk *),Bash(diff *),\
Bash(mkdir *),Bash(mv *),Bash(cp *),Bash(date*),Bash(pwd),Bash(echo *),Bash(printf *),Bash(test *),Bash(for *),Bash(sort *),Bash(cut *),Bash(true)"
ALLOWED_TOOLS="${PROGRAM_ALLOWED_TOOLS:-$DEFAULT_ALLOWED_TOOLS}"
# A merge-conflict resolver edits the conflicted files and commits the merge — nothing else.
RESOLVER_TOOLS="Read,Edit,Write,Glob,Grep,LS,\
Bash(git status*),Bash(git diff*),Bash(git log*),Bash(git show*),Bash(git add *),Bash(git commit --no-edit*),Bash(git merge --abort),\
Bash(npm run build*),Bash(npx tsc *),Bash(ls *),Bash(cat *),Bash(head *),Bash(tail *),Bash(grep *),Bash(wc *),Bash(pwd)"

log()  { printf '[program] %s\n' "$*" >&2; }
die()  { printf '[program] ERROR: %s\n' "$*" >&2; exit 1; }
stamp(){ date '+%Y%m%d-%H%M%S'; }
today(){ date '+%Y-%m-%d'; }

find_agent() {  # same lookup as scripts/dispatch.sh
  local bin="${AGENT_BIN:-}"
  if [ -n "$bin" ]; then [ -x "$bin" ] || die "agent binary is not executable: $bin"; echo "$bin"; return; fi
  if command -v claude >/dev/null 2>&1; then command -v claude; return; fi
  local candidate
  candidate="$(ls -d "$HOME"/.vscode/extensions/anthropic.claude-code-*/resources/native-binary/claude 2>/dev/null | sort -V | tail -1 || true)"
  [ -n "$candidate" ] && [ -x "$candidate" ] && { echo "$candidate"; return; }
  die "claude CLI not found. Install it (npm i -g @anthropic-ai/claude-code) or set AGENT_BIN in spechub.conf."
}

resolve_program() {  # resolve_program <arg> → sets PROGRAM_FILE (absolute) and PROGRAM (PROGRAM-{name})
  local a="${1%.md}"; a="$(basename "$a")"
  case "$a" in PROGRAM-*) ;; *) a="PROGRAM-$a" ;; esac
  PROGRAM="$a"; PROGRAM_FILE="$FEATURES_DIR/$a.md"
  [ -f "$PROGRAM_FILE" ] || die "Program file not found: Features/$a.md (a program in Implemented/ or Staled/ is not runnable)"
  SLUG="${PROGRAM#PROGRAM-}"
  PBRANCH="program/$SLUG"
  HUB_WT="$(dirname "$HUB_DIR")/$(basename "$HUB_DIR")-worktrees/program-$SLUG"
  STATE_DIR="$RUNS_DIR/$SLUG"
  STATE="$STATE_DIR/state"
  # The board is read from the hub program branch once it exists: that is where the stage's feature files
  # and prompts are. Closed features are always read from the main checkout (they are archived there).
  READ_DIR="$HUB_DIR"
  [ -f "$HUB_WT/Features/$PROGRAM.md" ] && READ_DIR="$HUB_WT"
  # The program file as the run sees it (the Decisions log grows on the program branch).
  PFILE="$READ_DIR/Features/$PROGRAM.md"
  return 0
}

service_names() { "$STACK" repos 2>/dev/null | cut -d'|' -f1 | tr '\n' ',' ; }
repos_root() { "$STACK" root 2>/dev/null || echo "$HUB_DIR/.."; }
repo_of_service() { "$STACK" repos | awk -F'|' -v n="$1" '$1==n {print $4; exit}'; }

# plan — one line per feature of the breakdown:
#   n|name|services|deps|tier|state|detail|pstate|prompts
# services and deps are comma-separated; detail is the prompts with their status, or the unmet dependencies.
# state is the legacy board's; pstate the staged runner's (todo designed cascaded applied checked merged
# approved closed parked); prompts is "PROMPT-x:Status ..." in implementation order.
plan() {
  hub_python - "$READ_DIR" "$HUB_DIR" "$PFILE" "$(service_names)" "$(repos_root)" "${PBRANCH:-}" <<'PY'
import glob, os, re, subprocess, sys
hub, main, program, services, root, pbranch = sys.argv[1], sys.argv[2], sys.argv[3], \
    [s for s in sys.argv[4].split(',') if s], sys.argv[5], sys.argv[6]
text = open(program, encoding='utf-8').read()
m = re.search(r'^## Feature breakdown\s*$(.*?)(?=^## |\Z)', text, re.M | re.S)
if not m:
    sys.exit('no "## Feature breakdown" section in ' + program)

def service_ids(cell):
    """`acme-admin`, acme-admin, admin → the spechub.conf names (an exact name, else the one name ending in -<x>)."""
    out = []
    for part in re.split(r'[,;·]| and ', cell):
        part = part.strip().strip('`').strip()
        if not part:
            continue
        if part in services:
            hit = part
        else:
            ends = [s for s in services if s.endswith('-' + part)]
            hit = ends[0] if len(ends) == 1 else None
        if hit and hit not in out:
            out.append(hit)
    return out

rows = []
for line in m.group(1).splitlines():
    cells = [c.strip() for c in line.strip().strip('|').split('|')]
    if len(cells) < 5 or not re.fullmatch(r'\d+[a-z]?', cells[0]):
        continue
    name = re.search(r'(?:FEATURE|BUG)-([a-z0-9][a-z0-9-]*)', cells[1])
    if not name:
        sys.exit('breakdown row %s: no FEATURE-{name} in the "Feature file" cell' % cells[0])
    deps = []
    for part in re.split(r'[,;]', cells[3]):
        part = part.strip()
        r = re.fullmatch(r'(\d+)\s*[–—-]\s*(\d+)', part)
        if r:
            deps += [str(i) for i in range(int(r.group(1)), int(r.group(2)) + 1)]
        elif re.fullmatch(r'\d+[a-z]?', part):
            deps.append(part)
        elif part and part not in ('—', '-', '–', 'none'):
            sys.exit('breakdown row %s: cannot read "Depends on" entry "%s"' % (cells[0], part))
    tier = (cells[4].split() or ['Standard'])[0]
    rows.append({'n': cells[0], 'name': name.group(1), 'svcs': service_ids(cells[2]), 'deps': deps, 'tier': tier,
                 'kind': 'BUG' if 'BUG-' in cells[1] else 'FEATURE'})
if not rows:
    sys.exit('the Feature breakdown table of %s has no feature row' % program)
numbers = [r['n'] for r in rows]
for r in rows:
    for d in r['deps']:
        if d not in numbers:
            sys.exit('breakdown row %s depends on #%s, which is not in the table' % (r['n'], d))

PLACEHOLDER = re.compile(r'^(contracts not written yet|\(to be written)', re.I)

def section(t, title):
    s = re.search(r'^## ' + re.escape(title) + r'\s*$(.*?)(?=^## |\Z)', t, re.M | re.S)
    return s.group(1) if s else None

def open_decisions(t):
    s = section(t, 'Open design decisions')
    if s is None:
        return 0
    n = 0
    for line in s.splitlines():
        b = re.match(r'\s*(?:[-*]|\d+\.)\s+(.*)', line)
        if not b:
            continue
        item = b.group(1).strip().strip('*_ ')
        if re.match(r'(none|n/a|—|nothing|\(none)\b', item, re.I) or item.startswith('{') \
                or re.match(r'\[[xX]\]', item) or PLACEHOLDER.match(item):
            continue
        n += 1
    return n

def skeleton(t):
    """A skeleton feature file: written by the design session that imported the canvas (Design line, Design
    Map, scope), its contracts left to the feature's own Step 1 session — to be designed, not an open question."""
    if re.search(r'^\(to be written in this feature.s Step 1 session\)', t, re.M | re.I):
        return True
    s = section(t, 'Open design decisions') or ''
    return any(PLACEHOLDER.match(re.sub(r'^\s*(?:[-*]|\d+\.)\s+', '', l).strip())
               for l in s.splitlines() if l.strip())

def header(t, label):
    h = re.search(r'^> \*\*' + re.escape(label) + r':\*\*\s*(.*)$', t, re.M)
    return re.sub(r'<!--.*?-->', '', h.group(1)).replace('`', '').strip() if h else ''

def in_branch(repo, branch, target):
    if not (repo and branch and target):
        return False
    try:
        return subprocess.run(['git', '-C', repo, 'merge-base', '--is-ancestor', branch, target],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False

def prompts(name):
    found = []
    for s in services:
        p = os.path.join(hub, 'Prompts', 'PROMPT-%s-%s.md' % (s, name))
        if os.path.isfile(p):
            t = open(p, encoding='utf-8').read()
            st = (header(t, 'Status').split() or ['?'])[0]
            repo = header(t, 'Target repo')
            if repo and not os.path.isabs(repo):
                repo = os.path.join(root, repo)
            branch = (header(t, 'Branch').split() or [''])[0]
            pre = header(t, 'Prerequisites')
            found.append({'name': os.path.basename(p)[:-3], 'status': st, 'repo': repo, 'branch': branch, 'pre': pre})
    # implementation order: a prompt after the prompts of this feature its Prerequisites line names
    done, order = set(), []
    while len(order) < len(found):
        progress = False
        for f in found:
            if f['name'] in done:
                continue
            needs = [g['name'] for g in found if g['name'] != f['name'] and g['name'] in f['pre']]
            if all(x in done for x in needs):
                order.append(f); done.add(f['name']); progress = True
        if not progress:
            order += [f for f in found if f['name'] not in done]
            break
    return order

for r in rows:
    f = '%s-%s.md' % (r['kind'], r['name'])
    r['prompts'] = prompts(r['name'])
    ffile = os.path.join(hub, 'Features', f)
    if glob.glob(os.path.join(main, 'Features', 'Implemented', '**', f), recursive=True):
        r['state'] = r['pstate'] = 'closed'
    elif any(os.path.isfile(os.path.join(d, 'Features', s, f)) for d in (hub, main) for s in ('Staled', 'Superseded')):
        r['state'] = r['pstate'] = 'parked'
    elif r['prompts']:
        st = set(p['status'] for p in r['prompts'])
        r['state'] = 'cascaded' if 'Generated' in st else 'verified' if st == {'Verified'} else 'applied'
        if 'Generated' in st:
            r['pstate'] = 'cascaded'
        elif st <= {'Agent-verified', 'Verified'}:
            merged = all(in_branch(p['repo'], p['branch'], pbranch) for p in r['prompts'])
            r['pstate'] = ('approved' if st == {'Verified'} else 'merged') if merged else 'checked'
        else:
            r['pstate'] = 'applied'
    elif os.path.isfile(ffile):
        t = open(ffile, encoding='utf-8').read()
        r['open'] = open_decisions(t)
        r['skel'] = skeleton(t)
        r['state'] = 'skeleton' if r['skel'] else 'OPEN' if r['open'] else 'designed'
        r['pstate'] = 'designed' if r['state'] == 'designed' else 'todo'
    else:
        r['state'] = None
        r['pstate'] = 'todo'
closed = set(r['n'] for r in rows if r['state'] == 'closed')
for r in rows:
    unmet = [d for d in r['deps'] if d not in closed]
    if r['state'] is None:
        r['state'] = 'waiting' if unmet else 'ready'
    if r['prompts']:
        detail = ' '.join('%s:%s' % (p['name'], p['status']) for p in r['prompts'])
    elif r['state'] == 'skeleton':
        detail = 'skeleton feature file — contracts to be designed'
    elif r['state'] == 'OPEN':
        detail = '%d open design decision(s)' % r['open']
    elif r['state'] == 'waiting':
        detail = 'needs ' + ' '.join('#' + d for d in unmet)
    elif r['state'] == 'parked':
        detail = 'feature file is in Features/Staled or Superseded'
    else:
        detail = ''
    plist = ' '.join('%s:%s' % (p['name'], p['status']) for p in r['prompts'])
    print('|'.join([r['n'], r['name'], ','.join(r['svcs']), ','.join(r['deps']), r['tier'], r['state'], detail,
                    r['pstate'], plist]))
PY
}

field() { printf '%s\n' "$1" | cut -d'|' -f"$2"; }
row_of() {  # row_of <n-or-name> — the plan line of that feature
  local key="${1#\#}"; key="${key#FEATURE-}"
  printf '%s\n' "$PLAN" | awk -F'|' -v k="$key" '$1==k || $2==k' | head -1
}

json_field() {  # json_field <file> <key> — top-level string/number/bool of a claude -p JSON result
  hub_python - "$1" "$2" <<'PY' 2>/dev/null || true
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8'))
    if isinstance(d, list):
        d = [x for x in d if isinstance(x, dict) and x.get('type') == 'result'][-1]
    v = d.get(sys.argv[2], '')
    print(str(v).lower() if isinstance(v, bool) else v)
except Exception:
    pass
PY
}

# hub_session <kind> <feature> <model> <request-file> [<dir>] [<tools>] — one headless session in the hub (or
# in <dir>: the hub worktree, or a repo worktree for a conflict resolver). Writes <run>.json / <run>.err next
# to the request. Returns claude's exit code.
hub_session() {
  local kind="$1" feature="$2" model="$3" request="$4" dir="${5:-$HUB_DIR}" tools="${6:-$ALLOWED_TOOLS}"
  local base="${request%.request.md}" bin extra=()
  bin="$(find_agent)"
  [ -n "$MAX_TURNS" ] && extra+=(--max-turns "$MAX_TURNS")
  local preamble="You are a headless workflow session of the ${PROJECT_NAME:-project} spec hub (step: $kind, feature: $feature), started by scripts/program.sh. Follow AGENTS.md and the request exactly: one workflow step, this one feature, then stop. Nobody can answer a question during this session — when something blocks you, do what does not depend on it and put the blocker FIRST in your final report."
  if [ "$dir" != "$HUB_DIR" ]; then
    preamble="$preamble
Working directory: $dir — $( [ "$dir" = "${HUB_WT:-}" ] && echo "the hub worktree on branch $PBRANCH (the staged program runner). Edit files here only. STATUS.md and LOCKS.md are coordinated on the hub's main checkout by scripts/status.sh and scripts/lock.sh themselves — never edit them by hand. Do not commit or push: the runner commits each step" || echo "a worktree the runner gave you")."
  fi
  (
    cd "$dir"
    env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u SPECHUB_GUARD \
      "$bin" -p \
        --model "$model" \
        --permission-mode "$PERMISSION_MODE" \
        --allowedTools "$tools" \
        --append-system-prompt "$preamble" \
        --output-format json \
        "${extra[@]+"${extra[@]}"}" \
        < "$request" > "$base.json" 2> "$base.err"
  )
}

report_session() {  # report_session <base> <label> — print the outcome of one hub session
  local base="$1" label="$2" sid err
  sid="$(json_field "$base.json" session_id)"; err="$(json_field "$base.json" is_error)"
  printf '\n── %s ── session %s%s\n' "$label" "${sid:-(none)}" "$([ "$err" = "true" ] || [ -z "$sid" ] && echo '  ✖ ERROR')"
  if [ -n "$sid" ]; then json_field "$base.json" result | mask
  else printf '(no result — see %s.err)\n' "$base"; tail -5 "$base.err" 2>/dev/null || true; fi
  printf '   full output: %s.json%s\n' "$base" "${sid:+   continue it interactively: claude --resume $sid}"
}

session_ok() {  # session_ok <base> — the session returned a result without an error
  local sid err; sid="$(json_field "$1.json" session_id)"; err="$(json_field "$1.json" is_error)"
  [ -n "$sid" ] && [ "$err" != "true" ]
}
session_hard_stop() {  # session_hard_stop <base> — prints the HARD STOP line of the session's report, if any
  json_field "$1.json" result | grep -m1 -E '^[[:space:]*#>]*HARD STOP:' | sed -E 's/^[[:space:]*#>]*//' || true
}

new_request() {  # new_request <kind> <feature> — path of a fresh request file
  mkdir -p "$RUNS_DIR"
  printf '%s/%s-%s-%s.request.md\n' "$RUNS_DIR" "$(stamp)" "$1" "$2"
}

# mask — replace every agent-login secret value in the stream with ***
mask() {
  local v val vals=""
  for v in $LOGIN_VARS; do
    case "$v" in *PASSWORD*|*TOKEN*|*SECRET*) eval "val=\"\${$v:-}\""; [ -n "$val" ] && vals="$vals$val"$'\n' ;; esac
  done
  if [ -z "$vals" ]; then cat; return; fi
  MASK_VALUES="$vals" hub_python -c '
import os, sys
vals = [v for v in os.environ["MASK_VALUES"].split("\n") if v]
for line in sys.stdin:
    for v in vals:
        line = line.replace(v, "***")
    sys.stdout.write(line)'
}
mask_file() { [ -f "$1" ] || return 0; local t; t="$(mktemp)"; mask < "$1" > "$t" && cat "$t" > "$1"; rm -f "$t"; }

preflight() {
  [ "$AGENT_CLI" = "claude" ] || die "hub sessions need skills and forked subagents: AGENT_CLI must be claude (it is $AGENT_CLI)"
  [ -x "$DISPATCH" ] && [ -x "$LOCK" ] && [ -x "$STACK" ] || die "scripts/dispatch.sh, lock.sh and stack.sh must be executable"
  find_agent >/dev/null
}

# refresh_derived — rewrite the program's "**Features derived:**" line from the files on disk.
refresh_derived() {
  hub_python - "$PROGRAM_FILE" <<PY
import re, sys
rows = [l.split('|') for l in """$PLAN""".strip().splitlines()]
parts = ['\`FEATURE-%s\`%s' % (r[1], ' (closed)' if r[5] == 'closed' else '') for r in rows
         if r[5] not in ('ready', 'waiting', 'parked')]
line = '**Features derived:** ' + (', '.join(parts) if parts else 'none yet')
path = sys.argv[1]
text = open(path, encoding='utf-8').read()
new = re.sub(r'^\*\*Features derived:\*\*.*$', lambda _: line, text, count=1, flags=re.M)
if new != text:
    open(path, 'w', encoding='utf-8').write(new)
PY
}

# select_rows <default-state> <args...> — sets ROWS (newline-separated plan lines, breakdown order)
select_rows() {
  local want="$1"; shift
  ROWS=""
  if [ $# -eq 0 ]; then
    [ -n "$want" ] || die "name the feature numbers"
    ROWS="$(printf '%s\n' "$PLAN" | awk -F'|' -v s="$want" '$6==s')"
  else
    local a r keys=""
    for a in "$@"; do
      r="$(row_of "$a")"; [ -n "$r" ] || die "no feature '$a' in the breakdown of $PROGRAM"
      keys="$keys $(field "$r" 1)"
    done
    ROWS="$(printf '%s\n' "$PLAN" | awk -F'|' -v k="$keys " 'index(k, " " $1 " ")')"
  fi
}

# ---------------------------------------------------------------------------
# derive — Step 1, headless, parallel
# ---------------------------------------------------------------------------
derive_request() {  # derive_request <row> <file>
  local n name svcs deps tier
  n="$(field "$1" 1)"; name="$(field "$1" 2)"; svcs="$(field "$1" 3)"; deps="$(field "$1" 4)"; tier="$(field "$1" 5)"
  local step3="Write Features/FEATURE-$name.md from the template, with the line \`**Program:** $PROGRAM\` under its header."
  [ "$(field "$1" 6)" = skeleton ] && step3="Features/FEATURE-$name.md exists as a SKELETON (written by the design session that imported the canvas): keep its header, Design line, Design Map and \"Not built\" line exactly; write every section marked \"(to be written in this feature's Step 1 session)\" and replace the \"Contracts not written yet\" placeholder under Open design decisions."
  cat > "$2" <<EOF
Derive one feature file from a polished program — WORKFLOW.md Step 1, program variant, headless.

- Program: Features/$PROGRAM.md
- Feature: #$n — Features/FEATURE-$name.md (row $n of the program's "Feature breakdown")
- Services: ${svcs:-see the breakdown row}
- Depends on: ${deps:-nothing}$([ -n "$deps" ] && echo " — closed; their contracts are in the specs")
- Tier the breakdown expects for the implementation: $tier

Do, in this order:
1. The design intent is already posted by the runner (scripts/lock.sh intend $name ${svcs//,/ }). Run it again only to add a service or spec file the design discovers.
2. Read: WORKFLOW.md — the "Step 1" and "Programs" sections only; CONVENTIONS.md; STATUS.md; the program file; templates/FEATURE-TEMPLATE.md; and for each affected service the spec index, its 00-core.md and only the module file(s) this feature touches. Delegate any reading of a service repo to an Explore subagent that returns a summary.
3. $step3 Take the contracts from the program's architecture decisions and re-validate each one against the specs as they are today. Respect the size cap (8 KB enhancement / 15 KB new module).

Rules of a headless design:
- Nobody can answer a question. Whatever the program and the specs do not decide, every conflict between the program and today's specs, and every deviation from a program decision you believe is needed, becomes one bullet under "Open design decisions" with your recommended answer. Never decide it silently. An open decision stops the cascade until the product owner settles it — that is the intended outcome, not a failure.
- Do not edit the program file, a spec, STATUS.md or a template. Do not start Step 2.
- Other features of this program are being designed in parallel sessions: touch no feature file but this one.

End with a report under 25 lines: the file and its size, the spec / module files the cascade will edit, the open design decisions (or "none"), and anything in the program that no longer matches the specs.
EOF
}

cmd_derive() {
  local force=0 dry=0 args=() a
  for a in "$@"; do case "$a" in --force) force=1 ;; --dry-run) dry=1 ;; *) args+=("$a") ;; esac; done
  grep -q '^\*\*Status:\*\*[[:space:]]*Polished' "$PROGRAM_FILE" \
    || die "$PROGRAM is not Polished — settle its Open decisions with the product owner first (WORKFLOW.md → Programs)"
  select_rows ready "${args[@]+"${args[@]}"}"
  [ "${#args[@]}" -gt 0 ] || ROWS="$(printf '%s\n' "$PLAN" | awk -F'|' '$6=="ready" || $6=="skeleton"')"
  [ -n "$ROWS" ] || { log "Nothing to derive: no feature is ready (scripts/program.sh status $PROGRAM)."; return 0; }
  local row n name state
  while IFS= read -r row; do
    n="$(field "$row" 1)"; state="$(field "$row" 6)"
    case "$state" in
      ready|skeleton) ;;
      waiting) [ "$force" = "1" ] || die "#$n $(field "$row" 7): its contracts are not in the specs yet (--force to design it anyway)" ;;
      *) die "#$n is already $state — a feature file is written once; edit it or resume its design session" ;;
    esac
  done <<EOF
$ROWS
EOF
  [ "$dry" = 1 ] || reserve_numbers >/dev/null || die "could not reserve the STATUS.md numbers of $PROGRAM (above)"
  log "Deriving on $MODEL_ADVANCED (Advanced), $PARALLEL at a time:"
  printf '%s\n' "$ROWS" | while IFS='|' read -r n name _; do log "  #$n FEATURE-$name"; done
  local bases="" req pids="" count=0
  while IFS= read -r row; do
    n="$(field "$row" 1)"; name="$(field "$row" 2)"
    req="$(new_request derive "$name")"; derive_request "$row" "$req"
    if [ "$dry" = "1" ]; then printf '\n── #%s request ──\n' "$n"; cat "$req"; rm -f "$req"; continue; fi
    # The intent is posted here, one feature after the other: parallel sessions must not race on LOCKS.md.
    # shellcheck disable=SC2046
    "$LOCK" intend "$name" $(field "$row" 3 | tr ',' ' ') --note "$PROGRAM #$n" || log "WARNING: could not post the intent of $name — the session will try again"
    hub_session derive "$name" "$MODEL_ADVANCED" "$req" &
    pids="$pids $!"; bases="$bases ${req%.request.md}|#$n-FEATURE-$name"
    count=$((count + 1))
    if [ $((count % PARALLEL)) -eq 0 ]; then
      # shellcheck disable=SC2086
      wait $pids || true; pids=""
    fi
  done <<EOF
$ROWS
EOF
  [ "$dry" = "1" ] && { log "Dry run — nothing was started."; return 0; }
  # shellcheck disable=SC2086
  [ -n "$pids" ] && { wait $pids || true; }
  local b
  for b in $bases; do report_session "${b%%|*}" "${b##*|}"; done
  PLAN="$(plan)"; refresh_derived
  printf '\n'; cmd_status
  printf '\nGATE 1 — read each new feature file before the next command: running `implement` approves it.\n'
}

# ---------------------------------------------------------------------------
# implement — Step 2: cascade + prompts per feature (serial), then one dispatch for all (parallel)
# ---------------------------------------------------------------------------
cmd_implement() {
  local dry=0 args=() a
  for a in "$@"; do case "$a" in --dry-run) dry=1 ;; *) args+=("$a") ;; esac; done
  select_rows designed "${args[@]+"${args[@]}"}"
  [ -n "$ROWS" ] || { log "Nothing to implement: no feature is designed with its decisions closed (scripts/program.sh status $PROGRAM)."; return 0; }
  local row n name state req
  while IFS= read -r row; do
    n="$(field "$row" 1)"; state="$(field "$row" 6)"
    case "$state" in
      designed|cascaded) ;;
      OPEN) die "#$n has $(field "$row" 7) — settle them in Features/FEATURE-$(field "$row" 2).md first" ;;
      skeleton) die "#$n is a skeleton feature file — derive it first (scripts/program.sh derive $PROGRAM $n)" ;;
      *) die "#$n is $state — implement takes a designed feature" ;;
    esac
  done <<EOF
$ROWS
EOF
  log "Cascading on $MODEL_STANDARD (Standard), one feature after the other:"
  printf '%s\n' "$ROWS" | while IFS='|' read -r n name _; do log "  #$n FEATURE-$name"; done
  while IFS= read -r row; do
    n="$(field "$row" 1)"; name="$(field "$row" 2)"
    req="$(new_request implement "$name")"
    cat > "$req" <<EOF
Use the \`implement-feature\` skill for Features/FEATURE-$name.md (feature #$n of $PROGRAM).

The user asks for a checkpoint after the prompts and before the dispatch: do §1 to §6 of the skill — preconditions, cascade (2a), prompts (2b), mechanical gate — and stop there. Do NOT invoke the \`dispatch-prompts\` skill and do not run \`scripts/dispatch.sh run\`: the program runner dispatches the prompts of every feature of this batch together, after the last cascade.

The user approved this feature file by starting this run. You cannot ask a question: when a precondition fails (an open design decision, a spec file held by another feature, a gate ✖ you cannot fix in the spec), stop and put the blocker first in the report.

Report as §8 asks, without the dispatch part (under 40 lines).
EOF
    if [ "$dry" = "1" ]; then printf '\n── #%s request ──\n' "$n"; cat "$req"; rm -f "$req"; continue; fi
    log "▶ #$n FEATURE-$name — cascade + prompts"
    hub_session implement "$name" "$MODEL_STANDARD" "$req" || true
    report_session "${req%.request.md}" "#$n FEATURE-$name"
  done <<EOF
$ROWS
EOF
  [ "$dry" = "1" ] && { log "Dry run — nothing was started."; return 0; }

  PLAN="$(plan)"
  local prompts="" svcs="" p blocked=""
  while IFS= read -r row; do
    n="$(field "$row" 1)"; row="$(row_of "$n")"
    if [ "$(field "$row" 6)" != "cascaded" ]; then blocked="$blocked #$n"; continue; fi
    for p in $(field "$row" 7); do
      [ "${p##*:}" = "Generated" ] || continue
      prompts="$prompts ${p%%:*}"
      svcs="$svcs$(grep -m1 '^> \*\*Service:\*\*' "$PROMPTS_DIR/${p%%:*}.md" | sed 's/.*:\*\*[[:space:]]*//; s/`//g' | awk '{print $1}')
"
    done
  done <<EOF
$ROWS
EOF
  [ -n "$blocked" ] && log "NOT cascaded (see the reports above):$blocked — fix the blocker and run implement for them again"
  [ -n "$prompts" ] || die "No prompt was generated — nothing to dispatch."
  # Two features on one service cannot both be served on its port: skip the restart and let the human pick.
  local serve_flag=""
  [ -n "$(printf '%s' "$svcs" | sort | uniq -d)" ] && serve_flag="--no-serve"
  log "Dispatching:$prompts ${serve_flag:+(no service restart: several prompts share a service)}"
  local rc=0
  # shellcheck disable=SC2086
  "$DISPATCH" run $prompts --wait $serve_flag || rc=$?
  PLAN="$(plan)"
  printf '\n'; cmd_status
  printf '\nGATE 2 — verify each feature in dependency order. '
  [ -n "$serve_flag" ] && printf 'Put the one you are testing on its worktree first: scripts/dispatch.sh serve <its prompts>. '
  printf 'Rejected → scripts/dispatch.sh verify <prompt> --fail "<why>" and resume. Accepted → scripts/program.sh close %s <n>...\n' "$PROGRAM"
  return "$rc"
}

# ---------------------------------------------------------------------------
# close — Step 4, headless, serial, in breakdown order
# ---------------------------------------------------------------------------
cmd_close() {
  local dry=0 note="" args=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1 ;;
      --note) shift; note="${1:-}" ;;
      --all) die "close takes feature numbers: naming them is your statement that you verified them" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  [ "${#args[@]}" -gt 0 ] || die "close takes feature numbers: naming them is your statement that you verified them"
  select_rows "" "${args[@]}"
  local row n name state req list
  while IFS= read -r row; do
    n="$(field "$row" 1)"; state="$(field "$row" 6)"
    case "$state" in applied|verified) ;; *) die "#$n is $state — only a feature whose prompts are all Applied can be closed" ;; esac
  done <<EOF
$ROWS
EOF
  while IFS= read -r row; do
    n="$(field "$row" 1)"; name="$(field "$row" 2)"
    list="$(field "$row" 7 | tr ' ' '\n' | sed 's/:.*//' | tr '\n' ' ')"
    req="$(new_request close "$name")"
    cat > "$req" <<EOF
Use the \`close-loop\` skill with this request from the user:

"Close the loop for FEATURE-$name (feature #$n of $PROGRAM). I verified every prompt of this feature: $list. Deviations I already know of and accept: ${note:-none}."

That statement was made by the user on the command line (scripts/program.sh close); it covers exactly the prompts named and nothing else.
EOF
    if [ "$dry" = "1" ]; then printf '\n── #%s request ──\n' "$n"; cat "$req"; rm -f "$req"; continue; fi
    log "▶ #$n FEATURE-$name — close-out on $MODEL_STANDARD (Standard)"
    hub_session close "$name" "$MODEL_STANDARD" "$req" || true
    report_session "${req%.request.md}" "#$n FEATURE-$name"
    PLAN="$(plan)"
    [ "$(field "$(row_of "$n")" 6)" = "closed" ] \
      || die "#$n was NOT closed (see the report above). Stopped: the features after it were not touched."
  done <<EOF
$ROWS
EOF
  [ "$dry" = "1" ] && { log "Dry run — nothing was started."; return 0; }
  refresh_derived
  printf '\n'; cmd_status
  printf '\nThe close-out is in the working tree: review and commit the hub (spec, STATUS.md, LOCKS.md, archive) before the next step.\n'
}

# ===========================================================================
# STAGED RUNNER
# ===========================================================================

# Run state: .dispatch/program/<name>/state, one key=value per line (gitignored, per instance).
sget() { [ -f "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | tail -1 || true; }
sset() {
  mkdir -p "$STATE_DIR"; touch "$STATE"
  local t; t="$(mktemp)"
  grep -v "^$1=" "$STATE" > "$t" || true
  printf '%s=%s\n' "$1" "$2" >> "$t"
  cat "$t" > "$STATE"; rm -f "$t"
}
sdel() { [ -f "$STATE" ] || return 0; local t; t="$(mktemp)"; grep -v "^$1=" "$STATE" > "$t" || true; cat "$t" > "$STATE"; rm -f "$t"; }

supervisor_pid() {  # the pid of a live supervisor (run / feedback) of this program, or nothing
  local pid; pid="$(cat "$STATE_DIR/supervisor.pid" 2>/dev/null || true)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && echo "$pid"
  return 0
}

# pstate <n> — the staged state of a feature; `merged` becomes `built` once its specs were reconciled.
pstate() {
  local r ps; r="$(row_of "$1")"; ps="$(field "$r" 8)"
  [ "$ps" = merged ] && [ "$(sget "f$1.reconciled")" = 1 ] && ps=built
  echo "$ps"
}
prompts_of() { field "$(row_of "$1")" 9 | tr ' ' '\n' | sed 's/:.*//' | { grep . || true; } | tr '\n' ' '; }

hashes() { local x out=""; for x in $1; do out="$out #$x"; done; printf '%s' "${out# }"; }

state_label() {
  case "$1" in
    closed)    echo "approved + promoted (closed)" ;;
    approved)  echo "approved — promote when you choose" ;;
    built)     echo "built — at the checkpoint" ;;
    merged)    echo "in the program branch — reconcile next" ;;
    checked)   echo "agent-verified — merge next" ;;
    applied)   echo "applied — agent check next" ;;
    cascaded)  echo "cascaded — build next" ;;
    designed)  echo "designed — cascade next" ;;
    todo)      echo "to design" ;;
    parked)    echo "parked (Staled/Superseded)" ;;
    *)         echo "$1" ;;
  esac
}

program_services() { printf '%s\n' "$PLAN" | cut -d'|' -f3 | tr ',' '\n' | { grep . || true; } | sort -u | tr '\n' ' '; }
feature_repos() {  # feature_repos <n> — the git roots of the feature's services, one per line, unique
  local s; for s in $(field "$(row_of "$1")" 3 | tr ',' ' '); do repo_of_service "$s"; done | { grep . || true; } | sort -u
}
section_of() {  # section_of <file> <heading> — the body of "## <heading>"
  awk -v h="## $2" '$0==h {f=1; next} f && /^## / {exit} f' "$1"
}
stages_line() { grep -m1 '^\*\*Stages:\*\*' "$PFILE" 2>/dev/null | sed 's/^\*\*Stages:\*\*[[:space:]]*//; s/<!--.*-->//' || true; }

notify() {
  local msg="$1"
  if command -v osascript >/dev/null 2>&1; then osascript -e "display notification \"${msg//\"/\'}\" with title \"SpecHub — $PROGRAM\"" >/dev/null 2>&1 || true
  elif command -v notify-send >/dev/null 2>&1; then notify-send "SpecHub — $PROGRAM" "$msg" >/dev/null 2>&1 || true
  else printf '\a' >&2; fi
}

launch_detached() {  # launch_detached <log-file> -- <cmd> [args...] — own process group, survives the caller
  local logf="$1"; shift; [ "${1:-}" = "--" ] && shift
  local pidf; pidf="$(mktemp)"
  ( set -m; nohup "$@" </dev/null >>"$logf" 2>&1 & echo $! > "$pidf" )
  cat "$pidf"; rm -f "$pidf"
}

hub_main_check() {  # the runner always starts from the hub's main checkout, on its main branch
  local common; common="$(cd "$HUB_DIR" && git rev-parse --git-common-dir 2>/dev/null || true)"
  [ "$common" = ".git" ] || [ "$common" = "$HUB_DIR/.git" ] || die "run scripts/program.sh from the hub's main checkout, not from a worktree"
  local b; b="$(git -C "$HUB_DIR" branch --show-current)"
  [ "$b" = "$HUB_BASE" ] || die "the hub's main checkout is on '$b' — it must stay on '$HUB_BASE' (program work lives in $HUB_WT)"
}

# ---------------------------------------------------------------------------
# Branches
# ---------------------------------------------------------------------------

# ensure_hub_branch — the hub program branch and its worktree, refreshed against origin/main. The worktree
# gets this checkout's spechub.local.conf, with REPOS_ROOT pinned (the relative default would resolve
# against the worktree's folder, not the hub's).
ensure_hub_branch() {
  local rc=0 wt
  # A step interrupted before its commit (a killed run) leaves its work in the worktree: keep it on the branch.
  if [ -d "$HUB_WT" ] && [ -n "$(git -C "$HUB_WT" status --porcelain)" ]; then
    log "the hub worktree has uncommitted work of an interrupted step — committing it"
    hub_commit "program $SLUG: work of an interrupted step"
  fi
  wt="$(DISPATCH_COPY_FILES="spechub.local.conf" DISPATCH_DEPS=none "$DISPATCH" pbranch "$HUB_DIR" "$PBRANCH" --base "$HUB_BASE" --keep-conflict)" || rc=$?
  [ "$wt" = "$HUB_WT" ] || [ -z "$wt" ] || log "WARNING: hub worktree at $wt (expected $HUB_WT)"
  if [ "$rc" = 3 ]; then resolve_conflict "$HUB_WT" "the hub (origin/$HUB_BASE into $PBRANCH)" || return 1
  elif [ "$rc" != 0 ]; then hard_stop "could not create or refresh the hub program branch $PBRANCH"; fi
  local lc="$HUB_WT/spechub.local.conf"
  if ! grep -q '^# program runner: REPOS_ROOT' "$lc" 2>/dev/null; then
    printf '\n# program runner: REPOS_ROOT pinned for this hub worktree\nREPOS_ROOT="%s"\n' "$(repos_root)" >> "$lc"
  fi
  mkdir -p "$HUB_WT/Prompts" "$HUB_WT/Features"   # git keeps no empty folder
  READ_DIR="$HUB_WT"; PFILE="$HUB_WT/Features/$PROGRAM.md"
  return 0
}

# refresh_repo <repo> — the repo's program branch and worktree, with origin's base merged in.
refresh_repo() {
  local repo="$1" rc=0
  "$DISPATCH" pbranch "$repo" "$PBRANCH" --base "$REPO_BASE" --keep-conflict >/dev/null || rc=$?
  case "$rc" in
    0) return 0 ;;
    3) resolve_conflict "$(dirname "$repo")/$(basename "$repo")-worktrees/program-$SLUG" "$(basename "$repo") (origin/$REPO_BASE into $PBRANCH)" ;;
    *) hard_stop "could not create or refresh $PBRANCH in $(basename "$repo")" ;;
  esac
}

# resolve_conflict <worktree> <label> — a merge stopped on conflicts there: one Standard session resolves
# them or aborts. Unresolved = hard stop.
resolve_conflict() {
  local wt="$1" label="$2" req files
  files="$(git -C "$wt" diff --name-only --diff-filter=U | tr '\n' ' ')"
  log "Merge conflict in $label: $files — handing it to a resolver session"
  req="$(new_request resolve "$SLUG")"
  cat > "$req" <<EOF
A merge in this worktree stopped on conflicts: $label. Conflicted files: $files

Resolve every conflict so that both sides' intent survives: the base branch's change AND the program's change. Change nothing else. Then \`git add\` the resolved files and finish the merge with \`git commit --no-edit\`. If a quick build is available (npm run build), run it.

If a conflict cannot be resolved without a product or design decision (the two sides want different behaviour), run \`git merge --abort\` and make the FIRST line of your final message \`HARD STOP: <file> — <why>\`.

End with one line per file: how you resolved it.
EOF
  hub_session resolve "$SLUG" "$MODEL_STANDARD" "$req" "$wt" "$RESOLVER_TOOLS" || true
  report_session "${req%.request.md}" "resolver — $label"
  local hs; hs="$(session_hard_stop "${req%.request.md}")"
  if [ -n "$(git -C "$wt" diff --name-only --diff-filter=U)" ] || git -C "$wt" rev-parse --verify --quiet MERGE_HEAD >/dev/null; then
    git -C "$wt" merge --abort 2>/dev/null || true
    hard_stop "merge conflict in $label that the resolver could not resolve${hs:+ — $hs}"
  fi
  [ -z "$hs" ] || hard_stop "$hs"
  git -C "$wt" push --quiet origin "$PBRANCH" 2>/dev/null || log "WARNING: could not push $PBRANCH from $wt"
  log "✔ conflict in $label resolved"
}

hub_commit() {  # hub_commit <message> — commit the hub worktree's step and push the hub program branch
  local wt="$HUB_WT"
  if ! git -C "$wt" diff --quiet -- STATUS.md LOCKS.md 2>/dev/null; then
    log "WARNING: a session edited STATUS.md / LOCKS.md in the hub worktree — dropped (they live on $HUB_BASE)"
    git -C "$wt" checkout -- STATUS.md LOCKS.md 2>/dev/null || true
  fi
  git -C "$wt" add -A
  git -C "$wt" diff --cached --quiet || git -C "$wt" commit --quiet -m "$1"
  git -C "$wt" push --quiet origin "$PBRANCH" 2>/dev/null || log "WARNING: could not push the hub's $PBRANCH"
  return 0
}

# ---------------------------------------------------------------------------
# Services
# ---------------------------------------------------------------------------

strip_ansi() { sed $'s/\x1b\\[[0-9;]*m//g'; }
service_url() { "$STACK" list 2>/dev/null | strip_ansi | awk -v n="$1" '$1==n {for (i=2;i<=NF;i++) if ($i ~ /^https?:/) {print $i; exit}}'; }

wait_up() {  # wait_up <service>... — until each answers HTTP, at most PROGRAM_WAIT_SECS (default 180) each
  local s url i max=$(( ${PROGRAM_WAIT_SECS:-180} / 5 ))
  for s in "$@"; do
    url="$(service_url "$s")"; [ -n "$url" ] || continue
    i=0
    until [ "$max" -le 0 ] || curl -s -o /dev/null -m 3 "$url" 2>/dev/null; do
      i=$((i+1)); [ "$i" -ge "$max" ] && { log "WARNING: $s ($url) does not answer yet"; break; }
      sleep 5
    done
  done
}

# serve_program [<prompt>...] — every program service from the program branch (main checkout when it has no
# program worktree), the rest of the stack from the main checkouts, then the given prompts' services from
# their feature worktrees.
serve_program() {
  local svcs; svcs="$(program_services)"
  "$STACK" start >&2 || true
  # shellcheck disable=SC2086
  [ -n "${svcs// /}" ] && { "$STACK" restart $svcs -w "$PBRANCH" >&2 || log "WARNING: could not restart the program services"; }
  if [ $# -gt 0 ]; then
    (cd "$HUB_WT" && DISPATCH_SERVE=affected scripts/dispatch.sh serve "$@" >&2) || log "WARNING: could not serve $*"
  fi
  # shellcheck disable=SC2086
  wait_up $svcs
}

check_context() {  # check_context <n> <file> — what the agent checker is told about this run
  local n="$1" out="$2" s url from p
  {
    printf '## Services running now\n\n| Service | URL | Code from |\n|---|---|---|\n'
    for s in $(program_services); do
      url="$(service_url "$s")"; from="$PBRANCH"
      for p in $(prompts_of "$n"); do
        [ "$(header "$HUB_WT/Prompts/$p.md" Service)" = "$s" ] && from="$(header "$HUB_WT/Prompts/$p.md" Branch) (this feature)"
      done
      printf '| %s | %s | %s |\n' "$s" "${url:-?}" "$from"
    done
    printf '\nEvery other service of the stack runs from its main checkout.\n\n'
    printf '## Agent logins (environment variables — use them by name, never print the values)\n\n'
    printf -- '- Test scope (account / tenant the data you create belongs to): `$AGENT_TEST_SCOPE`%s\n' "$( [ -n "${AGENT_TEST_SCOPE:-}" ] || echo ' (not set)')"
    local lp lsvc
    for lp in ${AGENT_LOGINS:-}; do
      lsvc=""; case "$lp" in *@*) lsvc=" (for ${lp#*@})" ;; esac; lp="${lp%%@*}"
      printf -- '- %s user%s: `$%s_EMAIL` / `$%s_PASSWORD`%s\n' "${lp#AGENT_}" "$lsvc" "$lp" "$lp" \
        "$( eval "[ -n \"\${${lp}_EMAIL:-}\" ]" || echo ' (not set)')"
    done
    [ -n "${AGENT_LOGINS:-}" ] || printf -- '- No agent logins configured (AGENT_LOGINS is empty).\n'
    local pc; pc="$(section_of "$PFILE" "Project checks")"
    if [ -n "$(printf '%s' "$pc" | tr -d '[:space:]')" ]; then
      printf '\n## Project checks (declared by %s — run them; they are part of the check)\n%s\n' "$PROGRAM" "$pc"
    fi
  } > "$out"
}
header() {  # header <prompt-file> <label>
  grep -m1 -E "^> \*\*$2:\*\*" "$1" 2>/dev/null | sed -E "s/^> \*\*$2:\*\*[[:space:]]*//; s/<!--.*-->//; s/\`//g" | awk '{print $1}'
}

# ---------------------------------------------------------------------------
# Hard stops and the checkpoint
# ---------------------------------------------------------------------------

hard_stop() {  # hard_stop <reason> — end the stage early: report, notify, exit 2
  log "HARD STOP: $*"
  sset stopped "$(today) — $*"
  checkpoint_report "STOPPED — $*" >/dev/null
  notify "Stage stopped: $*"
  exit 2
}

# deviations_of <prompt-file> — the DEVIATIONS section of the prompt's last implementing session
deviations_of() {
  local log; log="$(grep -E '^\| Log \|' "$1" 2>/dev/null | grep -v -- '-review-\|-check-' | tail -1 | sed -E 's/.*`([^`]+)`.*/\1/')"
  [ -n "$log" ] && [ -f "$HUB_WT/$log" ] || { echo "(no run log)"; return 0; }
  hub_python - "$HUB_WT/$log" <<'PY' 2>/dev/null || echo "(unreadable)"
import json, re, sys
try:
    t = json.load(open(sys.argv[1], encoding='utf-8')).get('result') or ''
except Exception:
    t = ''
m = re.search(r'DEVIATIONS\W*(.*)\Z', t, re.S)
print((m.group(1).strip() if m else '(not reported)')[:1500])
PY
}

# decisions_since <commit> — the Decisions-log rows added on the program branch since <commit>
decisions_since() {
  local base="$1"
  hub_python - "$PFILE" <(git -C "$HUB_WT" show "$base:Features/$PROGRAM.md" 2>/dev/null || true) <<'PY'
import re, sys
def rows(path):
    try:
        t = open(path, encoding='utf-8').read()
    except OSError:
        return []
    m = re.search(r'^## Decisions log\s*$(.*?)(?=^## |\Z)', t, re.M | re.S)
    return [l for l in (m.group(1).splitlines() if m else [])
            if l.startswith('|') and not re.match(r'^\|\s*(-{2,}|Date\b)', l)]
old = set(rows(sys.argv[2]))
new = [r for r in rows(sys.argv[1]) if r not in old]
print('\n'.join(new) if new else '(none)')
PY
}

# checkpoint_report [<headline>] — write .dispatch/program/<name>/checkpoint-<stamp>.md and print its path
checkpoint_report() {
  local head="${1:-CHECKPOINT — stage built, waiting for you}" out n p f st
  mkdir -p "$STATE_DIR"
  out="$STATE_DIR/checkpoint-$(stamp).md"
  PLAN="$(plan)"
  {
    printf '# %s — %s\n\n' "$PROGRAM" "$head"
    printf -- '- Stage: %s (started %s)\n- Program branch: `%s` (hub worktree `%s`)\n\n' "$(sget stage)" "$(sget stage_started)" "$PBRANCH" "$HUB_WT"
    for n in $(sget stage); do
      printf '## #%s %s — %s\n\n' "$n" "$(field "$(row_of "$n")" 2)" "$(state_label "$(pstate "$n")")"
      for p in $(prompts_of "$n"); do
        f="$HUB_WT/Prompts/$p.md"; st="$(header "$f" Status)"
        printf '### %s — %s\n\n' "$p" "$st"
        printf -- '- Last agent check: %s finding(s); steps: %s; not checked: %s\n' \
          "$(grep -E '^\| (Check findings|Findings) \| [0-9a-z?]+ \|$' "$f" | tail -1 | sed -E 's/^\| [A-Za-z ]+ \| //; s/ \|$//')" \
          "$(grep -E '^\| Steps \|' "$f" | tail -1 | sed -E 's/^\| Steps \| //; s/ \|$//')" \
          "$(grep -E '^\| Not checked \|' "$f" | tail -1 | sed -E 's/^\| Not checked \| //; s/ \|$//')"
        printf -- '- Merged into the program branch: %s\n' "$(grep -E '^\| Into \|' "$f" | tail -1 | sed -E 's/^\| Into \| //; s/ \|$//')"
        printf -- '- DEVIATIONS:\n\n%s\n\n' "$(deviations_of "$f" | sed 's/^/    /')"
      done
    done
    printf '## Decisions log — entries made this stage\n\n%s\n\n' "$(decisions_since "$(sget stage_hub_base)")"
    printf '## Services\n\n'
    for p in $(program_services); do printf -- '- %s — %s (from %s)\n' "$p" "$(service_url "$p")" "$PBRANCH"; done
    printf '\n## Next\n\n'
    printf -- '- Verify the stage on the services above (they run from the program branch).\n'
    printf -- '- Feedback: `scripts/program.sh feedback %s [<n>] "<notes>"` — fixed by the sessions that built each feature.\n' "$PROGRAM"
    printf -- '- Approve: `scripts/program.sh approve %s %s` — then `promote` when you choose, or `discard`.\n' "$PROGRAM" "$(sget stage)"
  } | mask > "$out"
  ln -sf "$(basename "$out")" "$STATE_DIR/checkpoint.md"
  echo "$out"
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------

step_design() {  # step_design <n>
  local n="$1" row name svcs deps req base ff mode
  row="$(row_of "$n")"; name="$(field "$row" 2)"; svcs="$(field "$row" 3)"; deps="$(field "$row" 4)"
  ff="$HUB_WT/Features/FEATURE-$name.md"
  mode="Write Features/FEATURE-$name.md from templates/FEATURE-TEMPLATE.md, with the line \`**Program:** $PROGRAM\` under its header."
  if [ -f "$ff" ]; then
    case "$(field "$row" 6)" in
      skeleton) mode="Features/FEATURE-$name.md exists as a SKELETON (written by the design session that imported the canvas): keep its header, Design line, Design Map and \"Not built\" line exactly; write every section marked \"(to be written in this feature's Step 1 session)\" and replace the \"Contracts not written yet\" placeholder." ;;
      *) mode="Features/FEATURE-$name.md exists and has open design decisions: settle every one (rules below) and complete what they leave unwritten." ;;
    esac
  fi
  # shellcheck disable=SC2046
  "$LOCK" intend "$name" $(printf '%s' "$svcs" | tr ',' ' ') --note "$PROGRAM #$n (staged)" >/dev/null 2>&1 \
    || log "WARNING: could not post the design intent of $name"
  req="$(new_request design "$name")"
  cat > "$req" <<EOF
Design one feature of a polished program — WORKFLOW.md Step 1, program variant, headless, in a STAGED run: nobody looks at this stage until its checkpoint.

- Program: Features/$PROGRAM.md
- Feature: #$n — Features/FEATURE-$name.md (row $n of the program's "Feature breakdown")
- Services: ${svcs:-see the breakdown row}
- Depends on: ${deps:-nothing}$([ -n "$deps" ] && echo " — built before this one; their contracts are in the specs of this branch")

Do, in this order:
1. The design intent is posted by the runner. Run \`scripts/lock.sh intend $name <spec>...\` again only to add a spec file the design discovers.
2. Read: WORKFLOW.md — the "Step 1" and "Programs" sections only; CONVENTIONS.md; STATUS.md; the program file; templates/FEATURE-TEMPLATE.md; and for each affected service the spec index, its 00-core.md and only the module file(s) this feature touches. When the feature file has a Design line, you may read Features/design/$name/canvas.json (the canvas notes) and the boards its Design Map names, to write the contracts; never change anything under Features/design/. Delegate any reading of a service repo to an Explore subagent that returns a summary.
3. $mode Take the contracts from the program's architecture decisions and re-validate each one against the specs as they are on this branch. Respect the size cap (8 KB enhancement / 15 KB new module).

Rules of a staged design:
- Nobody can answer a question. Decide every question the program and the specs leave open, every conflict between them and every deviation you need, with your own recommendation — the choice that keeps the program's decisions and the existing conventions, and the smaller change. Record each one as a row of the program's "## Decisions log" table (Features/$PROGRAM.md; create the section, with the header \`| Date | Feature | Question | Choice | Why |\`, just before "## Lifecycle" if it is missing): \`| $(today) | #$n $name | <question> | <choice> | <why, one line> |\`. "Open design decisions" ends as \`- (none — decided in the program's Decisions log)\`.
- Hard stops — never decide these: a data migration that deletes or rewrites existing data, anything pointing at production or a production database, anything that costs money (a new external service, a paid API). Write it under "Open design decisions" and make the FIRST line of your final report \`HARD STOP: <one line>\`.
- Edit only this feature file and the program's Decisions log. No spec, STATUS.md, LOCKS.md or template edit; do not start Step 2; do not commit.

End with a report under 25 lines (first line HARD STOP when there is one): the file and its size, the spec / module files the cascade will edit, the Decisions-log rows you added, and anything in the program that no longer matches the specs.
EOF
  log "▶ #$n $name — design ($MODEL_ADVANCED, Advanced)"
  hub_session design "$name" "$MODEL_ADVANCED" "$req" "$HUB_WT" || true
  base="${req%.request.md}"; report_session "$base" "#$n design"
  local hs; hs="$(session_hard_stop "$base")"
  hub_commit "program $SLUG: design #$n $name"
  [ -z "$hs" ] || hard_stop "#$n $name — $hs"
  session_ok "$base" || hard_stop "#$n $name — the design session failed (see $base.err)"
}

step_cascade() {  # step_cascade <n>
  local n="$1" name req base p f
  name="$(field "$(row_of "$n")" 2)"
  req="$(new_request cascade "$name")"
  cat > "$req" <<EOF
Use the \`implement-feature\` skill for Features/FEATURE-$name.md (feature #$n of $PROGRAM), in a STAGED program run.

Do §1 to §6 of the skill — preconditions, cascade (2a), prompts (2b), mechanical gate — and stop there. Do NOT invoke the \`dispatch-prompts\` skill and do not run \`scripts/dispatch.sh run\`: the program runner dispatches.

Staged-run facts:
- You are in the hub worktree on branch $PBRANCH. The prompts' base branch is $PBRANCH — the runner adds the \`> **Base branch:**\` header line after you; do not add it.
- \`scripts/status.sh claim\` and \`scripts/lock.sh claim\` act on the hub's main checkout by themselves; run them as the skill says.
- Hard stop: when \`scripts/lock.sh claim\` refuses because a feature that is NOT part of $PROGRAM holds a spec file, stop and make the FIRST line of your report \`HARD STOP: spec lock held by <feature> on <file>\`. A file held by a feature of $PROGRAM is not a hard stop: report it.
- Nobody can answer a question. A precondition that fails, or a gate ✖ you cannot fix in the spec: stop and put the blocker first in the report.

Report as §8 asks, without the dispatch part (under 40 lines).
EOF
  log "▶ #$n $name — cascade + prompts ($MODEL_STANDARD, Standard)"
  hub_session cascade "$name" "$MODEL_STANDARD" "$req" "$HUB_WT" || true
  base="${req%.request.md}"; report_session "$base" "#$n cascade"
  local hs; hs="$(session_hard_stop "$base")"
  [ -z "$hs" ] || { hub_commit "program $SLUG: cascade #$n $name (stopped)"; hard_stop "#$n $name — $hs"; }
  PLAN="$(plan)"
  local ps; ps="$(prompts_of "$n")"
  [ -n "$ps" ] || { hub_commit "program $SLUG: cascade #$n $name (no prompts)"; hard_stop "#$n $name — the cascade produced no prompt (see its report)"; }
  for p in $ps; do
    f="$HUB_WT/Prompts/$p.md"
    grep -q '^> \*\*Base branch:\*\*' "$f" && continue
    hub_python - "$f" "$PBRANCH" <<'PY'
import re, sys
p, b = sys.argv[1], sys.argv[2]
t = open(p, encoding='utf-8').read()
t = re.sub(r'^(> \*\*Branch:\*\*.*)$', lambda m: m.group(1) + '\n> **Base branch:** ' + b + '   <!-- staged program: built on the program branch, reaches the base branch through promote -->', t, count=1, flags=re.M)
open(p, 'w', encoding='utf-8').write(t)
PY
  done
  # shellcheck disable=SC2086
  (cd "$HUB_WT" && scripts/dispatch.sh check $ps >&2) || { hub_commit "program $SLUG: cascade #$n $name (gate failed)"; hard_stop "#$n $name — the pre-dispatch gate failed (scripts/dispatch.sh check in $HUB_WT)"; }
  hub_commit "program $SLUG: cascade #$n $name"
}

step_build() {  # step_build <n>
  local n="$1" name ps p st sid
  name="$(field "$(row_of "$n")" 2)"; ps="$(prompts_of "$n")"
  local todo=""
  for p in $ps; do [ "$(header "$HUB_WT/Prompts/$p.md" Status)" = Generated ] && todo="$todo $p"; done
  if [ -n "$todo" ]; then
    # A prompt that already ran and stopped early (an ERROR with a session) is finished by a resume, not re-run.
    local fresh="" again=""
    for p in $todo; do
      sid="$(grep -E '^\| Session ID \|' "$HUB_WT/Prompts/$p.md" | tail -1 | sed -E 's/.*`([^`]+)`.*/\1/' || true)"
      if [ -n "$sid" ] && [ "$sid" != "(none)" ]; then again="$again $p"; else fresh="$fresh $p"; fi
    done
    log "▶ #$n $name — build:$fresh${again:+ (finishing:$again)}"
    # shellcheck disable=SC2086
    [ -z "$fresh" ] || (cd "$HUB_WT" && scripts/dispatch.sh run $fresh --no-serve --wait >&2) || true
    for p in $again; do
      (cd "$HUB_WT" && scripts/dispatch.sh resume "$p" "Your run stopped before it finished ($(grep -E '^\| Result \|' "$HUB_WT/Prompts/$p.md" | tail -1 | sed -E 's/^\| Result \| //; s/ \|$//')). Continue from where you are, finish the prompt, build, test, lint only the files you changed, commit, and end with DEVIATIONS as before." --no-verify-fail --no-serve --wait >&2) || true
    done
  fi
  # Once more for what is still not Applied: one finishing resume each.
  for p in $ps; do
    st="$(header "$HUB_WT/Prompts/$p.md" Status)"
    [ "$st" = Generated ] || continue
    sid="$(grep -E '^\| Session ID \|' "$HUB_WT/Prompts/$p.md" | tail -1 | sed -E 's/.*`([^`]+)`.*/\1/' || true)"
    [ -n "$sid" ] && [ "$sid" != "(none)" ] || continue
    [ "$(sget "f$n.finish.$p")" = 1 ] && continue
    sset "f$n.finish.$p" 1
    (cd "$HUB_WT" && scripts/dispatch.sh resume "$p" "Your session stopped before it finished. Continue, finish the prompt, commit, and end with DEVIATIONS." --no-verify-fail --no-serve --wait >&2) || true
  done
  hub_commit "program $SLUG: build #$n $name"
  for p in $ps; do
    [ "$(header "$HUB_WT/Prompts/$p.md" Status)" != Generated ] || hard_stop "#$n $name — $p did not finish its implementation run (read its Dispatch Run Report)"
  done
}

step_check() {  # step_check <n>
  local n="$1" name ps ctx rc=0
  name="$(field "$(row_of "$n")" 2)"; ps="$(prompts_of "$n")"
  # shellcheck disable=SC2086
  serve_program $ps
  ctx="$STATE_DIR/check-context-$n.md"; check_context "$n" "$ctx"
  log "▶ #$n $name — agent check (up to $CHECK_ROUNDS fix rounds)"
  # shellcheck disable=SC2086
  (cd "$HUB_WT" && scripts/dispatch.sh agent-check $ps --rounds "$CHECK_ROUNDS" --context "$ctx" --wait >&2) || rc=$?
  hub_commit "program $SLUG: agent check #$n $name"
  [ "$rc" = 0 ] || hard_stop "#$n $name did not pass its agent check (findings left after $CHECK_ROUNDS fix round(s), or a check that could not run all its steps) — the features after it depend on it (see the Agent check entries of $ps)"
}

step_merge() {  # step_merge <n>
  local n="$1" name p rc
  name="$(field "$(row_of "$n")" 2)"
  for p in $(prompts_of "$n"); do
    rc=0; (cd "$HUB_WT" && scripts/dispatch.sh merge "$p" --into "$PBRANCH" >&2) || rc=$?
    [ "$rc" = 0 ] || { hub_commit "program $SLUG: merge #$n $name (stopped)"; hard_stop "#$n $name — $p could not be merged into $PBRANCH$( [ "$rc" = 3 ] && echo ' (conflict)')"; }
  done
  sdel "f$n.reconciled"
  hub_commit "program $SLUG: merge #$n $name into $PBRANCH"
}

step_reconcile() {  # step_reconcile <n>
  local n="$1" name req base p f wts=""
  name="$(field "$(row_of "$n")" 2)"
  for p in $(prompts_of "$n"); do
    f="$HUB_WT/Prompts/$p.md"
    wts="$wts
- $p: program worktree \`$(dirname "$(repo_path_of "$f")")/$(basename "$(repo_path_of "$f")")-worktrees/program-$SLUG\`, merge commit $(grep -E '^\| Into \|' "$f" | tail -1 | sed -E 's/.*@ `([^`]+)`.*/\1/')"
  done
  req="$(new_request reconcile "$name")"
  cat > "$req" <<EOF
Use the \`close-loop\` skill in PROGRAM MODE — RECONCILE ONLY — for FEATURE-$name (feature #$n of $PROGRAM), in a staged program run.

Every prompt of this feature passed its agent check and is merged into $PBRANCH (not into the base branch):$wts

Do only §2 (drift check — diff each merge commit against its first parent, in the program worktree named above) and §3 (reconcile the spec / module files: reality wins, remove this feature's PENDING markers, one-line Last updated). Nothing else: no verify, no merge, no STATUS.md, changelog, metrics, archive or lock release — those happen when the person promotes the program. Do not commit.

Report under 20 lines: files reconciled and the deviations absorbed.
EOF
  log "▶ #$n $name — reconcile the specs ($MODEL_STANDARD, Standard)"
  hub_session reconcile "$name" "$MODEL_STANDARD" "$req" "$HUB_WT" || true
  base="${req%.request.md}"; report_session "$base" "#$n reconcile"
  hub_commit "program $SLUG: reconcile #$n $name"
  session_ok "$base" || hard_stop "#$n $name — the reconcile session failed (see $base.err)"
  sset "f$n.reconciled" 1
}
repo_path_of() {  # repo_path_of <prompt-file> — the Target repo as a path
  local r; r="$(header "$1" "Target repo")"
  case "$r" in /*) echo "$r" ;; *) echo "$(repos_root)/$r" ;; esac
}

# build_feature <n> — drive one feature from wherever it stands to `built`.
build_feature() {
  local n="$1" ps prev="" r
  while :; do
    PLAN="$(plan)"; ps="$(pstate "$n")"
    [ "$ps" = "$prev" ] && hard_stop "#$n stayed '$ps' after its step — read the step's report above"
    prev="$ps"
    case "$ps" in
      todo|designed|cascaded)
        # Before any feature branch exists: the program branch gets origin's newest base first.
        if [ "$(sget "f$n.refreshed")" != "$(sget stage_id)" ]; then
          ensure_hub_branch
          for r in $(feature_repos "$n"); do refresh_repo "$r"; done
          sset "f$n.refreshed" "$(sget stage_id)"
        fi ;;
    esac
    case "$ps" in
      todo)     step_design "$n" ;;
      designed) step_cascade "$n" ;;
      cascaded) step_build "$n" ;;
      applied)  step_check "$n" ;;
      checked)  step_merge "$n" ;;
      merged)   step_reconcile "$n" ;;
      built|approved|closed) log "✔ #$n is $ps"; return 0 ;;
      parked)   hard_stop "#$n is parked (Features/Staled or Superseded) — take it out of the stage" ;;
      *)        hard_stop "#$n is in an unknown state '$ps'" ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Stage selection and validation
# ---------------------------------------------------------------------------

# select_stage <args...> — sets STAGE (feature numbers, breakdown order)
select_stage() {
  local all=0 a nums="" r
  for a in "$@"; do case "$a" in --all) all=1 ;; -*) die "unknown option '$a' (run takes --all, --dry-run or feature numbers)" ;; *) r="$(row_of "$a")"; [ -n "$r" ] || die "no feature '$a' in the breakdown of $PROGRAM"; nums="$nums $(field "$r" 1)" ;; esac; done
  if [ "$all" = 1 ]; then
    [ -z "$nums" ] || die "give --all or feature numbers, not both"
    nums="$(printf '%s\n' "$PLAN" | awk -F'|' '$8!="closed" && $8!="approved" && $8!="parked" {printf " %s", $1}')"
  elif [ -z "$nums" ]; then
    local line group g done_all
    line="$(stages_line)"
    [ -n "$line" ] || die "name the stage: --all or feature numbers (or give the program a **Stages:** line, e.g. \`**Stages:** 1 2 | 3 4\`)"
    IFS='|' read -r -a _groups <<< "$line" || true
    for group in "${_groups[@]}"; do
      done_all=1
      for g in $group; do case "$(pstate "$g")" in closed|approved) ;; *) done_all=0 ;; esac; done
      [ "$done_all" = 1 ] || { nums="$group"; break; }
    done
    [ -n "$nums" ] || die "every stage of the **Stages:** line is approved — nothing to run"
  fi
  STAGE="$(printf '%s\n' "$PLAN" | awk -F'|' -v k="$nums " 'index(" " k, " " $1 " ") {printf "%s ", $1}' | sed 's/ $//')"
  [ -n "$STAGE" ] || die "the stage is empty"
}

validate_stage() {
  grep -Eq '^\*\*Status:\*\*[[:space:]]*(Polished|In progress)' "$PFILE" \
    || die "$PROGRAM is not Polished — settle its Open decisions with the product owner first (WORKFLOW.md → Programs)"
  local n d earlier="" ps bad=""
  for n in $STAGE; do
    ps="$(pstate "$n")"
    case "$ps" in closed|approved) die "#$n is already $ps — take it out of the stage" ;; parked) die "#$n is parked — revive it first" ;; esac
    for d in $(field "$(row_of "$n")" 4 | tr ',' ' '); do
      case " $earlier " in *" $d "*) continue ;; esac
      case "$(pstate "$d")" in closed|approved) ;; *) die "#$n depends on #$d, which is neither approved nor earlier in this stage" ;; esac
    done
    earlier="$earlier $n"
  done
  # The next stage waits until the current one is approved or discarded.
  for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
    case " $STAGE " in *" $n "*) continue ;; esac
    case "$(pstate "$n")" in cascaded|applied|checked|merged|built) bad="$bad #$n" ;; esac
  done
  [ -z "$bad" ] || die "features of an earlier stage are neither approved nor discarded:$bad — approve them (scripts/program.sh approve $PROGRAM <n>...) or discard first"
}

stage_needs_logins() {  # true when a stage feature has a frontend or backend service (UI / API checks)
  [ "$CHECK_UI" != off ] || return 1
  local n s grp
  for n in $STAGE; do
    for s in $(field "$(row_of "$n")" 3 | tr ',' ' '); do
      grp="$(printf '%s\n' "${SERVICES:-}" | awk -F'|' -v n="$s" '$1==n {print $6}')"
      case "$grp" in frontend|backend) return 0 ;; esac
    done
  done
  return 1
}

# preflight_run — every reason a run would fail early, checked before anything changes. Prints problems;
# returns 1 when there is one.
preflight_run() {
  local bad=0 r n s v
  [ "$AGENT_CLI" = claude ] || { log "✖ AGENT_CLI must be claude (hub sessions need skills)"; bad=1; }
  git -C "$HUB_DIR" ls-remote --exit-code origin "$HUB_BASE" >/dev/null 2>&1 || { log "✖ the hub's origin is not reachable"; bad=1; }
  [ -z "$(git -C "$HUB_DIR" status --porcelain --untracked-files=no)" ] || { log "✖ the hub's main checkout has uncommitted changes — commit them first"; bad=1; }
  local repos=""
  for n in $STAGE; do repos="$repos $(feature_repos "$n" | tr '\n' ' ')"; done
  for r in $(printf '%s\n' $repos | sort -u); do
    git -C "$r" ls-remote --exit-code origin "$REPO_BASE" >/dev/null 2>&1 || { log "✖ origin/$REPO_BASE of $(basename "$r") is not reachable"; bad=1; }
    [ -z "$(git -C "$r" status --porcelain --untracked-files=no)" ] || { log "✖ $(basename "$r") main checkout has uncommitted changes"; bad=1; }
  done
  if stage_needs_logins; then
    local need="" lp lsvcs ls svcs=","
    for n in $STAGE; do svcs="$svcs$(field "$(row_of "$n")" 3 | tr -d ' '),"; done
    for lp in ${AGENT_LOGINS:-}; do
      case "$lp" in
        *@*) lsvcs="${lp#*@}"
             for ls in $(printf '%s' "$lsvcs" | tr ',' ' '); do
               case "$svcs" in *",$ls,"*) need="$need ${lp%%@*}_EMAIL ${lp%%@*}_PASSWORD"; break ;; esac
             done ;;
        *) need="$need ${lp}_EMAIL ${lp}_PASSWORD" ;;
      esac
    done
    for v in $need; do
      eval "[ -n \"\${$v:-}\" ]" || { log "✖ agent login $v is not set (spechub.local.conf; PROGRAM_CHECK_UI=off runs the checks without logins)"; bad=1; }
    done
  fi
  [ "$bad" = 0 ]
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

cmd_run() {
  local dry=0 fg=0 args=() a
  for a in "$@"; do case "$a" in --dry-run) dry=1 ;; --foreground) fg=1 ;; *) args+=("$a") ;; esac; done
  select_stage "${args[@]+"${args[@]}"}"
  validate_stage
  local pid; pid="$(supervisor_pid)"
  [ -z "$pid" ] || [ "$pid" = "$$" ] || die "a run of $PROGRAM is already going (pid $pid) — scripts/program.sh status $PROGRAM"

  if [ "$dry" = 1 ]; then
    printf 'DRY RUN — %s, stage: %s (nothing is changed)\n\n' "$PROGRAM" "$STAGE"
    printf 'Program branch %s — hub worktree %s%s\n' "$PBRANCH" "$HUB_WT" "$( [ -d "$HUB_WT" ] && echo ' (exists)' || echo ' (created from origin/'"$HUB_BASE"')')"
    local n r
    for n in $STAGE; do
      r="$(row_of "$n")"
      printf '\n#%s %s — %s\n' "$n" "$(field "$r" 2)" "$(state_label "$(pstate "$n")")"
      printf '   services: %s\n' "$(field "$r" 3 | tr ',' ' ')"
      for a in $(feature_repos "$n"); do
        printf '   repo %s: %s %s\n' "$(basename "$a")" "$PBRANCH" "$(git -C "$a" show-ref --verify --quiet "refs/heads/$PBRANCH" && echo '(exists — origin/'"$REPO_BASE"' merged in)' || echo '(created from origin/'"$REPO_BASE"')')"
      done
      case "$(pstate "$n")" in
        todo)     printf '   steps: refresh → design (Advanced) → cascade → build → agent check → merge → reconcile\n' ;;
        designed) printf '   steps: refresh → cascade → build → agent check → merge → reconcile\n' ;;
        cascaded) printf '   steps: refresh → build → agent check → merge → reconcile\n' ;;
        applied)  printf '   steps: agent check → merge → reconcile\n' ;;
        checked)  printf '   steps: merge → reconcile\n' ;;
        merged)   printf '   steps: reconcile\n' ;;
        built)    printf '   steps: none — at the checkpoint\n' ;;
      esac
    done
    printf '\nThen the checkpoint: services from %s, a report in %s/, a desktop notification.\n\nPreflight:\n' "$PBRANCH" "${STATE_DIR#$HUB_DIR/}"
    if preflight_run; then printf '  ✔ all checks pass\n'; else printf '  ✖ a real run would refuse to start (above)\n'; fi
    return 0
  fi

  hub_main_check
  preflight_run || die "preflight failed (above) — nothing was changed"
  if [ "$fg" = 0 ]; then
    reserve_numbers >/dev/null || die "could not reserve the STATUS.md numbers of $PROGRAM (above) — nothing was started"
    mkdir -p "$STATE_DIR"
    local logf="$STATE_DIR/run.log"
    printf '\n===== run %s — stage %s — %s =====\n' "$PROGRAM" "$STAGE" "$(date)" >> "$logf"
    # shellcheck disable=SC2086
    pid="$(launch_detached "$logf" -- "$0" run "$PROGRAM" $STAGE --foreground)"
    echo "$pid" > "$STATE_DIR/supervisor.pid"
    log "Stage $STAGE of $PROGRAM started in the background (supervisor pid $pid)."
    log "Follow: tail -f ${logf#$HUB_DIR/}   ·   board: scripts/program.sh status $PROGRAM"
    log "It ends at a checkpoint (desktop notification) — or at a hard stop."
    return 0
  fi

  mkdir -p "$STATE_DIR"; echo "$$" > "$STATE_DIR/supervisor.pid"
  # shellcheck disable=SC2064
  trap "rm -f '$STATE_DIR/supervisor.pid'; mask_file '$STATE_DIR/run.log'" EXIT
  if [ "$(sget stage)" != "$STAGE" ]; then
    sset stage "$STAGE"; sset stage_started "$(date '+%Y-%m-%d %H:%M')"; sset stage_id "$(stamp)"
    sdel stage_hub_base
  fi
  sdel stopped
  log "Stage $STAGE of $PROGRAM — $(date)"
  ensure_hub_branch
  [ -n "$(sget stage_hub_base)" ] || sset stage_hub_base "$(git -C "$HUB_WT" rev-parse HEAD)"
  PLAN="$(plan)"
  local n
  for n in $STAGE; do build_feature "$n"; done
  serve_program
  local rep; rep="$(checkpoint_report)"
  notify "Stage $STAGE built — checkpoint report ready"
  log "CHECKPOINT — stage $STAGE built. Report: ${rep#$HUB_DIR/}"
  cat "$rep" >&2
}

# feedback <program> [<n>] "<notes>" — the person's notes at a checkpoint, fixed by the sessions that built
# each feature; features that build on a fixed one are re-checked. Detached like run.
cmd_feedback() {
  local fg=0 args=() a num="" notes=""
  for a in "$@"; do case "$a" in --foreground) fg=1 ;; *) args+=("$a") ;; esac; done
  [ "${#args[@]}" -ge 1 ] || die 'Usage: scripts/program.sh feedback <program> [<n>] "<notes>"'
  if [ "${#args[@]}" -ge 2 ] && [ -n "$(row_of "${args[0]}")" ]; then num="$(field "$(row_of "${args[0]}")" 1)"; notes="${args[*]:1}"
  else notes="${args[*]}"; fi
  [ -n "$notes" ] || die "feedback needs your notes"
  [ -d "$HUB_WT" ] || die "$PROGRAM has no program branch yet — nothing to give feedback on"
  local pid; pid="$(supervisor_pid)"
  [ -z "$pid" ] || [ "$fg" = 1 ] || die "a run of $PROGRAM is going (pid $pid) — wait for its checkpoint"
  local stage n targets=""
  stage="$(sget stage)"
  for n in ${num:-$stage}; do
    case "$(pstate "$n")" in built|merged|checked|applied|approved) targets="$targets $n" ;; esac
  done
  [ -n "$targets" ] || die "no feature of the stage is built — feedback is given at a checkpoint"
  if [ "$fg" = 0 ]; then
    hub_main_check
    mkdir -p "$STATE_DIR"
    local nf="$STATE_DIR/feedback-$(stamp).notes"; printf '%s\n' "$notes" > "$nf"
    local logf="$STATE_DIR/run.log"
    printf '\n===== feedback %s — %s =====\n' "$PROGRAM" "$(date)" >> "$logf"
    pid="$(launch_detached "$logf" -- "$0" feedback "$PROGRAM" ${num:+"$num"} "@$nf" --foreground)"
    echo "$pid" > "$STATE_DIR/supervisor.pid"
    log "Feedback handed to the sessions in the background (pid $pid). Follow: tail -f ${logf#$HUB_DIR/}. A new checkpoint report follows."
    return 0
  fi
  case "$notes" in @*) notes="$(cat "${notes#@}")" ;; esac
  # shellcheck disable=SC2064
  trap "rm -f '$STATE_DIR/supervisor.pid'; mask_file '$STATE_DIR/run.log'" EXIT
  PLAN="$(plan)"

  # 1. Sort the notes per prompt (a fix that changes a contract also goes to the later prompts that use it).
  local list="" p
  for n in $targets $(later_dependents "$targets"); do
    for p in $(prompts_of "$n"); do list="$list
- #$n $p (service $(header "$HUB_WT/Prompts/$p.md" Service))"; done
  done
  local req base sorted
  req="$(new_request feedback "$SLUG")"
  cat > "$req" <<EOF
Sort the product owner's feedback at a stage checkpoint of $PROGRAM. Do not fix anything, edit nothing, run nothing.

The prompts of the stage (feature number, prompt, service):$list

The feedback, verbatim:
"""
$notes
"""

Read each prompt's header and Context section in Prompts/ (nothing else). Give every part of the feedback to the prompt whose code must change. When a fix changes a contract (a field, an endpoint, a shape) that a later prompt of the list uses, give that later prompt a line too, saying what changes for it. One line per affected prompt, everything for that prompt on its line, in the product owner's own words where possible. Your final message is only these lines:

FEEDBACK <PROMPT-name> :: <what to fix>
EOF
  log "▶ sorting the feedback ($MODEL_STANDARD)"
  hub_session feedback "$SLUG" "$MODEL_STANDARD" "$req" "$HUB_WT" "Read,Glob,Grep,LS" || true
  base="${req%.request.md}"
  sorted="$(json_field "$base.json" result | grep -E '^FEEDBACK PROMPT-[A-Za-z0-9-]+ ::' || true)"
  [ -n "$sorted" ] || die "the feedback could not be sorted (see $base.json) — give a feature number: scripts/program.sh feedback $PROGRAM <n> \"<notes>\""

  # 2. Per feature in breakdown order: refresh, record the rejection, resume, check, merge, reconcile.
  local fixed="" line msg rc
  for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
    local mine=""
    for p in $(prompts_of "$n"); do
      line="$(printf '%s\n' "$sorted" | grep -m1 "^FEEDBACK $p ::" || true)"
      [ -n "$line" ] && mine="$mine $p"
    done
    [ -n "$mine" ] || continue
    for p in $mine; do
      msg="$(printf '%s\n' "$sorted" | grep -m1 "^FEEDBACK $p ::" | sed 's/^FEEDBACK [^ ]* :: //')"
      log "▶ #$n $p — feedback: $msg"
      rc=0; (cd "$HUB_WT" && scripts/dispatch.sh refresh "$p" >&2) || rc=$?
      [ "$rc" = 0 ] || hard_stop "#$n $p — the program branch does not merge into its feature branch (conflict)"
      (cd "$HUB_WT" && scripts/dispatch.sh verify "$p" --fail "checkpoint feedback: $msg" >&2) || true
      (cd "$HUB_WT" && scripts/dispatch.sh resume "$p" "Feedback from the product owner at the stage checkpoint — fix it: $msg

Then build, run the tests, lint only the files you changed, commit, and end with DEVIATIONS (and DESIGN CONFORMANCE, if your prompt has a design) as before." --no-verify-fail --no-serve --wait >&2) || true
    done
    step_check "$n"; step_merge "$n"; step_reconcile "$n"
    fixed="$fixed $n"
  done
  # 3. Features that build on a fixed one and got no note of their own: re-checked on the new code.
  for n in $(later_dependents "$fixed"); do
    case " $fixed " in *" $n "*) continue ;; esac
    case "$(pstate "$n")" in built|merged) ;; *) continue ;; esac
    log "▶ #$n — re-check on top of the fixed features"
    for p in $(prompts_of "$n"); do
      rc=0; (cd "$HUB_WT" && scripts/dispatch.sh refresh "$p" >&2) || rc=$?
      [ "$rc" = 0 ] || hard_stop "#$n $p — the program branch does not merge into its feature branch (conflict)"
    done
    step_check "$n"; step_merge "$n"; step_reconcile "$n"
  done
  serve_program
  local rep; rep="$(checkpoint_report "CHECKPOINT — feedback applied")"
  notify "Feedback applied — checkpoint report ready"
  log "CHECKPOINT — feedback applied. Report: ${rep#$HUB_DIR/}"
}

later_dependents() {  # later_dependents "<n>..." — the features that depend on any of them, transitively
  local set=" $1 " changed=1 n d
  while [ "$changed" = 1 ]; do
    changed=0
    for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
      case "$set" in *" $n "*) continue ;; esac
      for d in $(field "$(row_of "$n")" 4 | tr ',' ' '); do
        case "$set" in *" $d "*) set="$set$n "; changed=1; break ;; esac
      done
    done
  done
  for n in $set; do case " $1 " in *" $n "*) ;; *) printf '%s ' "$n" ;; esac; done
}

cmd_approve() {
  [ $# -gt 0 ] || die "approve takes feature numbers: naming them is your statement that you verified them"
  local a n p nums=""
  for a in "$@"; do
    case "$a" in --all) die "approve takes feature numbers: naming them is your statement that you verified them" ;; esac
    [ -n "$(row_of "$a")" ] || die "no feature '$a' in $PROGRAM"
    nums="$nums $(field "$(row_of "$a")" 1)"
  done
  [ -z "$(supervisor_pid)" ] || die "a run of $PROGRAM is going — approve at its checkpoint"
  hub_main_check
  for n in $nums; do
    case "$(pstate "$n")" in built) ;; approved) log "#$n is already approved"; continue ;;
      merged) die "#$n is in the program branch but its specs are not reconciled — run the stage again to finish it" ;;
      *) die "#$n is '$(pstate "$n")' — only a feature built in the program branch is approved" ;; esac
  done
  for n in $nums; do
    [ "$(pstate "$n")" = built ] || continue
    for p in $(prompts_of "$n"); do
      [ "$(header "$HUB_WT/Prompts/$p.md" Status)" = Applied ] && log "note: $p was never agent-verified — your approval stands for it"
      (cd "$HUB_WT" && scripts/dispatch.sh verify "$p" >&2)
    done
    log "✔ #$n approved"
  done
  hub_commit "program $SLUG: approve #${nums# }"
  PLAN="$(plan)"; cmd_status
}

# promote_repo <repo> — merge the program branch into the base branch (main checkout), push, merge back.
promote_repo() {
  local repo="$1" pwt name pre sha
  name="$(basename "$repo")"
  pwt="$(dirname "$repo")/$name-worktrees/program-$SLUG"
  [ "$(git -C "$repo" branch --show-current)" = "$REPO_BASE" ] || die "$name main checkout is not on $REPO_BASE"
  [ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ] || die "$name main checkout has uncommitted changes"
  # The program branch gets origin's newest base first, so the merge into the base is conflict-free.
  local rc=0; "$DISPATCH" pbranch "$repo" "$PBRANCH" --base "$REPO_BASE" >/dev/null || rc=$?
  [ "$rc" = 0 ] || die "$name: origin/$REPO_BASE does not merge into $PBRANCH (conflict) — resolve it in $pwt, then promote again"
  git -C "$repo" fetch --quiet origin "$REPO_BASE"
  if [ "$(git -C "$repo" rev-list --count "origin/$REPO_BASE..$REPO_BASE")" != 0 ] && [ "$(git -C "$repo" rev-list --count "$REPO_BASE..origin/$REPO_BASE")" != 0 ]; then
    die "$name local $REPO_BASE has diverged from origin — reconcile by hand"
  fi
  git -C "$repo" merge --ff-only --quiet "origin/$REPO_BASE" 2>/dev/null || true
  if git -C "$repo" merge-base --is-ancestor "$PBRANCH" "$REPO_BASE"; then log "$name: nothing to promote"; return 0; fi
  pre="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" merge --no-ff --no-edit -m "merge: $PBRANCH → $REPO_BASE ($PROGRAM)" "$PBRANCH" >&2 \
    || { git -C "$repo" merge --abort || true; die "$name: $PBRANCH does not merge into $REPO_BASE"; }
  sha="$(git -C "$repo" rev-parse --short HEAD)"
  "$DISPATCH" deps "$repo" "$pre" >&2 || true
  if [ "$PUSH" = 1 ]; then
    git -C "$repo" push --quiet origin "$REPO_BASE" || PUSH_FAILED="$PUSH_FAILED $name"
  fi
  git -C "$pwt" merge --ff-only --quiet "$REPO_BASE" 2>/dev/null && git -C "$pwt" push --quiet origin "$PBRANCH" 2>/dev/null || true
  log "✔ $name: $PBRANCH merged into $REPO_BASE @ $sha$( [ "$PUSH" = 1 ] && echo ', pushed')"
}

# keep_program_ledger — the ledger lines the program's hub sessions wrote on the program branch (committed or
# not) are appended to main's ledger, so removing the hub worktree never loses one.
keep_program_ledger() {
  [ -f "$HUB_WT/metrics/ledger.jsonl" ] || return 0
  hub_python - "$HUB_WT/metrics/ledger.jsonl" "$HUB_DIR/metrics/ledger.jsonl" <<'PY' || true
import sys
src, dst = sys.argv[1], sys.argv[2]
have = set(open(dst, encoding='utf-8').read().splitlines()) if __import__('os').path.exists(dst) else set()
new = [l for l in open(src, encoding='utf-8').read().splitlines() if l.strip() and l not in have]
if new:
    with open(dst, 'a', encoding='utf-8') as fh:
        fh.write('\n'.join(new) + '\n')
PY
}

# teardown_program <repos> — the program is finished (every feature closed or parked): remove the program
# worktrees of the repos and the hub and delete program/<name> locally and on origin. A branch that is not
# wholly in its base branch is kept (worktree too) with a warning — nothing unmerged is ever deleted. With
# --no-push the origin branches are kept: the base branches were not pushed, so they would be the only copy.
teardown_program() {
  local r pwt base kept=""
  for r in $1 "$HUB_DIR"; do
    if [ "$r" = "$HUB_DIR" ]; then pwt="$HUB_WT"; base="$HUB_BASE"; keep_program_ledger
    else pwt="$(dirname "$r")/$(basename "$r")-worktrees/program-$SLUG"; base="$REPO_BASE"; fi
    git -C "$r" show-ref --verify --quiet "refs/heads/$PBRANCH" || { git -C "$r" worktree prune 2>/dev/null || true; continue; }
    if ! git -C "$r" merge-base --is-ancestor "$PBRANCH" "$base"; then
      kept="$kept $(basename "$r")"; log "WARNING: $(basename "$r"): $PBRANCH has commits not in $base — worktree and branch kept"; continue
    fi
    [ -d "$pwt" ] && { git -C "$r" worktree remove --force "$pwt" 2>/dev/null || log "WARNING: could not remove $pwt"; }
    git -C "$r" worktree prune 2>/dev/null || true
    rmdir "$(dirname "$pwt")" 2>/dev/null || true   # the <repo>-worktrees/ folder, when this was its last worktree
    git -C "$r" branch -D "$PBRANCH" >/dev/null 2>&1 || true
    if [ "$PUSH" = 1 ]; then
      git -C "$r" push --quiet origin --delete "$PBRANCH" 2>/dev/null || log "WARNING: $(basename "$r"): could not delete origin/$PBRANCH"
    fi
    log "✔ $(basename "$r"): $PBRANCH worktree removed, branch deleted$( [ "$PUSH" = 1 ] && echo ' (local and origin)' || echo ' (local; origin kept: --no-push)')"
  done
  [ -z "$kept" ] || log "program branch kept in:$kept — merge it into the base by hand, then delete it"
}

cmd_promote() {
  local a dry=0
  PUSH_FAILED=""
  for a in "$@"; do case "$a" in --no-push) PUSH=0 ;; --dry-run) dry=1 ;; *) die "Usage: scripts/program.sh promote <program> [--no-push] [--dry-run]" ;; esac; done
  [ -d "$HUB_WT" ] || die "$PROGRAM has no program branch — nothing to promote"
  [ -z "$(supervisor_pid)" ] || die "a run of $PROGRAM is going — promote at its checkpoint"
  local n approved="" pending=""
  for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
    case "$(pstate "$n")" in approved) approved="$approved $n" ;; cascaded|applied|checked|merged|built) pending="$pending #$n" ;; esac
  done
  [ -z "$pending" ] || die "the program branch holds features that are not approved:$pending — the merge would carry them into $REPO_BASE. Approve or discard them first."
  [ -n "$approved" ] || die "no approved feature to promote"
  local repos="" r
  for r in $("$STACK" repos | awk -F'|' '$3=="code" {print $4}' | sort -u); do
    git -C "$r" show-ref --verify --quiet "refs/heads/$PBRANCH" && repos="$repos $r"
  done
  if [ "$dry" = 1 ]; then
    printf 'DRY RUN — promote %s: features%s\n' "$PROGRAM" "$approved"
    for r in $repos; do printf '  %s: merge %s → %s%s, then back\n' "$(basename "$r")" "$PBRANCH" "$REPO_BASE" "$( [ "$PUSH" = 1 ] && echo ' + push')"; done
    printf '  hub: merge %s → %s + push, then the close-out of each approved feature (close-loop, program mode)\n' "$PBRANCH" "$HUB_BASE"
    printf '  when every feature is then closed: archive the program, remove the %s worktrees and delete the branch%s\n' "$PBRANCH" "$( [ "$PUSH" = 1 ] && echo ' (local and origin)' || echo ' (local only)')"
    return 0
  fi
  hub_main_check
  [ -z "$(git -C "$HUB_DIR" status --porcelain --untracked-files=no)" ] || die "the hub's main checkout has uncommitted changes — commit them first"
  preflight
  # 1. Repos.
  for r in $repos; do promote_repo "$r"; done
  # 2. Hub: the program branch (specs reconciled, feature files, prompts, Decisions log) into main.
  hub_commit "program $SLUG: before promote"
  ensure_hub_branch
  git -C "$HUB_DIR" fetch --quiet origin "$HUB_BASE"
  git -C "$HUB_DIR" merge --ff-only --quiet "origin/$HUB_BASE" || die "the hub's $HUB_BASE has diverged from origin — scripts/instance.sh sync, then promote again"
  git -C "$HUB_DIR" merge --no-ff --no-edit -m "merge: $PBRANCH → $HUB_BASE ($PROGRAM:$approved)" "$PBRANCH" >&2 \
    || { git -C "$HUB_DIR" merge --abort || true; die "the hub's $PBRANCH does not merge into $HUB_BASE"; }
  if [ "$PUSH" = 1 ]; then git -C "$HUB_DIR" push --quiet origin "$HUB_BASE" || PUSH_FAILED="$PUSH_FAILED hub"; fi
  git -C "$HUB_WT" merge --ff-only --quiet "$HUB_BASE" 2>/dev/null && git -C "$HUB_WT" push --quiet origin "$PBRANCH" 2>/dev/null || true
  # 3. Services back on the main checkouts.
  # shellcheck disable=SC2046
  "$STACK" restart $(program_services) >&2 || log "WARNING: restart the program services by hand (scripts/stack.sh restart ...)"
  # 4. Close out each approved feature on main: record the merges, then the close-loop skill (program mode).
  READ_DIR="$HUB_DIR"; PFILE="$PROGRAM_FILE"; PLAN="$(plan)"
  local name p req base
  for n in $approved; do
    name="$(field "$(row_of "$n")" 2)"
    for p in $(prompts_of "$n"); do (cd "$HUB_DIR" && scripts/dispatch.sh merge "$p" --via "$PBRANCH" >&2) || die "could not record the merge of $p"; done
    req="$(new_request close "$name")"
    cat > "$req" <<EOF
Use the \`close-loop\` skill in PROGRAM MODE — PROMOTE — for FEATURE-$name (feature #$n of $PROGRAM).

The product owner approved every prompt of this feature at a stage checkpoint (\`scripts/program.sh approve\`) — they are Verified — and promoted the program: each prompt's branch reached the base branch through $PBRANCH, and the runner recorded a Merged entry in each prompt's run report. The specs were reconciled on the program branch when the feature was built.

So: skip §0's verify and §1's merges (run only \`scripts/dispatch.sh clean\` — never --force). §2: re-check the drift only for what changed after the reconcile (feedback rounds: the run report's entries after "Merged into program" #1) and fix it in the spec. Then §4 to §11 as written.
EOF
    log "▶ #$n $name — close-out ($MODEL_STANDARD, Standard)"
    hub_session close "$name" "$MODEL_STANDARD" "$req" || true
    report_session "${req%.request.md}" "#$n close-out"
    PLAN="$(plan)"
    [ "$(pstate "$n")" = closed ] || die "#$n was NOT closed (see the report above). Stopped: the features after it were not touched."
  done
  refresh_derived
  if ! printf '%s\n' "$PLAN" | awk -F'|' '$6!="closed" && $6!="parked"{f=1} END{exit !f}'; then
    cmd_archive "$PROGRAM" || log "WARNING: could not archive $PROGRAM — run scripts/program.sh archive $PROGRAM"
    # 5. The program is finished: its branches and worktrees go (a later stage would have needed them).
    teardown_program "$repos"
  fi
  printf '\n'; [ -f "$PROGRAM_FILE" ] && cmd_status
  printf '\nPromoted:%s. The close-out is in the working tree of the hub: review and commit it (spec, STATUS.md, LOCKS.md, archive).\n' "$approved"
  [ -z "$PUSH_FAILED" ] || die "PUSH FAILED for:$PUSH_FAILED — the merges are local only; push by hand"
}

cmd_discard() {
  local del=0 dry=0 reason="" want=0 a
  for a in "$@"; do
    if [ "$want" = 1 ]; then reason="$a"; want=0; continue; fi
    case "$a" in --delete) del=1 ;; --dry-run) dry=1 ;; --reason) want=1 ;; --reason=*) reason="${a#*=}" ;; *) die "Usage: scripts/program.sh discard <program> [--delete] [--reason \"<why>\"] [--dry-run]" ;; esac
  done
  reason="${reason:-discarded by the product owner}"
  [ -z "$(supervisor_pid)" ] || die "a run of $PROGRAM is going — stop it first (kill $(supervisor_pid))"
  local n name ps feats="" repos="" r p
  for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
    ps="$(pstate "$n")"; name="$(field "$(row_of "$n")" 2)"
    case "$ps" in closed|parked) continue ;; esac
    [ -f "$READ_DIR/Features/FEATURE-$name.md" ] || [ -f "$HUB_DIR/Features/FEATURE-$name.md" ] || [ -n "$(prompts_of "$n")" ] || continue
    feats="$feats $n"
  done
  for r in $("$STACK" repos | awk -F'|' '$3=="code" {print $4}' | sort -u); do
    git -C "$r" show-ref --verify --quiet "refs/heads/$PBRANCH" && repos="$repos $r"
  done
  printf '%s %s — un-promoted features:%s\n' "$( [ "$dry" = 1 ] && echo 'DRY RUN discard' || echo 'Discarding')" "$PROGRAM" "${feats:- none}"
  for n in $feats; do
    name="$(field "$(row_of "$n")" 2)"
    printf '  #%s %s → Features/Staled/ (%s); lock released%s\n' "$n" "$name" "$reason" "$(grep -qi "| *[0-9]* *| *$(feature_title "$n") *|" "$HUB_DIR/STATUS.md" 2>/dev/null && echo '; STATUS row → ⏸ Staled (number kept)')"
    for p in $(prompts_of "$n"); do printf '     %s: worktree removed, branch %s\n' "$p" "$( [ "$del" = 1 ] && echo deleted || echo kept)"; done
  done
  for r in $repos; do printf '  %s: %s worktree removed, branch %s\n' "$(basename "$r")" "$PBRANCH" "$( [ "$del" = 1 ] && echo 'deleted (local and origin)' || echo kept)"; done
  printf '  hub: %s worktree removed, branch %s; %s, its specs and every base branch untouched\n' "$PBRANCH" "$( [ "$del" = 1 ] && echo 'deleted (local and origin)' || echo kept)" "$HUB_BASE"
  [ "$dry" = 1 ] && return 0

  hub_main_check
  # Services off the worktrees before they go.
  # shellcheck disable=SC2046
  "$STACK" restart $(program_services) >&2 || true
  keep_program_ledger
  local f src dst
  for n in $feats; do
    name="$(field "$(row_of "$n")" 2)"
    for p in $(prompts_of "$n"); do
      f="$READ_DIR/Prompts/$p.md"; r="$(repo_path_of "$f")"
      local b wt; b="$(header "$f" Branch)"; wt="$(dirname "$r")/$(basename "$r")-worktrees/$(printf '%s' "$b" | tr '/' '-')"
      [ -d "$wt" ] && { git -C "$r" worktree remove --force "$wt" 2>/dev/null || true; }
      git -C "$r" worktree prune 2>/dev/null || true
      [ "$del" = 1 ] && { git -C "$r" branch -D "$b" >/dev/null 2>&1 || true; }
    done
    src="$READ_DIR/Features/FEATURE-$name.md"; [ -f "$src" ] || src="$HUB_DIR/Features/FEATURE-$name.md"
    dst="$HUB_DIR/Features/Staled/FEATURE-$name.md"
    mkdir -p "$HUB_DIR/Features/Staled"
    { printf '> **Staled %s** — discarded with `%s`: %s.%s\n\n' "$(today)" "$PBRANCH" "$reason" "$( [ "$del" = 1 ] || echo " The built version (prompts, run reports, specs) is kept on branch $PBRANCH.")"; cat "$src"; } > "$dst.tmp"
    mv "$dst.tmp" "$dst"
    [ -f "$HUB_DIR/Features/FEATURE-$name.md" ] && git -C "$HUB_DIR" rm --quiet "Features/FEATURE-$name.md"
    git -C "$HUB_DIR" add "Features/Staled/FEATURE-$name.md"
    stale_status_row "$n"
    "$LOCK" release "$name" --no-push >/dev/null 2>&1 || log "WARNING: could not release the lock of $name"
  done
  for r in $repos; do
    local pwt; pwt="$(dirname "$r")/$(basename "$r")-worktrees/program-$SLUG"
    [ -d "$pwt" ] && { git -C "$r" worktree remove --force "$pwt" 2>/dev/null || true; }
    git -C "$r" worktree prune 2>/dev/null || true
    if [ "$del" = 1 ]; then git -C "$r" branch -D "$PBRANCH" >/dev/null 2>&1 || true; git -C "$r" push --quiet origin --delete "$PBRANCH" 2>/dev/null || true; fi
  done
  [ -d "$HUB_WT" ] && { git -C "$HUB_DIR" worktree remove --force "$HUB_WT" 2>/dev/null || true; }
  git -C "$HUB_DIR" worktree prune
  if [ "$del" = 1 ]; then git -C "$HUB_DIR" branch -D "$PBRANCH" >/dev/null 2>&1 || true; git -C "$HUB_DIR" push --quiet origin --delete "$PBRANCH" 2>/dev/null || true; fi
  sset discarded "$(today) — $reason"; sdel stage
  READ_DIR="$HUB_DIR"; PFILE="$PROGRAM_FILE"; PLAN="$(plan)"
  printf '\n'; cmd_status
  printf '\nDiscarded. The Staled files, STATUS.md and LOCKS.md changes are in the hub working tree: review and commit them.\n'
}

feature_title() {  # feature_title <n> — the feature file's title ("# FEATURE — <title>")
  local name f; name="$(field "$(row_of "$1")" 2)"
  f="$READ_DIR/Features/FEATURE-$name.md"; [ -f "$f" ] || f="$HUB_DIR/Features/FEATURE-$name.md"
  sed -n '1s/^# [A-Z]* — //p' "$f" 2>/dev/null
}
stale_status_row() {  # stale_status_row <n> — the feature's STATUS.md row (claimed by the cascade, or 📋 reserved) → ⏸; the number stays
  local name title; name="$(field "$(row_of "$1")" 2)"; title="$(feature_title "$1")"
  hub_python - "$HUB_DIR/STATUS.md" "$title" "$PBRANCH" "$(feature_kind "$name")-$name" <<'PY'
import re, sys
p, title, pb, key = sys.argv[1], sys.argv[2].strip().lower(), sys.argv[3], sys.argv[4]
tok = re.compile(re.escape(key) + r'(?![A-Za-z0-9-])')
lines = open(p, encoding='utf-8').read().split('\n')
for i, l in enumerate(lines):
    c = [x.strip() for x in l.strip().strip('|').split('|')]
    if len(c) >= 3 and re.fullmatch(r'\d+[a-z]?', c[0]) and ((title and c[1].lower() == title) or ('📋' in l and tok.search(l))):
        lines[i] = l.replace('🔄', '⏸').replace('📋', '⏸')
        if 'Staled' not in lines[i]:
            lines[i] = re.sub(r'\|\s*$', '· ⏸ Staled — discarded with %s |' % pb, lines[i])
open(p, 'w', encoding='utf-8').write('\n'.join(lines))
PY
}

# ---------------------------------------------------------------------------
# number — STATUS.md numbers reserved for the whole breakdown up front
# ---------------------------------------------------------------------------
feature_kind() {  # feature_kind <name> — FEATURE or BUG (a breakdown row may name a BUG- file)
  local d; for d in "$READ_DIR" "$HUB_DIR"; do [ -f "$d/Features/BUG-$1.md" ] && { echo BUG; return; }; done; echo FEATURE
}
reserve_numbers() {  # reserve_numbers — prints "<number> FEATURE-<name>" per feature not closed or parked
  local items="" n name svcs state kind title f tab; tab="$(printf '\t')"
  local total; total="$(printf '%s\n' "$PLAN" | grep -c .)"
  while IFS='|' read -r n name svcs _ _ state _; do
    [ -n "$n" ] || continue
    case "$state" in closed|parked) continue ;; esac
    kind="$(feature_kind "$name")"
    f="$READ_DIR/Features/$kind-$name.md"; [ -f "$f" ] || f="$HUB_DIR/Features/$kind-$name.md"
    title="$(sed -n '1s/^# [A-Za-z]* — //p' "$f" 2>/dev/null | tr -d '|')"
    [ -n "$title" ] || title="$(printf '%s' "$name" | tr '-' ' ' | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) substr($i,2)} 1')"
    [ "$kind" = BUG ] && case "$title" in '🐞 '*) ;; *) title="🐞 $title" ;; esac
    [ -n "$svcs" ] || die "#$n $name: the breakdown names no service from spechub.conf — cannot reserve its number"
    items="${items:+$items
}$kind-$name${tab}$title${tab}$svcs${tab}📋 planned — $PROGRAM #$n/$total · $kind-$name"
  done <<EOF
$PLAN
EOF
  [ -n "$items" ] || return 0
  printf '%s\n' "$items" | "$HUB_DIR/scripts/status.sh" reserve --label "$PROGRAM"
}
cmd_number() {
  [ $# -eq 0 ] || die "Usage: scripts/program.sh number <program>"
  local out; out="$(reserve_numbers)" || die "could not reserve the numbers (above)"
  [ -n "$out" ] || { log "every feature of $PROGRAM is closed or parked — nothing to number"; return 0; }
  local num key n name
  printf '%s\n' "$out" | while read -r num key; do
    name="${key#*-}"; n="$(field "$(row_of "$name")" 1)"
    printf '  #%-3s → STATUS.md #%s  %s\n' "$n" "$num" "$key"
  done
}

# ---------------------------------------------------------------------------
# archive — a closed program and its features in one folder
# ---------------------------------------------------------------------------
cmd_archive() {  # cmd_archive <program-arg> [--dry-run] — runs on the main checkout; does not need the program runnable
  local arg="$1"; shift
  local dry=0 a; for a in "$@"; do case "$a" in --dry-run) dry=1 ;; *) die "Usage: scripts/program.sh archive <program> [--dry-run]" ;; esac; done
  a="${arg%.md}"; a="$(basename "$a")"; case "$a" in PROGRAM-*) ;; *) a="PROGRAM-$a" ;; esac
  local moves; moves="$(hub_python - "$HUB_DIR" "$a" <<'PY'
import glob, os, re, sys
hub, prog = sys.argv[1], sys.argv[2]
imp = os.path.join(hub, 'Features', 'Implemented')
nested = glob.glob(os.path.join(imp, '*-' + prog, prog + '.md'))
if nested:
    sys.exit('%s is already archived in %s' % (prog, os.path.relpath(os.path.dirname(nested[0]), hub)))
src = next((p for p in (os.path.join(hub, 'Features', prog + '.md'), os.path.join(imp, prog + '.md')) if os.path.isfile(p)), None)
if not src:
    sys.exit('no %s.md in Features/ or Features/Implemented/' % prog)
text = open(src, encoding='utf-8').read()
# Members: the breakdown's feature files, plus any archived feature whose Program line names this program.
names = []
m = re.search(r'^## Feature breakdown\s*$(.*?)(?=^## |\Z)', text, re.M | re.S)
for line in (m.group(1).splitlines() if m else []):
    cells = [c.strip() for c in line.strip().strip('|').split('|')]
    f = re.search(r'((?:FEATURE|BUG)-[a-z0-9][a-z0-9-]*)', cells[1]) if len(cells) > 1 else None
    if f and re.fullmatch(r'\d+[a-z]?', cells[0]) and f.group(1) not in names:
        names.append(f.group(1))
line = re.compile(r'^\*\*Program:\*\*\s*`?' + re.escape(prog) + r'(?![A-Za-z0-9-])', re.M)
for d in sorted(glob.glob(os.path.join(imp, '[0-9]*', ''))):
    for f in glob.glob(os.path.join(d, '*.md')):
        b = os.path.basename(f)[:-3]
        if re.match(r'(FEATURE|BUG)-', b) and b not in names and line.search(open(f, encoding='utf-8').read()):
            names.append(b)
folders, missing = {}, []
for n in names:
    hits = [d for d in glob.glob(os.path.join(imp, '[0-9]*', n + '.md'))]
    if hits:
        folders[n] = os.path.dirname(hits[0])
    elif any(os.path.isfile(os.path.join(hub, 'Features', s, n + '.md')) for s in ('Staled', 'Superseded')):
        continue
    else:
        missing.append(n)
if missing:
    sys.exit('not every feature of %s is closed: %s' % (prog, ', '.join(missing)))
if not folders:
    sys.exit('%s has no closed feature to archive with it' % prog)
def num(d):
    k = os.path.basename(d).split('-', 1)[0]
    return (int(re.match(r'\d+', k).group(0)), k)
keys = sorted(num(d) for d in folders.values())
rng = keys[0][1] if keys[0] == keys[-1] else '%s-%s' % (keys[0][1], keys[-1][1])
dest = os.path.join(imp, '%s-%s' % (rng, prog))
print('DEST\t' + os.path.relpath(dest, hub))
print('MOVE\t%s\t%s' % (os.path.relpath(src, hub), os.path.relpath(os.path.join(dest, prog + '.md'), hub)))
for n, d in sorted(folders.items(), key=lambda kv: num(kv[1])):
    print('MOVE\t%s\t%s\t%s' % (os.path.relpath(d, hub), os.path.relpath(os.path.join(dest, os.path.basename(d)), hub), n))
PY
)" || die "archive refused (above)"
  local dest; dest="$(printf '%s\n' "$moves" | awk -F'\t' '$1=="DEST" {print $2}')"
  if [ "$dry" = 1 ]; then
    printf 'DRY RUN — %s → %s/\n' "$a" "$dest"
    printf '%s\n' "$moves" | awk -F'\t' '$1=="MOVE" {print "  git mv " $2 " " $3}'
    return 0
  fi
  mkdir -p "$HUB_DIR/$dest"
  local tab kind from to key pfile=""; tab="$(printf '\t')"
  while IFS="$tab" read -r kind from to key; do
    [ "$kind" = MOVE ] || continue
    git -C "$HUB_DIR" mv "$from" "$to" || die "git mv $from → $to failed"
    case "$to" in *.md) pfile="$HUB_DIR/$to" ;; esac
  done <<EOF
$moves
EOF
  # The program's Features derived line names each feature with its number and archive folder.
  hub_python - "$pfile" "$(printf '%s\n' "$moves" | awk -F'\t' '$1=="MOVE" && NF==4 {print $4 "\t" $3}')" <<'PY'
import os, re, sys
path = sys.argv[1]
pairs = [l.split('\t') for l in sys.argv[2].splitlines() if l.strip()]
parts = []
for name, folder in pairs:
    base = os.path.basename(folder)
    parts.append('#%s `%s` (closed — `%s/`)' % (base.split('-', 1)[0].lstrip('0') or '0', name, base))
line = '**Features derived:** ' + ', '.join(parts)
text = open(path, encoding='utf-8').read()
new = re.sub(r'^\*\*Features derived:\*\*.*$', lambda _: line, text, count=1, flags=re.M)
if new != text:
    open(path, 'w', encoding='utf-8').write(new)
PY
  git -C "$HUB_DIR" add -- "$pfile"
  log "archived $a and its features in $dest/ (staged, not committed)"
}

# ---------------------------------------------------------------------------
# status — the board (both modes)
# ---------------------------------------------------------------------------
cmd_status() {
  local status; status="$(grep -m1 '^\*\*Status:\*\*' "$PFILE" | sed 's/^\*\*Status:\*\*[[:space:]]*//')"
  printf '%s — %s\n' "$PROGRAM" "${status:-no Status line}"
  local pid; pid="$(supervisor_pid)"
  printf 'Program branch: %s %s\n' "$PBRANCH" "$( [ -d "$HUB_WT" ] && echo "(hub worktree ${HUB_WT})" || echo '(not created yet)')"
  [ -n "$(sget stage)" ] && printf 'Stage: %s (started %s)%s\n' "$(sget stage)" "$(sget stage_started)" "$( [ -n "$pid" ] && echo "  — RUNNING, pid $pid (tail -f ${STATE_DIR#$HUB_DIR/}/run.log)")"
  [ -n "$(sget stopped)" ] && [ -z "$pid" ] && printf 'Last run STOPPED: %s\n' "$(sget stopped)"
  [ -n "$(stages_line)" ] && printf 'Default stages: %s\n' "$(stages_line)"
  printf '\n%-4s %-34s %-9s %-36s %s\n' "#" "FEATURE" "TIER" "STATE" "DETAIL"
  local n name tier detail
  while IFS='|' read -r n name _ _ tier _ detail _ _; do
    printf '%-4s %-34s %-9s %-36s %s\n' "$n" "$name" "$tier" "$(state_label "$(pstate "$n")")" "$detail"
  done <<EOF
$PLAN
EOF
  printf '\nNext:\n'
  if [ -n "$pid" ]; then printf '  a run is going — wait for its checkpoint (desktop notification)\n'; return 0; fi
  local built="" approved="" mid="" todo=""
  for n in $(printf '%s\n' "$PLAN" | cut -d'|' -f1); do
    case "$(pstate "$n")" in
      built) built="$built $n" ;; approved) approved="$approved $n" ;;
      cascaded|applied|checked|merged) mid="$mid $n" ;; todo|designed) todo="$todo $n" ;;
    esac
  done
  [ -n "$mid" ] && printf '  resume     %s stopped mid-way → scripts/program.sh run %s%s\n' "$(hashes "$mid")" "$PROGRAM" "$( [ -n "$(sget stage)" ] && echo " $(sget stage)")"
  if [ -n "$built" ]; then
    printf '  CHECKPOINT %s → verify (report: %s/checkpoint.md), then\n' "$(hashes "$built")" "${STATE_DIR#$HUB_DIR/}"
    printf '             scripts/program.sh feedback %s [<n>] "<notes>"   or   scripts/program.sh approve %s%s\n' "$PROGRAM" "$PROGRAM" "$built"
  fi
  [ -n "$approved" ] && [ -z "$built$mid" ] && printf '  promote    %s approved → scripts/program.sh promote %s   (or keep building: run the next stage)\n' "$(hashes "$approved")" "$PROGRAM"
  if [ -n "$todo" ] && [ -z "$built$mid" ]; then
    local ready=""
    for n in $todo; do
      local ok=1 d
      for d in $(field "$(row_of "$n")" 4 | tr ',' ' '); do case "$(pstate "$d")" in closed|approved) ;; *) case " $ready " in *" $d "*) ;; *) ok=0 ;; esac ;; esac; done
      [ "$ok" = 1 ] && ready="$ready $n"
    done
    [ -n "$ready" ] && printf '  run        %s can be built → scripts/program.sh run %s%s   (--dry-run first)\n' "$(hashes "$ready")" "$PROGRAM" "$ready"
  fi
  if ! printf '%s\n' "$PLAN" | awk -F'|' '$6!="closed"{f=1} END{exit !f}'; then
    printf '  every feature is closed → scripts/program.sh archive %s (program + features into one Implemented/ folder), then tick its Lifecycle\n' "$PROGRAM"
  fi
  return 0
}

# ---------------------------------------------------------------------------

usage() { sed -n '2,/^# Compatible/p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

legacy_guard() {
  [ ! -d "$HUB_WT" ] || die "$PROGRAM runs staged (its program branch exists: $HUB_WT) — use run / feedback / approve / promote, not $1"
}

cmd="${1:-}"; [ $# -ge 2 ] || usage
shift
if [ "$cmd" = archive ]; then cmd_archive "$@"; exit $?; fi
resolve_program "$1"; shift
PLAN="$(plan)" || exit 1
case "$cmd" in
  status)    cmd_status ;;
  number)    cmd_number "$@" ;;
  run)       case " $* " in *" --dry-run "*) ;; *) preflight ;; esac; cmd_run "$@" ;;
  feedback)  preflight; cmd_feedback "$@" ;;
  approve)   cmd_approve "$@" ;;
  promote)   cmd_promote "$@" ;;
  discard)   cmd_discard "$@" ;;
  derive)    legacy_guard derive;    preflight; cmd_derive "$@" ;;
  implement) legacy_guard implement; preflight; cmd_implement "$@" ;;
  close)     legacy_guard close;     preflight; cmd_close "$@" ;;
  *) usage ;;
esac
