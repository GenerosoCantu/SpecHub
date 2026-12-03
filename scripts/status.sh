#!/usr/bin/env bash
# scripts/status.sh — STATUS.md feature numbers, safe across several instances of the stack.
#
#   scripts/status.sh claim "<Feature name>" <service>... [--feature FEATURE-<name>] [--note "<one line>"] [--no-push]
#                                    Step 2a: take the next free number and add the feature's In Flight
#                                    row (each service 🔄), as its own commit pushed to origin. Prints
#                                    the number on stdout. Idempotent: a name already on the board
#                                    prints its number and changes nothing. A number a program reserved
#                                    (a 📋 Planned row, found by its name or by --feature) is taken over:
#                                    the row gets this name, services and note, each service 🔄.
#   scripts/status.sh reserve --label "<what>" [--no-push] < items
#                                    reserve a block of numbers in ONE commit pushed to origin (contiguous
#                                    unless another instance claims in between). stdin: one item per line,
#                                    "FEATURE-<name><TAB><Feature name><TAB><svc>,<svc><TAB><note>". Each
#                                    becomes a 📋 Planned In Flight row whose note carries FEATURE-<name>.
#                                    Idempotent: an item already on the board (by that token or name) keeps
#                                    its number. Prints "<number> FEATURE-<name>" per item. Called by
#                                    scripts/program.sh number / run / derive, never by hand.
#   scripts/status.sh next           print the next free number (this checkout and the last fetch of origin)
#   scripts/status.sh check          fail when two rows share a number, here or against the last fetch
#                                    of origin (a claim made offline, or an old-style hand-numbered row)
#
# Why a push: every instance of the stack (another folder, another laptop) has its own STATUS.md, so
# "max + 1" alone gives two instances the same number. Origin is the one place they share, and a push
# is atomic: the claim fetches origin, fast-forwards the hub, writes the row, commits STATUS.md alone and
# pushes. A rejected push means another instance claimed first — the commit is undone and the claim
# retried on top of theirs. Run it FIRST in Step 2a, before any spec edit: the fast-forward must not
# meet a half-written cascade. --no-push (or a hub with no origin) writes the row without committing;
# `check` then catches a collision when the hubs meet.
#
# Metrics are keyed by the feature slug, not this number (scripts/metrics.py resolves the number at
# render time), so a renumbered row re-labels the board and moves no cost.

