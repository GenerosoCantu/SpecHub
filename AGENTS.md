# SpecHub — Agent Instructions

> This is the canonical instruction file for every coding agent working in this workspace. Codex, GitHub Copilot and most agents read `AGENTS.md` directly; Claude Code imports it through `CLAUDE.md` (`@AGENTS.md`); `.github/copilot-instructions.md` points here. Edit only this file.

## Purpose

This workspace is a specification and prompt hub, not an application codebase. Treat the markdown documents here as the source of truth for platform behavior, contracts, workflow, and implementation handoff.

Service repositories must not become alternate sources of truth. After implementation, the authoritative state must be reconciled back into this workspace.

## Services

The service repos, their identifiers and their specs. Maintained by `scripts/bootstrap.sh` from `spechub.conf` — do not edit the table by hand (`scripts/bootstrap.sh services` refreshes it). Repo paths are relative to `REPOS_ROOT` (`scripts/stack.sh root` prints the resolved folder), so the table holds for every instance of the stack.

<!-- services:start -->
_No services yet — run `scripts/bootstrap.sh init <repos-root>` (WORKFLOW.md Step 0)._
<!-- services:end -->

## Core Rules

- Always read the relevant spec file(s) before answering questions or generating output.
- Do not invent names, routes, DTOs, schema fields, state slice names, or workflow steps.
- Prefer the exact naming and contracts already written in the specs.
- If a task affects process, prompt generation, feature lifecycle, or spec reconciliation, read `WORKFLOW.md` first.
- If a task affects system-wide behavior, read `00-architecture-overview.md` first.
- For shared conventions (API naming, entities, storage, env vars, logging, code organization), read `CONVENTIONS.md` — do not load the full overview just for conventions.
- For feature status, read `STATUS.md` — do not load the full overview just for status.
- If a task affects a specific service, read that service spec first (see "Split specs" below).
- If the task is ambiguous about which spec applies, identify the relevant spec(s) before producing output.

## Context Budget

Token spend is dominated by sessions in this workspace, not by the dispatched implementation runs (see `WORKFLOW.md` → Context Budget). These rules are mandatory:

- **One workflow step per session.** Bootstrap, design, cascade & prompt & dispatch, verify & fix, and close-out each start a fresh session; the skills end by telling you to stop. Never chain steps in one session — the dispatch (2c) is forked from the cascade session into `hub-ops`, not chained.
- **Model per step.** Three tiers — Light, Standard, Advanced — mapped to concrete models in `spechub.conf`. Design on Advanced; bootstrap and cascade, prompt & dispatch on Standard (2c forked into `hub-ops`); verify & fix and close-out on Standard, forked into the `hub-ops` subagent where the tool supports it.
- **Read only what the task needs.** When a skill is invoked, it lists its required reads — do not also open `WORKFLOW.md` or `00-architecture-overview.md`. Index files route to module files; never read a whole split spec.
- **Delegate code reading** in service repos to a read-only exploration subagent that returns a summary, when the tool has one.
- **Never edit a template, `SPEC-GUIDELINES.md` or `AGENTS.md` from inside a workflow step.** A step that rewrites its own contract cannot be compared to the previous run. Step 0 appends to `bootstrap/OBSERVATIONS.md`; promoting an observation into a rule is a human step between runs. Enforced in Claude Code by the `PreToolUse` hook (`scripts/guard.sh`), together with the never-open rule below; other tools follow it as a rule.
- **Never open `CHANGELOG.md`, `METRICS.md` or `metrics/ledger.jsonl`.** Add changelog entries with `scripts/changelog.sh add "<entry>"` (≤ 900 chars, one per feature, at close-out). The metrics files are written and read by `scripts/metrics.sh` — `report` prints the summary, `render` regenerates the board. An observability surface that costs context every session would defeat this budget.
- **Search scope.** Exclude `archive/`, `bootstrap/`, `Features/Implemented/`, `Features/Staled/` and `Features/design/` from repo-wide greps unless the task is about history. Never read a board file under `Features/design/` in a hub session other than the one importing it: the implementing session reads the boards, the hub only routes them.
- **Size caps.** Feature file ≤ 8 KB / 15 KB; prompt ≤ 8 KB / 12 KB; spec `Last updated` line ≤ ~200 chars naming the latest change only; module file 50–400 lines.

