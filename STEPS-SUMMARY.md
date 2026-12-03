# SpecHub Steps — Quick Summary

**Last Updated:** 2026-11-10

One-page cheat sheet for the workflow. Authoritative detail stays in `WORKFLOW.md` (process) and `AGENTS.md` (routing); the tier → model mapping lives in `spechub.conf` (`MODEL_LIGHT` / `MODEL_STANDARD` / `MODEL_ADVANCED`).

**Legend** — *New session*: start a fresh session in the hub and end it when the step's files are on disk (one step per session). *Head decision*: no session — the human decides or runs a script.

| Step | What it does | New session or head decision | Model |
|---|---|---|---|
| **0 — Bootstrap** (`bootstrap-specs`) | Once per project: `scripts/bootstrap.sh init` detects repos and writes `spechub.conf` + fact sheets; the skill forks one `spec-writer` per service and assembles the specs, overview, `CONVENTIONS.md`, `STATUS.md`, `repo-instructions/`. | New session (forks one `spec-writer` per service) | Standard |
| **1 — Design** | `scripts/lock.sh intend` first, then write `Features/FEATURE-{name}.md` (or `BUG-{name}.md`). No spec or code edits. Code recon via `Explore` subagents. | New session — must not inherit another feature's context | **Advanced** |
| **2 — Cascade, Prompt & Dispatch** (`implement-feature`) | One pass, no stop between parts: 2a `scripts/status.sh claim` + `lock.sh claim`, cascade the feature into the spec / module files and add the `STATUS.md` row; 2b re-read the cascaded spec from disk and generate `Prompts/PROMPT-{service}-{feature}.md`; 2c fork `dispatch-prompts` — the gate (`scripts/dispatch.sh check`), then `run --all --wait`: one worktree + detached headless session per prompt, all in parallel, flipped to `Applied`, services restarted from the worktrees. | New session; 2c forked into the `hub-ops` subagent (the session only gets its report) | Standard |
| **2.5 — Implementation runs** | Each prompt implemented headlessly inside its own worktree of the target repo. Not a hub session; never run in a repo's main checkout. | Dispatched automatically by 2c | Per the prompt header (Light by default) |
| **3 — Verify & Fix** (`dispatch-prompts` for the fixes) | Exercise the restarted services in implementation order. Accepted → name the prompt in the Step 4 request. Rejected → a Step 3 session records it (`verify --fail`) and resumes the prompt's headless session (`resume`). | **Head decision** — human only; no skill decides it. A fix is a new session forked into `hub-ops` | — (fix runs: per the prompt header) |
| **4 — Close the Loop** (`close-loop`) | Records the verifications, merges each branch into the base branch and pushes, reconciles the specs to the built state, flips `STATUS.md`, adds the changelog entry, re-renders metrics, archives feature file + prompts, syncs repo instructions, releases the locks. | New session naming the verified prompts, forked into `hub-ops` | Standard |

## Off-cycle actions

| Action | New session or head decision | Model |
|---|---|---|
| Fix / follow-up on an in-flight prompt (`dispatch.sh resume`) | Same dispatched session, resumed — never a new run | Per the prompt header |
| Interactive debugging inside a worktree | Head decision — resume that session with your CLI (session ID is in the run report) | Per the prompt header |
| Question about what was just built | Resume the prompt's session | Per the prompt header |
| Staling or reviving a feature design | Head decision to stale; a revival starts a new Step 1 session (fresh `lock.sh intend`, re-validate against current specs) | Advanced (on revival) |
| Instance sync / stack ops (`instance.sh`, `stack.sh`, `test-portable.sh`) | Head decision — run by a human, never from a workflow step | — |
| Promoting a `bootstrap/OBSERVATIONS.md` entry into a template rule | Head decision between runs — a workflow step never edits its own contract | — |

**Design handoff.** A feature whose look was approved on a Claude Design canvas carries the canvas with it: Step 1 imports the board files into `Features/design/{name}/` and maps each board to its component files (`import-design` skill, `scripts/design.sh`); Step 2 re-checks the canvas version, puts the map in every frontend prompt (the gate requires it), copies the boards into each worktree as `.design/`, and runs a design review — a fresh read-only session whose findings go back to the implementing session — before you verify; Step 4 archives the folder with the feature. See `WORKFLOW.md` → Design Handoff.