set -euo pipefail
HUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The coordination checkout: STATUS.md numbers and LOCKS.md rows live on the hub's MAIN checkout, never on
# a program branch — they are pushed to the current branch's origin, and only the main branch is shared by
# every instance. Run from a hub worktree (the staged program runner's <hub>-worktrees/program-<name>), this
# script edits and pushes the main checkout's copy. HUB_COORD_DIR overrides the lookup.
coord_dir() {
  [ -n "${HUB_COORD_DIR:-}" ] && { (cd "$HUB_COORD_DIR" && pwd); return; }
  local common; common="$(cd "$HUB_DIR" && git rev-parse --git-common-dir 2>/dev/null)" || { echo "$HUB_DIR"; return; }
  case "$common" in /*) ;; *) common="$HUB_DIR/$common" ;; esac
  case "$(basename "$common")" in .git) (cd "$(dirname "$common")" && pwd) ;; *) echo "$HUB_DIR" ;; esac
}
COORD_DIR="$(coord_dir)"
STATUS="$COORD_DIR/STATUS.md"
STACK="$HUB_DIR/scripts/stack.sh"
TRIES="${STATUS_CLAIM_TRIES:-5}"
# shellcheck disable=SC1091
. "$HUB_DIR/scripts/python.sh"

log() { printf '[status] %s\n' "$*" >&2; }
die() { printf '[status] ERROR: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

[ -f "$STATUS" ] || die "STATUS.md not found in $COORD_DIR"
g() { git -C "$COORD_DIR" "$@"; }

# rows <file> — "number|name" for every numbered table row (both In Flight and Shipped)
rows() { LC_ALL=C sed -nE 's/^\|[[:space:]]*([0-9]+)[[:space:]]*\|[[:space:]]*([^|]*[^|[:space:]])[[:space:]]*\|.*/\1|\2/p' "$1"; }
max_of() { cut -d'|' -f1 | sort -n | tail -1; }

branch() { g branch --show-current; }
has_origin() { g remote get-url origin >/dev/null 2>&1; }
# origin_status <file> — write origin's STATUS.md as of the last fetch; false when there is none
origin_status() {
  local b; b="$(branch)"; [ -n "$b" ] && has_origin || return 1
  g rev-parse --verify --quiet "refs/remotes/origin/$b" >/dev/null || return 1
  g show "origin/$b:./STATUS.md" > "$1" 2>/dev/null
}

cmd_next() {
  local tmp n m; tmp="$(mktemp)"
  has_origin && [ -n "$(branch)" ] && g fetch --quiet origin "$(branch)" 2>/dev/null || true
  n="$(rows "$STATUS" | max_of)"
  if origin_status "$tmp"; then m="$(rows "$tmp" | max_of)"; [ "${m:-0}" -le "${n:-0}" ] || n="$m"; fi
  rm -f "$tmp"
  echo $(( ${n:-0} + 1 ))
}

cmd_check() {
  local tmp bad=0 d n name theirs; tmp="$(mktemp)"
  d="$(rows "$STATUS" | cut -d'|' -f1 | sort -n | uniq -d)"
  for n in $d; do
    bad=1; log "#$n is used by: $(rows "$STATUS" | awk -F'|' -v n="$n" '$1==n {printf "%s%s", s, $2; s=" · "}')"
  done
  if origin_status "$tmp"; then
    # same number, different name: one instance claimed it offline while another pushed it
    while IFS='|' read -r n name; do
      theirs="$(rows "$tmp" | awk -F'|' -v n="$n" '$1==n {print $2; exit}')"
      [ -z "$theirs" ] || [ "$(printf '%s' "$theirs" | tr 'A-Z' 'a-z')" = "$(printf '%s' "$name" | tr 'A-Z' 'a-z')" ] && continue
      bad=1; log "#$n is '$name' here but '$theirs' on origin/$(branch)"
    done < <(rows "$STATUS")
  fi
  rm -f "$tmp"
  [ "$bad" = 0 ] || die "duplicate feature numbers — renumber the newer row(s) with 'scripts/status.sh next', then fix the number in that feature's prompts and changelog entry if they cite it"
  log "ok — every feature number is unique ($(rows "$STATUS" | wc -l | tr -d ' ') rows)"
}

# insert_row <number> <name> <note> <state-emoji> <service>... — first row of the In Flight table
insert_row() {
  local n="$1" name="$2" note="$3" mark="$4"; shift 4
  local cells="" s; for s in "$@"; do cells="${cells:+$cells · }\`$s\` $mark"; done
  ROW="| $n | $name | $cells | $note |" hub_python - "$STATUS" <<'PY'
import io, os, re, sys
p = sys.argv[1]; lines = io.open(p, encoding='utf-8').read().split('\n')
try:
    h = next(i for i, l in enumerate(lines) if re.match(r'^##\s+In Flight\b', l))
    sep = next(i for i in range(h + 1, len(lines)) if re.match(r'^\|\s*-{2,}', lines[i]))
except StopIteration:
    sys.exit('STATUS.md has no "## In Flight" table')
lines.insert(sep + 1, os.environ['ROW'])
io.open(p, 'w', encoding='utf-8').write('\n'.join(lines))
PY
}

# row_py <mode> <args> — STATUS.md row lookups and rewrites:
#   key <FEATURE-name>              number of the 📋 Planned row whose cells carry that token
#   planned <n>                     prints "yes" when row <n> is a 📋 Planned row
#   replace <n> <name> <note> <cells>  rewrite row <n>
row_py() {
  hub_python - "$STATUS" "$@" <<'PY'
import io, re, sys
p, mode, args = sys.argv[1], sys.argv[2], sys.argv[3:]
lines = io.open(p, encoding='utf-8').read().split('\n')
ROW = re.compile(r'^\|\s*(\d+[a-z]?)\s*\|')
def tok(k):
    return re.compile(re.escape(k) + r'(?![A-Za-z0-9-])')
if mode == 'key':
    t = tok(args[0])
    for l in lines:
        m = ROW.match(l)
        if m and '📋' in l and t.search(l):
            print(m.group(1)); break
elif mode == 'planned':
    for l in lines:
        m = ROW.match(l)
        if m and m.group(1) == args[0]:
            print('yes' if '📋' in l else 'no'); break
elif mode == 'replace':
    n, name, note, cells = args
    for i, l in enumerate(lines):
        m = ROW.match(l)
        if m and m.group(1) == n:
            lines[i] = '| %s | %s | %s | %s |' % (n, name, cells, note); break
    io.open(p, 'w', encoding='utf-8').write('\n'.join(lines))
PY
}

# number_of_name <name> — the row number of that (case-insensitive) feature name
number_of_name() { rows "$STATUS" | awk -F'|' -v k="$(printf '%s' "$1" | tr 'A-Z' 'a-z')" 'tolower($2)==k {print $1; exit}'; }

# txn <apply-fn> [args] — the one way STATUS.md changes: fetch origin, fast-forward the hub, let <apply-fn>
# edit STATUS.md (it sets TXN_MSG when it changed something and TXN_OUT to what is printed), commit
# STATUS.md alone and push. A rejected push means another instance moved first: undo and retry on top.
PUSH=1
txn() {
  local fn="$1"; shift
  local b; b="$(branch)"
  if [ "$PUSH" = 1 ] && { [ -z "$b" ] || ! has_origin; }; then
    log "WARNING: hub has no origin remote or no branch — writing locally (scripts/status.sh check guards the merge)"; PUSH=0
  fi
  g diff --quiet HEAD -- STATUS.md 2>/dev/null \
    || die "STATUS.md has uncommitted changes — commit or discard them first: the claim commits STATUS.md alone"
  local try=0 behind ahead
  while :; do
    try=$((try + 1))
    if [ "$PUSH" = 1 ]; then
      g fetch --quiet origin "$b" \
        || die "cannot fetch origin/$b — fix the network, or rerun with --no-push to claim offline"
      if g rev-parse --verify --quiet "refs/remotes/origin/$b" >/dev/null; then
        behind="$(g rev-list --count "$b..origin/$b")"; ahead="$(g rev-list --count "origin/$b..$b")"
        if [ "$behind" != 0 ]; then
          [ "$ahead" = 0 ] || die "the hub has diverged from origin/$b ($ahead local, $behind remote commit(s)) — run scripts/instance.sh sync, then claim again"
          g merge --ff-only --quiet "origin/$b" \
            || die "cannot fast-forward the hub to origin/$b (uncommitted edits in the way?) — claim before editing specs"
          log "hub fast-forwarded to origin/$b ($behind commit(s))"
        fi
      fi
    fi
    TXN_MSG=""; TXN_OUT=""
    "$fn" "$@"
    if [ -z "$TXN_MSG" ]; then [ -z "$TXN_OUT" ] || printf '%s\n' "$TXN_OUT"; return 0; fi
    if [ "$PUSH" = 0 ]; then
      log "$TXN_MSG — written to STATUS.md, not committed (--no-push); run scripts/status.sh check after the hubs meet"
      printf '%s\n' "$TXN_OUT"; return 0
    fi
    g commit --quiet -m "$TXN_MSG" -- STATUS.md
    ahead="$(g rev-list --count "origin/$b..$b" 2>/dev/null || echo 1)"
    [ "$ahead" -le 1 ] || log "pushing $((ahead - 1)) earlier local hub commit(s) along with it"
    if g push --quiet origin "$b" 2>/dev/null; then
      log "$TXN_MSG (pushed to origin/$b)"; printf '%s\n' "$TXN_OUT"; return 0
    fi
    # Undo the commit and put STATUS.md back; it had no local edits before.
    g reset --quiet --soft HEAD~1
    g checkout HEAD -- STATUS.md
    g fetch --quiet origin "$b" 2>/dev/null || true
    [ "$(g rev-list --count "$b..origin/$b" 2>/dev/null || echo 0)" != 0 ] \
      || die "push to origin/$b failed and origin did not move (auth? protected branch?) — change undone; fix the push, or rerun with --no-push"
    [ "$try" -lt "$TRIES" ] || die "origin kept moving — $TRIES attempts lost the race; try again"
    log "origin moved meanwhile — retrying on top of it"
  done
}

check_services() {
  local known a; known=" $("$STACK" repos 2>/dev/null | cut -d'|' -f1 | tr '\n' ' ')"
  for a in "$@"; do case "$known " in *" $a "*) ;; *) die "unknown service '$a' — use a name from spechub.conf" ;; esac; done
}