## Skills

The workflow steps are written as skills in `skills/` (Agent Skills format: one `SKILL.md` per skill). `.claude/skills`, `.github/skills` and `.codex/skills` are symlinks to that folder so Claude Code, Copilot and Codex all discover them. A tool that does not discover skills follows the same file as a checklist: open `skills/<name>/SKILL.md` and do what it says.

| Skill | Step | Runs as |
|---|---|---|
| `bootstrap-specs` | 0 | main session, Standard tier; forks one `spec-writer` per service |
| `import-design` | 1 (design handoff) | the Step 1 design session, Advanced tier; never forked |
| `implement-feature` (formerly `cascade-and-prompt`) | 2 (2a, 2b) | main session, Standard tier; forks `dispatch-prompts` for 2c |
| `dispatch-prompts` | 2c, 3 | `hub-ops` subagent (Claude Code `context: fork`; Copilot custom agent in `.github/agents/`); otherwise a fresh session |
| `close-loop` | 4 | same as dispatch-prompts; also invoked by the program runner in program mode (reconcile only, or promote) |
| `implement-program` | program stage (1–2c, staged) | the calling session; only checks the stage and starts `scripts/program.sh run` detached |

Subagent definitions live in `.claude/agents/` (canonical) with thin Copilot wrappers in `.github/agents/`.

## Split Specs

A service with many modules has a **split** spec to keep context small:

- `NN-{service}.md` is an **index file**; the content lives in the `NN-{service}/` directory.
- For any module task: read the index, the directory's `00-core.md` (plus `01-conventions.md` when env/config, constants or shared shapes are involved), and only the relevant module file(s).
- Never read every module file. Never re-add module content to the index files.
- New modules get their own file in the directory plus a row in the index File Map.

A service with few modules has a single `NN-{service}.md` — read it whole.

## Required Reads By Task

Use these routing rules every time.

### General questions about the platform
Read:
- `00-architecture-overview.md` (system-wide) or `CONVENTIONS.md` (conventions only)
- The relevant service spec (index + `00-core.md` + module file(s) for a split spec)

### Bootstrapping the hub from the repos (Step 0)
Use the `bootstrap-specs` skill after `scripts/bootstrap.sh init` has written `spechub.conf` and `bootstrap/facts/`. It forks one `spec-writer` subagent per service and assembles the overview, `CONVENTIONS.md`, `STATUS.md` and `repo-instructions/` from their reports.

### Designing a new feature or enhancement (Step 1)
Your first action, before reading a spec: post the design intent — `scripts/lock.sh intend <feature-name> <service-or-spec>...` with the kebab name the feature file will have and the services the design is expected to touch (coarse is fine; run it again when the design reveals more). It goes through origin like a feature number, so other instances see it. It is a notice, not a lock: it warns, never refuses. Report every overlap it prints to the user before designing (someone designing the same area, or a file held by a feature between cascade and close-out — a design against a held file must be re-validated once that hold is released). Then read:
- `WORKFLOW.md`
- `CONVENTIONS.md` and `STATUS.md`
- The relevant service spec (index + module file(s))

Then create or update `Features/FEATURE-{name}.md` (`templates/FEATURE-TEMPLATE.md`) before proposing implementation prompts. Cross-service features must declare an implementation order (see WORKFLOW.md Step 1).

**When the feature's look was designed on a Claude Design canvas** — in this session or before it — use the `import-design` skill as soon as the user calls the design final (or asks for the feature to be created from it), and again whenever they change it. The skill pulls the canvas's board files into `Features/design/{name}/` with the session's artifact tool and writes the feature file's Design line and Design Map; from there the flow carries the design to the implementing session by itself (`WORKFLOW.md` → Design Handoff). Never ask the user to export, copy or describe the design, and never restate its sizes, colours or spacing in the feature file. `scripts/design.sh check {name}` must pass before the session ends.

