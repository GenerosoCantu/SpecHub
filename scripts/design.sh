#!/usr/bin/env bash
# scripts/design.sh — design handoff: the approved Claude Design canvas of a feature, kept in the hub
# and delivered to the implementing sessions (WORKFLOW.md → Design handoff).
#
#   scripts/design.sh import <feature> <dir> --url <canvas-url> --version <id> [--updated <iso>]
#                                      copy a downloaded canvas (the folder its project/ files were
#                                      saved to) into Features/design/<feature>/ and pin it: writes
#                                      design.json (link, version, date, one hash per file) and prints
#                                      the board table the feature file's Design Map starts from.
#                                      Importing again replaces the folder and says what changed;
#                                      exit 3 when a board was added or removed (the map needs a decision).
#                                      Records the canvas's activity in the metrics ledger (--updated:
#                                      its last-edit time, UTC ISO, from the artifact listing)
#   scripts/design.sh status <feature>   the pin and the board table
#   scripts/design.sh check <feature>    folder untouched since the import, feature file pinned to it,
#                                      every board mapped or declared not built, every mapped board in
#                                      a prompt's Design Reference (exit 1 names what is wrong);
#                                      `scripts/dispatch.sh check` runs it for every design a prompt names
#   scripts/design.sh stage <feature> <dir>      copy the folder to <dir>/.design (called by dispatch.sh)
#   scripts/design.sh archive <feature> <folder> move it to <folder>/design at close-out (git mv)
#   scripts/design.sh list               every imported design
#
# The download is the one step a script cannot do: the canvas is private to its owner, so a session
# pulls its files with the artifact tool (the import-design skill). Everything after that is here.
# The design files are never edited in the hub — a change is made on the canvas and imported again.

set -euo pipefail
HUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export HUB_DIR
# shellcheck disable=SC1091
. "$HUB_DIR/scripts/python.sh"

case "${1:-}" in
  import|status|check|stage|archive|list)
    hub_python "$HUB_DIR/scripts/design.py" "$@" ;;
  *) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