apply_claim() {  # apply_claim <name> <note> <key> <service>...
  local name="$1" note="$2" key="$3"; shift 3
  local n cells="" s
  n="$(number_of_name "$name")"
  [ -n "$n" ] || [ -z "$key" ] || n="$(row_py key "$key")"
  if [ -n "$n" ] && [ "$(row_py planned "$n")" = yes ]; then
    for s in "$@"; do cells="${cells:+$cells · }\`$s\` 🔄"; done
    row_py replace "$n" "$name" "$note" "$cells"
    TXN_MSG="status: start #$n $name (reserved)"; TXN_OUT="$n"; return 0
  fi
  if [ -n "$n" ]; then log "'$name' is already on the board as #$n — nothing claimed"; TXN_OUT="$n"; return 0; fi
  n=$(( $(rows "$STATUS" | max_of) + 1 ))
  insert_row "$n" "$name" "$note" 🔄 "$@"
  TXN_MSG="status: claim #$n $name"; TXN_OUT="$n"
}

cmd_claim() {
  local name="" note="" key="" svcs=() a
  while [ $# -gt 0 ]; do
    case "$1" in
      --note) [ $# -ge 2 ] || die "--note needs a value"; note="$2"; shift 2 ;;
      --feature) [ $# -ge 2 ] || die "--feature needs a value"; key="$2"; shift 2 ;;
      --no-push) PUSH=0; shift ;;
      --*) die "unknown option $1" ;;
      *) if [ -z "$name" ]; then name="$1"; else svcs+=("$1"); fi; shift ;;
    esac
  done
  [ -n "$name" ] && [ ${#svcs[@]} -gt 0 ] || usage
  case "$name$note" in *'|'*) die "the name and note cannot contain '|'" ;; esac
  case "$key" in ''|FEATURE-*|BUG-*) ;; *) key="FEATURE-$key" ;; esac
  check_services "${svcs[@]}"
  txn apply_claim "$name" "$note" "$key" "${svcs[@]}"
}