### Designing a program — several features that only make sense together (Step 1, program variant)
No intent is posted for a program (the derived features post theirs). Read `WORKFLOW.md` → Programs, `CONVENTIONS.md`, `STATUS.md`, and the index + `00-core.md` + relevant module file(s) of each spec the program touches. Create or polish `Features/PROGRAM-{name}.md` (`templates/PROGRAM-TEMPLATE.md`). Derive feature files only once its Open decisions are empty; each derived feature is designed in its own Step 1 session and carries `**Program:** PROGRAM-{name}`.
Once the program is Polished, its features are built by the staged program runner (`WORKFLOW.md` → Program runner): use the `implement-program` skill, which checks the stage (`scripts/program.sh run <program> <n>... --dry-run`), starts `scripts/program.sh run` **detached** and stops — the run never happens inside a session. The runner builds the stage with no person: per feature, in breakdown order, a headless design (open questions decided and written to the program's `## Decisions log`), cascade, build on the program branch `program/{name}`, agent check (prompt → `Agent-verified`), merge into the program branch, reconcile; then a checkpoint. `feedback`, `approve <n>...` (→ `Verified`), `promote` (program branch → base branch + close-out) and `discard` are the person's statements, typed in a terminal — never run them for the user. A stage ends early only at a hard stop (destructive data migration or production / a production database, anything that costs money, a spec lock held outside the program, an unresolvable merge conflict, a feature failing its check after the cap). The legacy `derive` / `implement` / `close` commands (one human gate per feature per step) still work for a program with no program branch.

### Fixing a bug in merged, closed work (Step 1, bug variant)
Post the intent first (`scripts/lock.sh intend <bug-name> <service>...`, as for a feature), read `WORKFLOW.md` → Bugs, then the relevant service spec (index + module file(s)). Create `Features/BUG-{name}.md` (`templates/BUG-TEMPLATE.md`), classed A (code diverges from spec — no spec edit) or B (spec wrong or silent — cascaded like an enhancement). A defect in a prompt that is still `Applied` is not a bug file: resume that prompt (`scripts/dispatch.sh resume`).

### Cascading a designed feature, generating its implementation prompts and dispatching them (Step 2)
Use the `implement-feature` skill. One session does all three parts in order, without stopping between them: 2a adds the `STATUS.md` row, holds every spec / module file it is about to edit (`scripts/lock.sh claim` — upgrades the design intent to a hold on the exact files; stops when another feature holds one) and cascades the feature file into them; 2b re-reads the cascaded spec from disk and generates the prompts from it, including the mandatory dispatch header (target repo, branch, prerequisites, status, model tier); 2c runs the pre-dispatch gate (`scripts/dispatch.sh check` — every contract row verbatim in the spec, header, size, no hub paths, `PENDING` marker, and for a feature with an approved design the Design header and Design Reference of every frontend prompt) and forks the `dispatch-prompts` skill into `hub-ops`, which dispatches every `Generated` prompt and waits for the runs. A feature with a `**Design:**` line has its canvas re-checked against the pinned version before the cascade (re-imported when it changed), its boards copied into each worktree as `.design/`, and a design review — a fresh read-only session whose findings go back to the implementing session — run before the services are handed to the user. Never generate a prompt before the spec edit is on disk; never dispatch before the gate passes. From the agreed design to human verification there is one hub session.

### Verifying the implementation and fixing a rejected prompt (Step 3)
Verification is human, against the services 2c restarted from the worktrees, in implementation order. It has two outcomes and both must be recorded: an accepted prompt is named in the Step 4 request and recorded there (`scripts/dispatch.sh verify <prompt>`, run by the `close-loop` skill before merging — no separate session for it); a rejected prompt goes to a Step 3 session with the `dispatch-prompts` skill, which records it with `verify <prompt> --fail "<reason>"` (the prompt stays `Applied`) and fixes it with `resume` (which records the rejection automatically if you skipped `--fail`). The skill drives `scripts/dispatch.sh`, which runs every prompt as a detached headless session of the CLI named in `spechub.conf` (`AGENT_CLI`: claude, codex or copilot) in its own git worktree of the target repo (branch from the base branch), all in parallel (`run` and `resume` return at once; `wait` blocks and reports failures), flips a new prompt to `Applied`, and restarts the affected services from their worktrees (`scripts/stack.sh`). Verification stays human; a follow-up fix always resumes the same session, never a new run.

### Implemented feature close-out and spec reconciliation (Step 4)
Use the `close-loop` skill, stating which prompts you verified — it records them (`scripts/dispatch.sh verify`) and stops if a prompt of the feature is left unverified; it never decides verification itself. It encodes the full Step 4 checklist: branch merge into the base branch and push to origin (`scripts/dispatch.sh merge` — the base is fast-forwarded to origin first, services go back to the main checkouts, the worktree folders are deleted; `MERGE_PUSH` in `spechub.conf`, `--no-push` per merge; a failed push is reported first, and rollback is a revert of the merge commit), spec reconciliation, `STATUS.md` flip, changelog entry, metrics board regeneration (`scripts/metrics.sh render`), feature/prompt archival, repo-instructions sync check, and the spec lock release (`scripts/lock.sh release <feature> --no-push` — the row leaves with the close-out commit).

### Reviewing or editing an existing prompt file
Read:
- `WORKFLOW.md` Step 2b only (the dispatch header and prompt structure)
- The relevant service spec (index + module file(s))
- The target prompt file

## File Map

- `spechub.conf`: project name, base branch, agent CLI and model tiers, repos root, and the service table (`name|dir|start|port|label|group|install`) every script reads
- `spechub.local.conf`: gitignored per-checkout overrides read by every script — `REPOS_ROOT` (when the repos do not sit next to the hub; `SPECHUB_REPOS_ROOT` in the environment does the same), `PORT_OFFSET` (every service port shifted by it, so several instances of the stack run on one machine) and extra `SERVICES` rows such as an instance's own `mongod`
- `AGENTS.md`: this file — agent routing for the workspace (`CLAUDE.md` and `.github/copilot-instructions.md` point here)
- `00-architecture-overview.md`: system map and shared architectural decisions
- `CONVENTIONS.md`: shared conventions (API naming, entities, storage, env vars, logging, code org)
- `STATUS.md`: live feature status board — flipped to complete in Step 4
- `LOCKS.md`: spec locks board — one row per in-flight feature, state **designing** (Step 1 notice, blocks nobody) or **held** (Step 2a to close-out, refuses another hold on the same file), naming the spec areas, who and since when; written only by `scripts/lock.sh` (`intend` at Step 1, `claim` at 2a, `release` at Step 4 or staling), read with `scripts/lock.sh list`
- `METRICS.md`: generated observability board (throughput, failure rate, per-step and per-feature usage in price-free units, API-list value per feature — dollars at list prices as a cross-model unit, not an invoice: the plan is flat-fee — and model-tier conformance) — regenerated by `scripts/metrics.sh render` at close-out; never opened in a session
- `metrics/ledger.jsonl`: append-only event ledger behind it (one line per dispatch run, verification, merge and hub session) — **token counts are the stored truth, dollars are derived at render time**, so re-pricing `metrics/prices.tsv` re-prices all of history without touching the usage figures
- `WORKFLOW.md`: authoritative process for Bootstrap → Design → Cascade & Prompt → Implement → Close
- `SPEC-GUIDELINES.md`: what goes in the overview vs a service spec; the checklist Step 0 generates against
- `CHANGELOG.md`: implementation history (the only document that accumulates dated log entries) — written by `scripts/changelog.sh add`, never opened in a session; older entries in `archive/CHANGELOG-archive.md`
- `NN-{service}.md`: one spec per service (index + `NN-{service}/` directory when split) — see the Services table above
- `bootstrap/facts/`: mechanical fact sheets per service (`scripts/bootstrap.sh facts`) — the input of Step 0; excluded from searches. §4 is the module list (and §4b the shared layers a frontend does not split on), §7a the canonical env-var list, §12 the writer's complete read set
- `bootstrap/OBSERVATIONS.md`: append-only log of template rules that did not decide a case — Step 0 writes here instead of editing a template, so one run's contract stays comparable to the next
- `Features/`: pending feature (`FEATURE-*.md`), bug (`BUG-*.md`) and program (`PROGRAM-*.md`) design documents only — a program is the shared UX/architecture design of several features (WORKFLOW.md → Programs); it is never cascaded and never generates a prompt
- `Features/Implemented/`: closed work, frozen historical records — one `{NNN}-{name}/` folder per feature or bug (`{NNN}` = its `STATUS.md` number, zero-padded) holding the design file and all its prompts; programs (which have no number) at the top level
- `Features/design/`: the approved Claude Design canvas of each in-flight feature that has one — `{name}/` holds the canvas's own files (`canvas.json`, one `.dc.html` per board) and `design.json` (link, pinned version, a hash per file); written only by `scripts/design.sh import`, never edited by hand, excluded from searches, archived as `Features/Implemented/{NNN}-{name}/design/` at close-out (see WORKFLOW.md → Design Handoff)
- `Features/Staled/`: parked feature designs — not active, not implemented (see WORKFLOW.md "Staled Features")
- `Features/Superseded/`: designs replaced by another feature — never revived, historical record only (see WORKFLOW.md "Superseded Features")
- `Prompts/`: active implementation prompts (each carries a repo/branch/prereq/status header)
- `repo-instructions/`: canonical copies of each service repo's instruction file (`AGENTS.md`) — seeded in Step 0, synced in Step 4 when conventions change
- `templates/`: fill-in templates (architecture overview, conventions, status board, spec locks board, service spec, spec index, module file, feature file, bug file, program file, prompt)
- `skills/`: workspace skills — `bootstrap-specs` (Step 0), `import-design` (Step 1, design handoff), `implement-feature` (Step 2, forks `dispatch-prompts` for 2c), `dispatch-prompts` (2c dispatch, Step 3 fixes), `close-loop` (Step 4), `implement-program` (starts a staged program run); symlinked from `.claude/`, `.github/` and `.codex/`
- `.claude/agents/`, `.github/agents/`: `spec-writer` (Step 0 per-service writer) and `hub-ops` (the subagent 2c, Step 3 and Step 4 fork into)
- `scripts/bootstrap.sh`: Step 0 — discovers repos, detects stacks, writes `spechub.conf`, installs dependencies, writes fact sheets, prints the spec plan (`plan --manifest` prints the exact file list each writer must produce)
- `scripts/verify.sh`: Step 0 determinism gates — `manifest` (the file set matches the plan), `facts` (env tables match fact sheet §7a), `records` (every endpoint/route record carries every key of its type), `headings` (module files use only the closed set), `mechanisms` (every overview §10 cross-service entry has its four keys, names two or more different services, and is evidenced on both sides), `portable` (no tracked hub file outside `archive/`, the frozen history folders and `metrics/` holds a machine-specific path, and `spechub.conf` keeps `REPOS_ROOT` relative), `all` (those six), `diff <a> <b>` (two generated trees compared by extracted sets, not prose — including the §10 seam set, which is grouping-independent)
- `scripts/test-portable.sh`: end-to-end proof of the no-machine-paths rule — runs `bootstrap.sh init` in a throw-away layout under `mktemp` and checks the relative `REPOS_ROOT`, the fact-sheet paths, both override paths (`SPECHUB_REPOS_ROOT`, `spechub.local.conf`), the gitignored files, `verify.sh portable` and that an `instance.sh clone` resolves its own root; run by a human after touching the scripts, never from a workflow step
- `scripts/stack.sh`: starts/stops every service listed in `spechub.conf` (`-w <branch>` runs them from a git worktree), each with `PORT` set to its port plus `PORT_OFFSET`; the dispatcher drives it
- `scripts/instance.sh`: creates another instance of the whole stack under a new root (`init <new-root> <offset>` — clones the hub and repos, copies the gitignored env files and static data with ports shifted, gives it its own `mongod` with a copy of the databases) and brings an instance up to date (`pull [--rebase]` — fast-forwards the hub and every service repo from origin, reinstalls changed dependencies, lists the services to restart) or synchronizes it both ways (`sync` — commits the hub's `metrics/ledger.jsonl` the session hooks left uncommitted, merges origin into the hub and pushes it, then does `pull` for the service repos); run by a human, never from a workflow step. Instances meet only through origin: run `sync` before starting a workflow step
- `scripts/dispatch.sh`: Step 2c/3/4 dispatcher (and the staged program runner's: a prompt's `Base branch:` header line makes `program/{name}` its base; `agent-check` — a fresh session that writes no code checks the branch against the running services and resumes the implementing session with its findings, a clean check flips `Applied` → `Agent-verified`; `merge --into program/{name}` / `merge --via program/{name}`; `refresh`; `pbranch`) — gates prompts before dispatch (`check`, backed by `scripts/promptcheck.py`: header, size, no hub paths, contract rows verbatim in the spec, `PENDING` marker; `run` refuses while one fails, `--no-check` bypasses on request), runs prompts as detached headless sessions in per-prompt worktrees (`run`, `wait`), restarts the services from those worktrees (`serve`), resumes them, reviews a prompt that carries a `Design:` header against its boards (`review` — a fresh read-only session; its findings resume the implementing session, up to `DESIGN_REVIEW_ROUNDS` fix rounds; `run` does it by itself, `--no-review` skips it), marks them verified, merges them (`merge`), deletes the worktree folders (`clean`), and reinstalls dependencies whose manifests changed (`deps`, used by `instance.sh pull`)
- `scripts/design.sh`: design handoff (rules in `scripts/design.py`) — `import <feature> <dir> --url … --version … [--updated …]` copies a canvas a session downloaded into `Features/design/<feature>/` and pins it (prints the board table; exit 3 when a board was added or removed; records a `design_import` canvas-activity event in the metrics ledger — `--updated` is the canvas's last-edit time), `status` prints the pin, `check` fails when the folder was edited, the feature file is not pinned to it, a board is neither mapped nor declared not built, or a mapped board is in no prompt's Design Reference (`dispatch.sh check` runs it), `stage` copies it into a worktree as `.design/` (called by the dispatcher), `archive` moves it into the feature's archive folder at close-out, `list` shows every imported design
- `scripts/program.sh`: program runner (`WORKFLOW.md` → Program runner). Staged: `status` (the board, every state read from disk), `run <program> --all|<n>...` (build a stage with no person, detached, on the program branch `program/{name}` of every repo and the hub — each in its own `<repo>-worktrees/program-{name}`; per feature: refresh against origin's base, design (Advanced; questions decided into the program's Decisions log), cascade, build, agent check, merge into the program branch, reconcile; ends at a checkpoint report in `.dispatch/program/{name}/` or a hard stop; `--dry-run` changes nothing), `feedback`, `approve <n>...` (→ `Verified`), `promote` (program branch → base branch and hub `main`, then the close-out of every approved feature), `discard [--delete]` (un-promoted features → `Features/Staled/`, locks released). Legacy: `derive`, `implement`, `close` (one human gate per feature per step). Run by a human (or started detached by the `implement-program` skill), never from a workflow step
- `scripts/status.sh`: `STATUS.md` feature numbers (run from a hub worktree, it acts on the main checkout — so do `lock.sh` and `stack.sh`'s `.run/`/`.logs/`) — `claim` (Step 2a, before any spec edit) takes the next free number and adds the In Flight row as its own commit pushed to origin, so two instances of the stack never take the same number; `next` prints it; `check` fails on a duplicate (run at close-out)
- `scripts/lock.sh`: `LOCKS.md` spec locks — `intend <feature> <spec>...` (Step 1, the design session's first action) posts a **designing** row and warns about overlaps, refusing nothing; `claim <feature> <spec>...` (Step 2a, before any spec edit) upgrades it to **held** on the exact module files, or extends a hold, and refuses while another feature holds one (a whole-service row covers every module under it); both go to origin as their own commit; `release <feature>` drops the row (`--no-push` at close-out, so it leaves with the close-out commit); `check` fails when two held rows share a file, here or on origin, and warns on design overlaps, stale or orphaned rows; `list` prints the board. Advisory: nothing stops an edit, the skills stop at the check
- `scripts/guard.sh`: Claude Code `PreToolUse` hook (`.claude/settings.json`; rules in `scripts/guard.py`) that refuses the two Context Budget violations a session is most likely to drift into — opening `CHANGELOG.md`, `METRICS.md` or `metrics/ledger.jsonl` (Read, Grep, Glob, or a Bash command whose text names one, the `changelog.sh` / `metrics.sh` scripts excepted) and editing `templates/`, `SPEC-GUIDELINES.md` or `AGENTS.md` (Edit, Write, or a Bash command that both names one and writes). Refusal exits 2 with the sanctioned alternative on stderr. Humans edit the contract files from the editor or a plain shell; a framework session that must touch them starts with `SPECHUB_GUARD=off claude`, never from a workflow step
- `scripts/models.sh`: keeps the tier pins and `metrics/prices.tsv` in step with Anthropic's pricing page — `check` reports price changes and newer Haiku/Sonnet/Opus releases (the `SessionStart` hook runs `check --hook`: at most weekly, silent unless something changed); `upgrade` prints the plan and `upgrade --apply` re-prices, prices new models and moves each tier pin (`spechub.conf`, the subagents' `model:` line, the cheatsheet). Run by a human, never from a workflow step; a pin never moves on its own
- `scripts/changelog.sh`: prepends a changelog entry (`add`) or rolls old entries into the archive (`archive`)
- `scripts/python.sh`: sourced by every script that runs Python (`metrics.sh`, `models.sh`, `lock.sh`, `status.sh`, `changelog.sh`, `dispatch.sh`, `guard.sh`) — picks the interpreter (`python3`, else the Windows `py -3` launcher, else a Python-3 `python`; `HUB_PYTHON` overrides), exports it to child scripts and turns on UTF-8 for Windows Python; the one place the hub depends on how Python is installed
- `scripts/metrics.sh`: the observability ledger and its views — `emit` records dispatch events and design imports (called by `dispatch.sh` and `design.sh`, never by hand); `session`/`sync` record hub sessions from the Claude Code transcripts, forked subagents included (called by the `SessionStart`/`SessionEnd` hooks and by every `report`/`render`, so a session the hooks missed is counted by the next one; `sync --reparse` re-attributes every transcript still on disk after an attribution rule changes); `report` prints a terminal summary (`--section canvases`: one `METRICS.md` section exactly as rendered — the way a session sees the board without opening it), `render` regenerates `METRICS.md`, `prices` lists the models the ledger used that have no `metrics/prices.tsv` row (`--hook`: the `SessionStart` hook tells the session to price them) and `price <model> <in> <out> [cread_mult]` adds one (list price, never estimated — close-out prices any model still missing), `canvases [--snapshot FILE]` records Claude Design canvas activity — past imports rebuilt from the `design.json` pins, plus a canvas snapshot a session wrote from the artifact tool (activity only, no tokens); `canvases --drop <slug>` excludes a canvas that is not this project's (`metrics/canvases-excluded.txt`), `backfill` seeds history, `selftest` proves the derived cost formula against every reported cost, `archive` rolls old lines out
- `.gitattributes`: `metrics/ledger.jsonl` and `CHANGELOG.md` merge with `merge=union`, so two instances' lines never conflict (`metrics.py` drops any line a union merge doubles)
- `archive/`: not a source of truth — rolled changelog entries, old spec headers, samples; excluded from searches
- `.dispatch/`, `.run/`, `.logs/`: gitignored run logs and pids written by the scripts

## Output Expectations

- Keep answers and generated artifacts aligned with the current documented contracts.
- When asked to create prompts, include only the information needed for a service-repo implementation session.
- When asked to update specs after implementation, reflect the actual built state rather than the original plan if they differ.
- If required information is missing from the specs, say so and identify which document must be updated first.

## Session Guidance

- One workflow step per session; end the session at each step boundary (see Context Budget above).
- Bootstrap (Step 0) and cascade + prompt generation + dispatch (Step 2) each happen in a fresh session in this workspace, on the Standard tier.
- Service implementation (2c) is dispatched from the Step 2 session (`dispatch-prompts` skill, forked into `hub-ops`): each prompt runs as its own headless session inside a git worktree of the target repo, all prompts in parallel, behind the pre-dispatch gate. Do not implement in a service repo's main checkout. Verification (Step 3) is human.
- Bug fixes or follow-up corrections for the same in-progress implementation resume that prompt's session (`scripts/dispatch.sh resume`), never a new run.
- Post-implementation close-out (Step 4) happens in a fresh session back in this workspace (the `close-loop` skill).
- A polished program's features are built a stage at a time by the staged runner (`implement-program` skill → `scripts/program.sh run`, detached; see `WORKFLOW.md` → Program runner): the same one-step sessions, headless, on a program branch, with an agent check instead of a person inside the stage. The person verifies at the checkpoint, approves, and promotes — nothing reaches the base branch before `promote`.

For detailed workflow rules, feature-file structure, prompt structure, and close-out behavior, use `WORKFLOW.md` as the authoritative reference rather than duplicating those details here.