apply_reserve() {  # apply_reserve <label> — items in RES_ITEMS
  local label="$1" key name svcs note n first="" last="" out=""
  while IFS="$(printf '\t')" read -r key name svcs note; do
    [ -n "$key" ] || continue
    n="$(row_py key "$key")"
    [ -n "$n" ] || n="$(number_of_name "$name")"
    if [ -z "$n" ]; then
      n=$(( $(rows "$STATUS" | max_of) + 1 ))
      # shellcheck disable=SC2046
      insert_row "$n" "$name" "$note" 📋 $(printf '%s' "$svcs" | tr ',' ' ')
      [ -n "$first" ] || first="$n"; last="$n"
    fi
    out="${out:+$out
}$n $key"
  done <<EOF
$RES_ITEMS
EOF
  TXN_OUT="$out"
  [ -z "$first" ] || TXN_MSG="status: reserve #$first$( [ "$first" = "$last" ] || echo "–#$last") for $label"
}

cmd_reserve() {
  local label=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --label) [ $# -ge 2 ] || die "--label needs a value"; label="$2"; shift 2 ;;
      --no-push) PUSH=0; shift ;;
      *) die "unknown option $1" ;;
    esac
  done
  [ -n "$label" ] || die "reserve needs --label"
  RES_ITEMS="$(cat)"
  local key name svcs note
  while IFS="$(printf '\t')" read -r key name svcs note; do
    [ -n "$key" ] || continue
    case "$key" in FEATURE-*|BUG-*) ;; *) die "reserve: '$key' is not FEATURE-<name> or BUG-<name>" ;; esac
    [ -n "$name" ] && [ -n "$svcs" ] || die "reserve: $key needs a name and at least one service"
    case "$name$note" in *'|'*) die "reserve: the name and note cannot contain '|'" ;; esac
    case "$note" in *"$key"*) ;; *) die "reserve: the note of $key must carry the token $key" ;; esac
    # shellcheck disable=SC2046
    check_services $(printf '%s' "$svcs" | tr ',' ' ')
  done <<EOF
$RES_ITEMS
EOF
  # Everything already numbered: print the numbers without touching git (STATUS.md may be dirty mid close-out).
  local n out="" all=1
  while IFS="$(printf '\t')" read -r key name svcs note; do
    [ -n "$key" ] || continue
    n="$(row_py key "$key")"; [ -n "$n" ] || n="$(number_of_name "$name")"
    [ -n "$n" ] || { all=0; break; }
    out="${out:+$out
}$n $key"
  done <<EOF
$RES_ITEMS
EOF
  if [ "$all" = 1 ]; then printf '%s\n' "$out"; return 0; fi
  txn apply_reserve "$label"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  claim) cmd_claim "$@" ;;
  reserve) cmd_reserve "$@" ;;
  next)  cmd_next ;;
  check) cmd_check ;;
  *) usage ;;
esac
