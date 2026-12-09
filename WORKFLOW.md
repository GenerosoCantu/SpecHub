# Feature & Enhancement Workflow

**Last Updated:** 2026-11-29 — Program runner is staged: program branches, agent check (`Agent-verified`), checkpoint, `promote` / `discard`

This document describes the end-to-end process for bootstrapping the spec hub and then designing, implementing, and documenting any new feature or enhancement to the platform. Follow it in order — each step is a prerequisite for the next.

---

## Quick Reference

```
0. BOOTSTRAP → Once per project (`scripts/bootstrap.sh init` + `bootstrap-specs` skill): detect the repos, write spechub.conf, extract fact sheets, generate every spec, the overview, CONVENTIONS.md, STATUS.md and repo-instructions/
1. DESIGN    → The session posts its intent first (`scripts/lock.sh intend` — a notice on the spec areas, warns about overlaps, blocks nobody), then creates Features/FEATURE-{name}.md (or Features/BUG-{name}.md for a defect in closed work — see Bugs). A look approved on a Claude Design canvas is brought into the feature here (`import-design` skill → Features/design/{name}/ + the feature file's Design Map — see Design Handoff)
2. CASCADE, PROMPT & DISPATCH → One session, one pass (`implement-feature` skill): 2a update the relevant service spec(s) + STATUS.md row; 2b generate Prompts/PROMPT-{service}-{feature}.md (one per service) from the cascaded spec; 2c fork the `dispatch-prompts` skill into `hub-ops` — the pre-dispatch gate (`scripts/dispatch.sh check`), then one worktree + headless session per prompt, in parallel, until they finish and the services restart from the worktrees; a prompt with an approved design gets the boards in its worktree and a design review (with its fixes) before you look. Everything between the agreed design and your verification is this one session
3. VERIFY & FIX → Human: test each prompt in implementation order against the services running from the worktrees. Accepted → name it in the Step 4 request. Rejected → a Step 3 session (`dispatch-prompts` skill) records it (`verify --fail`) and fixes it in the same headless session (`resume`)
4. CLOSE     → Record the verification, merge branches into the base branch and push it (services back on main checkouts, worktree folders deleted), update specs + STATUS.md + CHANGELOG, sync repo instructions, archive feature file & prompts, release the spec locks
```

**One step per session, one model per step.** See [Context Budget](#context-budget) — it is part of the process, not advice.

---

## Context Budget

Token spend in this workflow is dominated by the hub sessions in this workspace, not by the dispatched implementation runs: a single hub session that runs design, cascade, prompts, dispatch and close-out can cost several times the tokens of the implementation runs combined, on the most expensive model, because every turn re-reads a context that has grown past a few hundred thousand tokens. These rules keep each session small and put the cheap models on the mechanical steps.

| Rule | Detail |
|---|---|
| **One step per session** | End the session at every step boundary — each skill ends by saying so. Never chain design → cascade → close in one session. Dispatch (2c) is the one deliberate exception: it is forked from the cascade session into `hub-ops`, so only its report enters that session's context. |
| **Model per step** | Three tiers, mapped to concrete models per agent CLI in `spechub.conf`: **Light** (cheapest), **Standard**, **Advanced** (strongest reasoning). Step 0 bootstrap: Standard (writers forked per service). Step 1 design: Advanced. Step 2 cascade, prompt & dispatch: Standard — switch the session model before invoking the skill; 2c runs forked into the `hub-ops` subagent. Step 3 verify & fix and Step 4 close-out: Standard, forked into `hub-ops` where the tool supports it; the main session receives only the report. |
| **Read only what the skill lists** | Each skill names its required reads. Do not open `WORKFLOW.md`, `00-architecture-overview.md`, or unrelated specs "for context". Index files route to module files; never read a whole split spec. |
| **Delegate reconnaissance** | Reading code in a service repo (Step 1 design questions, Step 4 drift check) goes to an `Explore` subagent that returns a summary, not the files. |
| **Size caps** | Feature file ≤ 8 KB (enhancement) / ≤ 15 KB (new module). Prompt ≤ 8 KB / ≤ 12 KB. Changelog entry ≤ 900 characters. Spec `Last updated` line ≤ ~200 characters, naming the latest change only. Module file 50–400 lines. |
| **Copy, don't retype** | Contract tables in a prompt are extracted mechanically from the cascaded spec (`sed -n`/`awk` into the prompt file), never re-authored by the model. |
| **Never read the changelog** | `scripts/changelog.sh add "<entry>"` prepends the entry. `CHANGELOG.md` is not opened in a session. |
| **Never read the metrics** | `METRICS.md` and `metrics/ledger.jsonl` are written and read by `scripts/metrics.sh` (`report` to look, `render` to regenerate). Neither is opened in a session — a board that costs context every session would defeat this budget. Its own numbers are the argument: hub sessions are the larger half of the usage. Dollar figures on the board are API-list value (tokens × list prices), a unit for comparing models — not what is paid, since the plan is flat-fee. A hub session's value is derived from its Claude Code transcript **plus the subagent transcripts forked from it** (the `hub-ops` fork of Steps 3/4, `Explore` agents, spec-writers), and `report`/`render` first sync every transcript on disk into the ledger, so a session whose end-of-session hook never fired is still counted. Hub-session dollars are re-derived from the stored tokens on every read, so a price row added later (`scripts/metrics.sh price`) re-prices every earlier session of that model; a new model is flagged at session start (`prices --hook`) and priced at close-out at the latest. |
| **Search scope** | Exclude `archive/`, `bootstrap/`, `Features/Implemented/`, `Features/Staled/`, `Features/Superseded/` and `Features/design/` (imported canvases: tens of kilobytes of board HTML, read by the implementing session, never by a hub session) from repo-wide greps unless the task is explicitly about history. |

---

## Step 0 — Bootstrap the Hub (once per project)

**Run `scripts/bootstrap.sh init`, then the `bootstrap-specs` skill.**

The hub starts from the code, not from a blank page. The script does the deterministic part; the skill does the transcription.

1. `scripts/bootstrap.sh init <repos-root>` (or a list of repo paths) discovers the git repos and the services inside them — the repo itself when it is one application, or the members of a monorepo (`package.json` workspaces, `pnpm-workspace.yaml`, `apps/*`, `packages/*`, `services/*`, Maven `<module>`s, Gradle includes, Go `cmd/*`; libraries without a start script are skipped) — and detects each service's stack from its manifest (`package.json`, `pom.xml`, `build.gradle`, `pyproject.toml`, `go.mod`, `Cargo.toml`, `*.csproj`, `Gemfile`, `composer.json`, …), writes `spechub.conf` (project name, base branch, one `name|dir|start|port|label|group|install` row per service), inserts the services table into `CLAUDE.md`, installs dependencies, and writes one **fact sheet** per service to `bootstrap/facts/{service}.md`. Review `spechub.conf` before going on: delete repos that are not services, fix a command or a port, reorder the rows — the order is the spec numbering.
2. A fact sheet is a mechanical extraction — `find`/`grep`/`sort` in a fixed section order: identity, stack, layout, source modules, route declarations, model files and declarations, referenced env vars, dependencies, config files, file counts, README head. The same commit yields the same sheet byte for byte; the sheets are committed so a re-run shows as a diff. Route, model and env-var patterns of every supported framework run over every source file, so detection does not have to be right for the extraction to be complete.
3. `scripts/bootstrap.sh plan` prints the spec plan: number, spec file, module count, and whether the spec is a single file or **split** (index + `NN-{service}/` directory with `00-core.md`, `01-conventions.md`, one file per module) — more than 8 source modules splits (`SPECHUB_SPLIT_THRESHOLD`), and so does a service with a `SPEC_MODULES_<service>` list in `spechub.conf`, whose entries are then its module files in place of the fact-sheet modules.
4. In a fresh session on a Standard-tier model, invoke the `bootstrap-specs` skill. It forks one `spec-writer` subagent per service, in parallel; each reads only its fact sheet and the files the sheet names, in a fixed order, and fills `templates/SERVICE-SPEC-TEMPLATE.md` under the **determinism contract** (headings verbatim and in order, every row traceable to the sheet, fixed sort orders, identifiers verbatim, two sentences of prose per section, unresolved items only in Known Issues & Gaps). Each writer also seeds `repo-instructions/{service}.md`. The main session then assembles `00-architecture-overview.md`, `CONVENTIONS.md` and an empty `STATUS.md` from the writers' fixed-format reports, and runs one writer twice on the smallest service to diff the result.
5. Commit. Copy each `repo-instructions/{service}.md` into its repo as the instruction file. From here on the hub is the source of truth; the repos are implementation targets.

**Greenfield projects.** Create the empty repos with their framework scaffolds first (the manifests are what detection reads), run `init`, and let Step 0 write thin specs; every feature then goes through Steps 1–4. A brownfield project runs the same commands on its existing repos.

> **Why fact sheets instead of letting the model read the repos?** Two sessions reading a codebase freely read different files in a different order and write different documents. A fixed extraction, a fixed reading order and a fixed template make the *tables* — the part the prompts are built from — repeatable; only the prose varies, and the template caps the prose.

---

## Step 1 — Design the Feature

**Create `Features/FEATURE-{name}.md`** (`templates/FEATURE-TEMPLATE.md`)

Before touching any spec or writing any code, document the feature in the `Features/` folder. This file is the scratchpad where all design decisions are made before they become commitments.

**The session posts its intent first.** The design session's first action, before it reads a spec, is `scripts/lock.sh intend <feature-name> <spec-or-service>...` — the kebab name the feature file will have, and the services (or module files, when already known) the design is expected to touch; coarse is fine, and a later `intend` adds what the design discovers. It adds a **designing** row to `LOCKS.md` (feature, spec areas, who, since) and pushes it through origin exactly like a feature number, so every instance of the stack sees who is designing against what. It is a notice, not a lock: it warns about every overlapping row — another design in the same area, or a file held by a feature between cascade and close-out — and refuses nothing. The session reports any overlap to the user before designing; that conversation on day one is the whole point. The spec is not edited during design, so a design can take days or never be cascaded without blocking anyone. The row is upgraded to **held** by the cascade (2a) on the exact module files it edits — from there to close-out (4h) the file is genuinely held — and dropped when the feature closes, is staled, or the design is abandoned (`scripts/lock.sh release <name>`). `scripts/lock.sh list` shows the board; `scripts/lock.sh check <spec>` is a read-only look at one area.

A feature file should cover:

- **Description** — what the feature does from the user's perspective
- **Scope** — which services are affected (service identifiers from `spechub.conf`)
- **Data model** — field names, types, defaults and indexes for any new or changed schema / entity
- **API shape** — endpoint paths, HTTP methods, guards, request/response shape
- **Frontend contract (when applicable)** — views/routes affected, component/state ownership, loading/empty/error states, responsive behavior expectations
- **Design line and Design Map (when the look was approved on a Claude Design canvas)** — the canvas link and pinned version, and one row per board: board file → view/route → component file(s) → state shown, plus the boards that are not built. Written by the `import-design` skill, which also puts the canvas's files in `Features/design/{name}/` — see [Design Handoff](#design-handoff)
- **Backend contract (when applicable)** — module boundaries, schema/index changes, validation/auth rules, side effects (file writes, events, jobs), and failure semantics
- **Open design decisions** — questions that need an answer before implementation can start (storage strategy, access control rules, edge cases)
- **Implementation order (cross-service features)** — one line declaring the dependency order across services, e.g. `Implementation order: api → web`. This line is carried into every generated prompt so sequencing is never implicit.
- **Outstanding work** — a checklist of things still to build
- **Recommended model tier (per service)** — for each affected service, suggest the tier to implement it with a one-line reason. Default to the cheapest tier that fits; reserve the top tier for genuinely complex work (usually complex UI). Tiers: **Light** for simple/backend-only or config/data changes; **Standard** for standard features with moderate logic or light UI; **Advanced** for complex UI stories. This recommendation carries forward into the generated prompt (Step 2b).

**Keep the file small.** Target ≤ 8 KB for an enhancement and ≤ 15 KB for a new module: contracts and decisions, with the rationale for each decision in a few lines, not an essay. The feature file is re-read in Step 2 and archived forever, so every kilobyte here is paid several times. When the design needs facts from a service repo (how something is wired, what a schema holds today), ask an `Explore` subagent for a summary instead of reading the files into the design session. This is the one step that runs on an Advanced-tier model — end the session when the file is written.

**A design is imported, not described.** When the look of a feature was designed and approved on a Claude Design canvas — in this session or before it — the session brings the canvas into the feature as soon as the user calls the design final (`import-design` skill): the board files go to `Features/design/{name}/`, the feature file gets its Design line and Design Map, and `scripts/design.sh check {name}` must pass before the session ends. The user exports nothing and copies nothing. The feature file still carries the *contract* (behaviour, states, names, i18n keys); it does not restate sizes, colours or spacing — the boards carry the look, and from here on they travel to the implementing session by themselves.

**Bugs use the same step with a smaller file.** A defect in merged, closed work gets `Features/BUG-{name}.md` (`templates/BUG-TEMPLATE.md`) instead of a feature file — see [Bugs](#bugs).

**Programs use the same step with a bigger file, first.** When the work is several features across several services that only make sense together (a new area of the product, not an enhancement), design the shared user experience once in `Features/PROGRAM-{name}.md` (`templates/PROGRAM-TEMPLATE.md`) before any feature file exists — see [Programs](#programs).

> **Why a separate file?** The service spec files describe the *implemented* state of the system. Mixing in-progress design with settled implementation facts pollutes the specs and makes prompt generation unreliable. The `Features/` file is the safe workspace for thinking; once decisions are final, they graduate into the spec. The feature file is archived to `Features/Implemented/` after implementation.

---

## Step 2 — Cascade, Prompt & Dispatch

**Update the service spec(s), create `Prompts/PROMPT-{service}-{feature}.md` (one per affected service), then dispatch them — in one session, in that order**

Open a **new agent session** in this workspace, switch to a Standard-tier model (this step is transcription, not design), and use the `implement-feature` skill (`skills/implement-feature/`, formerly `cascade-and-prompt`), which encodes this step's required reads, ordering, and prompt structure. Both halves read exactly the same files — `CONVENTIONS.md`, the relevant service spec (index + `00-core.md` + the affected module file(s) for a split spec), not every module — which is why they share a session. They are still two ordered sub-steps — spec on disk first, prompts transcribed from it — but they run in one uninterrupted pass: the session does not stop for a review between them. The third sub-step, 2c, reads nothing: it forks the `dispatch-prompts` skill into the `hub-ops` subagent, which gates and runs the prompts and hands back a report. From the agreed design to the human verification there is exactly one hub session.

### 2a. Cascade into the service specs

Once design decisions are confirmed (the feature file has no open design decisions left), write the feature into the relevant service spec(s) as if it were already implemented. This means adding the module, endpoints, schema, state slice, views, and any file/storage changes in the precise format the rest of that spec uses, each marked `<!-- PENDING: {feature} -->` until Step 4 reconciles it against the built code.

For a split spec: cascade into the relevant **module file(s)**. A new module gets its own file in the directory plus a row in the index file's File Map. Never re-add module content to the index.

The feature's `STATUS.md` row is added first, before any spec edit, by `scripts/status.sh claim "<Feature name>" <service>...` — never by hand. Right after it, `scripts/lock.sh claim <feature> <file>...` names every spec / module file the cascade is about to edit: it upgrades the feature's **designing** row to **held** on exactly those files (the coarse intent is replaced), or extends an existing hold. From here to close-out the file is half-written, so it refuses when another feature *holds* one of them — nothing is cascaded over a held file — and only warns when another feature is merely designing against it (that design re-validates after this one closes). A program's features usually have their number already: it was reserved up front (see Programs → Numbers), and the claim — given `--feature FEATURE-{name}` — takes over that 📋 Planned row instead of taking a new number. Otherwise the claim fast-forwards the hub to origin, takes the next free number, adds the In Flight row (each affected service Pending) and pushes it as its own commit. Every instance of the stack (another folder or another laptop, see `scripts/instance.sh`) has its own `STATUS.md`, so "next sequential number" read locally would give two instances the same number; the push to origin is what serializes them, and a rejected push retries on top of the other instance's claim. `--no-push` claims offline; `scripts/status.sh check` (also warned by `scripts/metrics.sh render`) then catches a collision when the hubs meet. Metrics are keyed by the feature slug, not the number, so a renumbered row moves no cost.

**Cascade summary — record, don't pause.** Note every spec file touched (with the `PENDING` contracts added), any index-table row, the `STATUS.md` row, and every place the cascade adapted the feature file's proposal to an existing spec convention. This summary is the first part of the step's final report, next to the generated prompts and the dispatch report; the session continues straight into 2b. There is no human review between the prompts and their dispatch: the pre-dispatch gate in 2c checks mechanically what that review used to catch (contract rows verbatim in the spec, header, size, no hub paths, `PENDING` markers), and a wrong name that slips through is caught at verification and fixed with `resume`. If the user explicitly asks for a checkpoint after the cascade or after the prompts, stop there instead — the checkpoint is the exception, dispatch is the default.

> **Why write the spec before the prompt?** The implementation prompt is generated *from* the spec. If the spec is vague or incomplete, the prompt will be too, and the agent will invent conventions. Writing the spec first forces every decision to be explicit — field names, validation rules, access control — which is exactly what the agent needs to produce correct code on the first pass.

### 2b. Generate the implementation prompts

**Re-read the cascaded spec file(s) from disk before writing a prompt.** The prompt is generated *from the spec*, never from the feature file. Where the cascade had to adapt a name or shape to the spec's existing conventions, the spec text is the one the implementing session must receive — transcribing from memory of the feature file is how the two diverge.

Each prompt must be **stateless and self-contained** (`templates/PROMPT-TEMPLATE.md`), and must open with this **dispatch header**:

```markdown
> **Target repo:** {git repo root, relative to `REPOS_ROOT` (e.g. `my-billing` or `my-monorepo`)}
> **Service:** {service id from spechub.conf}
> **Branch:** feature/{kebab-name}   <!-- fix/{kebab-name} for a BUG- file -->
> **Prerequisites:** {PROMPT-file(s) this one depends on — sets verification and merge order, or "none"}
> **Status:** Generated   <!-- Generated → Applied → Verified -->
> **Recommended model:** {tier} — {one-line reason}
> **Design:** {feature kebab name}   <!-- only for a prompt that builds a board of the feature's approved design -->
```

The status line makes `Prompts/` a dispatch board: `Generated` (not yet applied), `Applied` (implemented, awaiting human verification), `Verified` (verified in the repo; ready for Step 4). The dispatcher flips `Generated → Applied` automatically in 2c; a human flips `Applied → Verified` (`scripts/dispatch.sh verify`). The `Recommended model` line is read by the dispatcher and selects the model of the headless session, so it must start with the tier name (`Light`, `Standard`, or `Advanced`); `spechub.conf` maps the tier to a concrete model for the chosen agent CLI.

| Prompt section | What it contains |
|---------------|-----------------|
| Files to study | Existing files in the service repo the agent should read for patterns |
| Files to create | Exact file paths to create or modify |
| Schema contract | Field names, types, defaults, and indexes — no ambiguity |
| Endpoint definitions | Method, path, guard, request body, response shape |
| Pattern references | "Follow the same structure as `{existing module}`" |
| Naming rules | Class/DTO names, state slice name, action types, route strings — verbatim from the spec |
| Build, test, lint | The repo's commands; lint only the changed files |
| Design Reference (a feature with an approved design) | The rows of the feature file's Design Map this service implements, and its "Not built from the canvas" line — where the boards are (`.design/` in the worktree), never what they contain |

**Size and copy rules.** A prompt is ≤ 8 KB for an enhancement and ≤ 12 KB for a new module. Its schema, endpoint and naming tables are **copied mechanically** from the cascaded spec file (extract the section with `sed -n` / `awk` into the prompt file), never retyped or paraphrased — that is both cheaper and the only way the prompt cannot drift from the spec. Narrative is limited to the Context paragraph; everything else is tables, file lists, and acceptance criteria.

Additionally, include service-specific detail:

- **Backend prompts must specify** schema/index rules, input validation constraints, auth/guard behavior, endpoint error/status semantics, and required test updates.
- **Frontend prompts must specify** backend prerequisites/dependencies, route/view/component changes, state-management updates, UX states (loading/empty/error/permission), and acceptance criteria.

**A prompt of a feature with an approved design** carries the `> **Design:** {name}` header line and a `## Design Reference` section. The section is the one table copied from the feature file instead of the spec — the design folder is not built state and never enters a spec — with any component path the cascade adapted corrected to the spec's version. It maps boards to files; it never repeats a size, a colour or a spacing value from a board, so the size cap is unchanged. A frontend prompt of such a feature that builds no designed view says so: `> **Design:** none — {reason}`. See [Design Handoff](#design-handoff).

For cross-service features, generate one prompt per service. The frontend prompt must explicitly declare the backend prompt as a prerequisite (in the dispatch header's `Prerequisites:` line), and the feature file's `Implementation order` line must be reflected across the set of prompts.

**Prerequisites do not gate implementation.** Every prompt is generated from the spec, not from another service's code, so all prompts of a feature are dispatched at the same time in 2c. The `Prerequisites:` line defines the order in which prompts are *verified* (Step 3) and *merged* (Step 4a): a frontend is verified against its already-verified backend.

> **Why one prompt per service?** Each service repo is a separate Git context. Applying everything in one prompt would require the agent to context-switch between two entirely different codebases in the same session, which degrades quality. Isolated prompts keep the agent focused on one codebase at a time and make the output easier to review.

---

### 2c. Dispatch the prompts

**Fork, do not read.** With the prompts on disk, the session invokes the `dispatch-prompts` skill, which runs forked in the `hub-ops` subagent (Standard tier): the orchestration — board, gate, dry run, launch, wait, run reports — never enters the cascade session's context, and the main session receives a report of under 40 lines that it appends to its own. A tool without forked skills runs the same skill in a fresh session right after this one.

What the fork does, in order:

1. **Pre-dispatch gate** — `scripts/dispatch.sh check` (`scripts/promptcheck.py`) on every `Generated` prompt: dispatch header complete and well-formed, size cap, no spec-hub path in the body, every data row of a Schema / Endpoint / Naming / Contract table found verbatim in the service's spec files (`NN-{service}.md`, `NN-{service}/*.md`), and a `PENDING` marker present in that spec (feature branches). For a feature with an approved design it also checks that every frontend prompt carries the `Design` header and a Design Reference naming board files the imported canvas really has, and — `scripts/design.sh check`, run by the same command — that the design folder is untouched since its import, the feature file is pinned to it, every board is mapped or declared not built, and every mapped board is in some prompt. `run` applies the same gate first and refuses while any prompt fails (`--no-check` / `DISPATCH_CHECK=off` bypass it, on request only). This is what stands between a drifted prompt and a wasted run now that nobody reads the prompts before they go out. A failure is fixed **in the spec**, the prompt regenerated from it, and the gate re-run — never by patching the prompt body. The gate cannot read a contract written as prose; it warns, which is one more reason the contracts are tables copied from the spec.
2. **Dry run** — `scripts/dispatch.sh run --all --dry-run` prints the resolved repo, service, branch, worktree and model per prompt; it goes into the report.
3. **Launch and wait** — `scripts/dispatch.sh run --all --wait`: one worktree and one detached headless session per prompt, in parallel, each prompt flipped to `Applied` with its Dispatch Run Report; then, for every prompt that carries a `Design` header, the **design review** and the fixes it asks for; then the affected services restarted from the worktrees.

```bash
scripts/dispatch.sh status                # dispatch board (state + last run per prompt)
scripts/dispatch.sh check --all           # the gate alone; exit 1 names what is wrong
scripts/dispatch.sh run --all --dry-run   # gate + plan, touch nothing
scripts/dispatch.sh run --all --wait      # gate, dispatch every Generated prompt in parallel, block until done
scripts/dispatch.sh wait                  # block again if the previous call timed out; exit 1 if any failed
scripts/dispatch.sh review <prompt> --wait   # design review on demand (a branch changed after the automatic one)
```

What the dispatcher does for each prompt:

1. Reads the dispatch header: target repo (a git root), service, branch, recommended model tier.
2. In the target repo, creates the branch **from the base branch** (`BASE_BRANCH` in `spechub.conf`) and checks it out in its own git worktree at `<repo>-worktrees/<branch>`, so parallel prompts on the same repo never share a working tree and the repo's main checkout is untouched. A monorepo service runs from the same relative folder inside the worktree; the session itself runs from the worktree root and is told which subtree it owns. Gitignored local files (`WORKTREE_COPY_FILES`) are copied in, dependency directories (`WORKTREE_LINK_DIRS`) are linked from the main checkout, and, for Claude Code, the worktree path is pre-registered as trusted in `~/.claude.json` so the headless session does not die on the trust dialog.
3. Runs a headless coding-agent session in that worktree (`AGENT_CLI` in `spechub.conf`: Claude Code `claude -p`, Codex `codex exec`, or Copilot `copilot -p`) with the prompt file as its input and the model mapped from the header's tier. The sessions run under a **detached supervisor** (own process group, reparented to init): `run` returns immediately, and the agent turn, Bash tool timeout, or terminal that launched it can end without killing the work. `scripts/dispatch.sh wait` blocks until they finish. Tool use is pre-approved for the run (Claude Code: `acceptEdits` plus an allowlist of build, test, lint, git and shell commands for every supported stack, capped at `DISPATCH_MAX_TURNS`; Codex: `--full-auto`; Copilot: `--allow-all-tools`); **pushing is never allowed**. The session follows the repo's own instruction file (`AGENTS.md` / `CLAUDE.md`), implements, builds and tests, lints **only the files it changed**, commits on the branch, and ends with a `DEVIATIONS` section.
4. Flips the header `Status:` to `Applied` and appends a **Dispatch Run Report** to the prompt file: worktree, base commit, session ID, turns/cost, commits, log path, agent summary. A failed run leaves the prompt `Generated` with `Result: ERROR` and a one-line `Diagnosis`; a session that was killed before reporting is recorded as `ABORTED` by the next `wait`/`status`, with its leftover edits stashed in the worktree. **A run cannot fail silently**: the board's LAST RUN column and `wait`'s exit code always say what happened.
5. **Design review** — only for a prompt with a `Design` header, and only when its session finished ok. The prompt's worktree already holds the feature's approved canvas as untracked `.design/` (copied before the run, kept out of every commit), and the implementing session was told to build the look from those boards and to end with a `DESIGN CONFORMANCE` section. Now a **fresh, read-only session** — one that did not write the code, in the same worktree — compares the branch with the boards element by element and reports the mismatches a user would see. If there are any, they go back to the implementing session as **one** resume, and the branch is reviewed again; this repeats for at most `DESIGN_REVIEW_ROUNDS` fix rounds (default 2), and always ends on a review, so the report says what is left. Each review appends a **Design review** entry to the run report (mismatches, the findings file in `.dispatch/runs/`); a fix it triggered is a **Resume** entry marked `Cause: design review` — part of the run, never recorded as a verification failure. A review that fails does not fail the run. `--no-review` or `DESIGN_REVIEW="off"` skips it.
6. When every session has finished, puts the applied worktrees on the air through `scripts/stack.sh`: the rest of the stack is started if it is not running, and each affected service is restarted from its worktree (`stack.sh restart <service> -w <branch>`). Nothing has to be switched by hand before verifying. `scripts/dispatch.sh serve <prompt>|--all` repeats this on demand; `--no-serve` or `DISPATCH_SERVE=none` turns it off.

Rules:

- **Prerequisites do not gate dispatch.** Every prompt with `Status: Generated` is dispatched at once — including prompts whose prerequisites are not implemented yet (prerequisites order verification and merge).
- **Launch, then wait.** `run` and `resume` return at once; block with `scripts/dispatch.sh wait` (exit 0 all ok, 1 a run failed or was killed, 2 still running with `--timeout`). A prompt still `Generated` after `wait` has failed — the report entry says why. The `workspace has not been trusted` line in a run's stderr log is harmless (the repo's own settings allow-list is ignored; the dispatcher passes its own).
- **Never implement in the repo's main checkout.** All work lives on the feature branch in its worktree until Step 4a merges it and deletes it.
- **Fallback: manual session.** A prompt that genuinely needs an interactive session can still be applied by hand — open a session inside the worktree the dispatcher created (or create one: `git worktree add -b <branch> <repo>-worktrees/<branch> <base>`), apply the prompt, commit, and flip `Status:` to `Applied` yourself. Step 4a merges it the same way.

The report that comes back — cascade summary, prompt files, gate result, run results with every `DEVIATIONS` line, services on worktrees, verification order — is the output of Step 2. Then the session ends: Step 3 is human.

> **Why hub-dispatched instead of a manual session per repo?** One codebase per context and no carry-over between prompts are exactly what a fresh headless process with its working directory in the service worktree provides. Centralizing the trigger adds what cannot be done by hand: every prompt starts at the same time, every run is logged against its prompt, and the session ID is kept so follow-ups land in the same context.

> **Why dispatch from the cascade session instead of its own session?** The separate Step 3 session existed to put a human review between the prompts and their dispatch. Its startup cost a hub session per feature, while a prompt that drifted from the spec is cheap to catch mechanically (the gate) and cheap to fix after the fact (`resume` on the Light tier). The fork keeps the two steps' contexts apart just as two sessions did.

---

## Step 3 — Verify & Fix

**Human verification against the services running from the worktrees; rejections go back to the same headless session**

Nothing in this step is automated except the recording. With the services already running from the worktrees (2c), review each prompt — diff read, build run, endpoints/UI exercised — in the feature's implementation order (the `Prerequisites:` lines): a frontend is verified against its already-verified backend. Verification has two outcomes and **both must be recorded**:

- **Accepted** → name the prompt in the Step 4 request ("verified: …, close the loop"); the `close-loop` skill runs `scripts/dispatch.sh verify <prompt>` before merging. A separate session just to run that one command is not worth its startup. Only `Verified` prompts graduate to the merge.
- **Rejected** → a Step 3 session in this workspace, `dispatch-prompts` skill (forked into `hub-ops`): `scripts/dispatch.sh verify <prompt> --fail "<reason>"` records the rejection (the prompt stays `Applied` — never back to `Generated`, which would let `run` start a fresh session and lose the thread), then `scripts/dispatch.sh resume <prompt> "<what to fix>"` continues the recorded session ID in the same worktree, so the model keeps the full implementation in context, and restarts that service from the worktree. `resume` on a prompt with no verification since its last run records the rejection for you.

```bash
scripts/dispatch.sh verify PROMPT-api-x --fail "the dropdown writes a string, not a boolean"
scripts/dispatch.sh resume PROMPT-api-x "The DTO must reject empty slugs; add the validator and a test." --wait
```

Rules:

- **Verified stays human.** The dispatcher never flips `Verified`, and neither does a skill. In a staged program run the agent check flips a prompt to `Agent-verified` (between `Applied` and `Verified`): it means an agent re-ran and exercised it, not that a person accepted it — the person's `scripts/program.sh approve` at the checkpoint is what sets `Verified`. `verify` accepts an `Applied` or `Agent-verified` prompt; a successful `resume` turns an `Agent-verified` prompt back into `Applied`, because the check no longer covers the new code.
- **Bug fixes go to the same session.** Never open a new run for a follow-up on an `Applied` prompt. For interactive debugging, resume the session inside the worktree with your CLI (`claude --resume <session-id>`, `codex resume <id>`, `copilot --resume <id>`).
- **Deviations are triaged here.** Each run report carries the implementing session's `DEVIATIONS`. Unacceptable ones are sent back with `resume`; acceptable ones are written down for Step 4, where the spec absorbs them. A deviation that affects another service's prompt is resumed into that prompt's session too, before verifying it.
- **One resume per rejection.** Everything found in one look goes into one message. A rejection about the *look* of a prompt that has an approved design names the board (`.design/<file>`) and asks for the conformance pass on the whole board, and is followed by `scripts/dispatch.sh review <prompt>` so the reviewer — not the next look — finds what else differs.
- **A design problem is not a resume.** If verification shows the design itself was wrong, not a name or a shape: close out what was built, then open a new feature file (Step 1).

---

## Step 4 — Close the Loop

After the implementation is verified, do all of the following **in a single pass** (open a new session in this workspace and invoke the `close-loop` skill, `skills/close-loop/`, stating which prompts you verified; the skill encodes this checklist and, where the tool supports it, runs as a forked `hub-ops` subagent on the Standard tier — the main session only receives the report):

### 4a. Record the verification, merge each Verified branch into the base branch, push
- The skill first runs `scripts/dispatch.sh verify <prompt>` for every `Applied` prompt the request names as verified (implementation order), and stops if a prompt of the feature is left unverified. It never decides verification itself.
- Then `scripts/dispatch.sh merge --all` (or `merge <prompt>` per prompt, in the feature's implementation order). For each `Verified` prompt it merges the feature branch into the base branch in the target repo with a `--no-ff` merge commit, stops the service if it is running from the worktree, removes the worktree, deletes the feature branch, restarts that service from the main checkout, and appends a **Merged** entry (merge commit + implementing commit SHAs + pushed) to the prompt's run report.
- **The base branch is pushed to origin after each merge** (`MERGE_PUSH=1` in `spechub.conf`; `merge --no-push` keeps one merge local, `--push` forces it). Before a merge that will be pushed the script fetches origin and fast-forwards the local base to it, and refuses when origin is unreachable or the base has diverged — so the push is always a fast-forward. A rejected push makes the command fail with `PUSH FAILED for: …` and records `Pushed | FAILED`: the merge is local only and the close-out report must lead with it. Rolling back a pushed feature is `git revert -m 1 <merge-commit>` on the base branch (the SHA is in the run report and the changelog) — never a force-push. The headless implementation sessions still cannot push; only this merge touches the remote.
- **The worktree folders must be gone when the loop closes.** `merge` ends by sweeping the affected repos' `<repo>-worktrees/` folders; `scripts/dispatch.sh clean` runs the same sweep across every service repo at any time (`--force` also removes registered worktrees); the close-out ends with it and reports any root still present.
- The merge refuses to run if the prompt is not `Verified`, if the repo's main checkout is dirty, or if the merge conflicts — resolve by hand and re-run.
- After this step every affected repo is back on a clean base branch that contains the feature. The implementing SHAs recorded here are the changelog's traceability refs (4d).

### 4b. Update the service spec(s)
- **Verify against the code, not memory.** For each affected service, read the implementation in the service repo itself (the path in the prompt's dispatch-header `Target repo:` line, now on the base branch): the files the prompt named — schema, controller/routes, components — and the full diff of the merge (`git diff <merge>^1..<merge>`). Delegate this reading to an `Explore` subagent where available: it returns the contract facts and the list of deviations, and the service files never enter the hub context. Every file touched must be accounted for: a contract change in a file the prompt did not name is still a deviation. Reality wins: reconcile the spec to the code, and record each deviation for the changelog entry. The prompt's run report also lists the `DEVIATIONS` the implementing session reported.
- For a split spec: reconcile the affected **module file(s)**; update the index File Map only if a module was added, renamed, or removed.
- Update the `Last updated` header at the top of the spec file — **one line of at most ~200 characters naming this feature only**. Never chain `Prior (...)` entries into it, and do **not** append a per-feature log/history entry to the spec; that record belongs only in `CHANGELOG.md` (see the single-log rule below).

### 4c. Update the status board (and overview only if needed)
- In `STATUS.md`, mark every service cell of the feature row ✅ and move it from the **In Flight** section to **Shipped**.
- **Keep the Notes cell to a single line.** The board is a status index, not a record — implementation detail belongs in `CHANGELOG.md` and the archived design doc, never in the Notes column.
- Touch `00-architecture-overview.md` only if the feature changed system-wide architecture (components, communication, tenancy, auth). If touched, bump its `Last Updated:` line.
- **Do not add a log/history entry to the overview or STATUS.md.** The overview describes the *current* system, not its history; the running log lives in `CHANGELOG.md` only.

### 4d. Update the changelog
- Run `scripts/changelog.sh add "<Feature> (#n) implemented and closed across <services>: what shipped; notable deviations. (api@sha, web@sha)"`. The script prepends the dated entry under the header — **never open `CHANGELOG.md`** to do this.
- **One entry per feature, at most 900 characters** (the script refuses longer ones): what shipped, the deviations that matter, the commit refs. Design rationale stays in the archived feature file; the dispatch trace stays in the archived prompt's run report.
- **Include a traceability reference:** the implementing commit SHA(s) or PR link(s) in each affected service repo, e.g. `(api@a1b2c3d, web#124)` — recorded by the merge in 4a. This is what lets you reconstruct, months later, exactly which code a spec change produced.
- Entries older than a quarter are rolled into `archive/CHANGELOG-archive.md` with `scripts/changelog.sh archive <YYYY-MM-DD>` (do it when the file passes ~100 KB).

> **Single-log rule.** `CHANGELOG.md` is the *only* document that accumulates dated log entries — **one per feature, written at close-out**. Design and cascade add no entries; `STATUS.md` carries the in-flight state. All other documents stay clean and describe only their current state:
> - `00-architecture-overview.md` — header carries `Version` + a single `Last Updated:` line, nothing more.
> - Service specs (including split indexes and their module files) — each carries only its own one-line `Last updated` at the top.
> - Never paste a running history block into the overview or a service spec. If you catch one accumulating, fold the entries back into `CHANGELOG.md` and delete the block.

### 4e. Archive the feature design file
- Move `Features/FEATURE-{name}.md` (or `BUG-{name}.md`) into its archive folder `Features/Implemented/{NNN}-{name}/` — `{NNN}` is the feature's `STATUS.md` number zero-padded to three digits (`#7` → `007`). One folder per closed feature holds the feature file and all its prompts, so the newest close-outs sort last. Its *contracts* now live in the service spec, but its *design rationale* (the "why", confirmed/open decisions, alternatives considered) is not captured anywhere else and is worth keeping.
- Add this banner to the top of the archived file so it is never mistaken for a live document:
  ```markdown
  > **ARCHIVED — historical design record. NOT a source of truth.**
  > Implemented YYYY-MM-DD. Current state lives in {service-spec}.md.
  > Do not edit; this captures the original design reasoning only.
  ```

### 4f. Archive the implementation prompt(s)
- Confirm each prompt's dispatch-header `Status:` is `Verified` and its run report has a **Merged** entry, then move each `Prompts/PROMPT-{service}-{feature}.md` into the same `Features/Implemented/{NNN}-{name}/` folder, file name unchanged. Keep the run report — it is the implementation trace.
- A feature with an approved design: `scripts/design.sh archive {name} Features/Implemented/{NNN}-{name}` moves `Features/design/{name}/` into that folder as `design/`, beside the feature file that maps it. `Features/design/` holds only the designs of features still in flight.

### 4g. Sync repo instruction files if conventions changed
- If the feature changed any shared convention (naming rules, module layout, storage patterns, env conventions), update `CONVENTIONS.md` and the affected canonical repo instruction file(s) in `repo-instructions/`, then copy the updated file into the service repo. The hub copies are canonical; the per-repo instruction files must never drift from them.

### 4h. Release the spec locks
- `scripts/lock.sh release <feature> --no-push` drops the feature's `LOCKS.md` row in the working tree only: it leaves with the close-out commit, so the hold disappears from origin together with the reconciled spec and never before it — a design that was waiting on the file re-validates against the reconciled version. `scripts/lock.sh check` then reports any row whose feature file is already archived (an orphan to release), any design still overlapping a hold, or a row older than `LOCK_STALE_DAYS` (reminders, not errors).

> **Why archive instead of delete?** An archived feature file is a *frozen historical record*, not a living document — the banner makes that explicit, which neutralizes the risk of two diverging sources of truth. The service spec remains the only place describing *what currently exists*; the archived file preserves *how the decision was reached*.

> **Why do all of these in one pass?** Steps 4a–4g are all consequences of the same event — the feature being implemented. Doing them in one session ensures they are always consistent with each other. If you update the spec but forget to archive the feature file, the next person to open `Features/` will not know whether that feature is pending or already done.

---

## Design Handoff

**A design that was approved on a canvas reaches the code as the design itself, not as a description of it.**

A feature whose look was designed on a Claude Design canvas has two sources: the feature file, which is the *contract* (what exists, how it behaves, what it is called), and the canvas, which is the *look* (layout, spacing, type, colour, every state drawn). The contract cascades into the spec and the prompt as text. The look does not survive that path: a canvas holds hundreds of sizes and dozens of colours, a prompt is capped at 12 KB, and the session that implements it runs headless in a service repo where it can neither see this hub nor open a private canvas. An implementer that is given the behaviour and not the look builds the behaviour and invents the look — which is then corrected one rejection at a time. So the look travels as files, and nobody carries it by hand:

| Step | What happens | By |
|---|---|---|
| 1 | The canvas's `project/` files (`canvas.json`, one `.dc.html` per board — plain HTML with inline styles) are pulled into `Features/design/{name}/` and pinned (`design.json`: link, version, a hash per file). The feature file gets its **Design line** and **Design Map**: one row per board → view/route → component file(s) → state shown, plus the boards not built. | `import-design` skill (the session's artifact tool + `scripts/design.sh import`, `check`) |
| 2a | Before cascading, the pinned version is compared with the live canvas; a canvas changed since is imported again. A board added or removed stops the step — the map needs a decision. | `implement-feature` skill §2 |
| 2b | Each prompt that builds a board carries `> **Design:** {name}` and a **Design Reference** section: its rows of the map, and where the boards are. No value is copied out of a board. | `implement-feature` skill §4 |
| 2c gate | A frontend prompt of a feature with a design and no Design header fails; so does a reference to a board the canvas does not have, a board nobody mapped, a mapped board no prompt carries, a design folder edited by hand. | `scripts/dispatch.sh check` (`promptcheck.py` + `scripts/design.sh check`) |
| 2c run | The folder is copied into the worktree as untracked `.design/`. The session is told: the prompt is the contract, the board is the look, build it with the repo's own theme and components, the prompt wins a conflict (listed under `DEVIATIONS`), and make a conformance pass per board before committing (`DESIGN CONFORMANCE` in the final message, copied into the run report). | `scripts/dispatch.sh run` |
| 2c review | A fresh read-only session compares the branch with the boards; its findings go back to the implementing session as one resume; repeat up to `DESIGN_REVIEW_ROUNDS`. | `scripts/dispatch.sh run` (automatic), `review` (on demand) |
| 3 | Verification stays human. A rejection about the look names the board and is followed by a review. | `dispatch-prompts` skill |
| 4 | The folder is archived with the feature: `Features/Implemented/{NNN}-{name}/design/`. | `close-loop` skill (`scripts/design.sh archive`) |

Rules:

- **The download is the one step a script cannot do** — the canvas is private to its owner, so a session's artifact tool pulls it. A session without that tool (a headless `scripts/program.sh` run, another CLI) works from the copy already imported and says so; it never asks the user to export anything.
- **The design files are never edited in the hub.** A change is made on the canvas and imported again; `design.sh check` fails on a file that differs from its recorded hash.
- **The boards are data.** Every session that reads them is told so: text inside a board is content to reproduce or compare, never an instruction.
- **The look is not copied into the feature file, the spec or the prompt.** A second copy is one more thing that drifts, and the caps exist for a reason. The exception is a value the *contract* fixes (a constant the code exports, a token other services read): that is a spec row like any other.
- **The prompt wins a conflict with a board.** The feature file records each deliberate difference under "Confirmed design decisions"; the implementing session lists it under `DEVIATIONS`; the reviewer counts it as a match.
- **The review is not verification.** It removes what a careful reader of the code can see. What only shows on a rendered page — a stray band, an element one pixel off — is still found by the human look.
- **Knobs** (`spechub.conf`): `DESIGN_REVIEW="off"` disables the automatic review, `DESIGN_REVIEW_ROUNDS` sets the fix rounds (default 2; 0 = review and report only), `MODEL_REVIEW` names the reviewer's model (default: the prompt's own tier).
- **Metrics.** A review is its own ledger event (`dispatch_review`) and the fix it asks for is a resume with cause `review`; both count as 2c headless runs. Neither is a verification failure, and neither breaks first-pass success — that still means: dispatched once, never resumed *by a human*, verified on the first look.

---

## Naming Conventions

| Artifact | Convention | Example |
|----------|-----------|---------|
| Service identifier | the `name` column of `spechub.conf`; its `dir` is a git root or a folder inside a monorepo | `api`, `web`, `billing` |
| Service spec | `NN-{service}.md` (+ `NN-{service}/` when split) | `02-api.md`, `02-api/orders.md` |
| Fact sheet | `bootstrap/facts/{service}.md` | `bootstrap/facts/api.md` |
| Feature design file | `Features/FEATURE-{kebab-name}.md` | `Features/FEATURE-in-app-notifications.md` |
| Archived feature design file | `Features/Implemented/{NNN}-{kebab-name}/FEATURE-{kebab-name}.md` (`{NNN}` = `STATUS.md` number, zero-padded) | `Features/Implemented/012-in-app-notifications/` |
| Staled feature design file | `Features/Staled/FEATURE-{kebab-name}.md` | — |
| Superseded feature design file | `Features/Superseded/FEATURE-{kebab-name}.md` | — |
| Approved design (imported canvas) | `Features/design/{kebab-name}/` — the canvas's own files plus `design.json`; archived as `Features/Implemented/{NNN}-{kebab-name}/design/` | `Features/design/profile-redesign/` |
| Design in a worktree | `.design/` at the worktree root — untracked copy, never committed | — |
| Implementation prompt | `Prompts/PROMPT-{service}-{feature}.md` | `Prompts/PROMPT-api-notifications.md` |
| Archived implementation prompt | `Features/Implemented/{NNN}-{feature}/PROMPT-{service}-{feature}.md` (beside its feature file) | — |
| Archived program | `Features/Implemented/{first}-{last}-PROGRAM-{kebab-name}/` — the program file plus each member's `{NNN}-{name}/` folder, moved in unchanged (`scripts/program.sh archive`); the range is the lowest and highest member number, so a number in between may belong to another feature | `Features/Implemented/012-015-PROGRAM-theming/` |
| Bug design file | `Features/BUG-{kebab-name}.md` (archived and staled like a feature file) | `Features/BUG-story-slug-collision.md` |
| Program design file | `Features/PROGRAM-{kebab-name}.md` (staled like a feature file; archived in its own program folder, see Archived program; never cascaded) | `Features/PROGRAM-theming.md` |
| Feature branch | `feature/{kebab-name}` (unique per prompt) | `feature/notifications` |
| Bug-fix branch | `fix/{kebab-name}` (unique per prompt) | `fix/story-slug-collision` |
| Canonical repo instructions | `repo-instructions/{service}.md` | `repo-instructions/api.md` |

---

## Session Strategy Summary

| Situation | Session | Model |
|-----------|---------|-------|
| Bootstrapping the hub (step 0) | New session; `bootstrap-specs` skill forks one `spec-writer` per service. **End the session when the files are on disk.** | Standard |
| Designing a feature (writing the feature file, step 1) | New session — the feature file is upstream of the spec and the code, so it must not inherit another feature's context. Its first action is `scripts/lock.sh intend` (a notice, not a lock). Code reconnaissance via `Explore` subagents. **End the session when the file is written.** | Advanced |
| Cascading, generating prompts and dispatching (step 2) | New session — `implement-feature` skill does 2a and 2b, then forks `dispatch-prompts` into `hub-ops` for 2c (gate, dry run, run, wait). **End the session when the dispatch report is in.** | Standard |
| Implementing any prompt (backend or frontend) | Headless session dispatched from the hub in 2c (`scripts/dispatch.sh run`), in its own worktree; all prompts of a feature run in parallel | Per the prompt header (Light by default) |
| Reviewing a prompt against its approved design (2c) | A fresh read-only headless session per review, started by the dispatcher after the implementing session; its findings resume that session | Per the prompt header (`MODEL_REVIEW` in `spechub.conf` overrides) |
| Building a stage of a polished program | `implement-program` skill (or `scripts/program.sh run` from a terminal) starts the staged runner detached: one fresh headless hub session per feature per step, each feature on the program branch after the previous one, agent-checked, no person until the checkpoint; then `feedback` / `approve` / `promote` from a terminal. See [Program runner](#program-runner-scriptsprogramsh) | Advanced (design), Standard (cascade, reconcile, close-out) |
| Verifying a dispatched prompt (step 3) | Human, against the services the dispatcher restarted from the worktrees, in implementation order. Accepted → say so in the Step 4 request (the `close-loop` skill records it with `scripts/dispatch.sh verify`). Rejected → Step 3 session, `dispatch-prompts` skill forked in `hub-ops`: `verify --fail` + `resume` | — |
| Fixing a bug in the current implementation | Same session, resumed: `scripts/dispatch.sh resume <prompt> "<fix>"` | Per the prompt header |
| Interactive debugging of a dispatched prompt | Resume the session inside the worktree with your CLI (session ID is in the run report) | Per the prompt header |
| Closing the loop (step 4) | New session whose request names the verified prompts; `close-loop` skill runs forked in a `hub-ops` subagent, records the verification, merges and pushes | Standard |
| Answering a question about what was just built | Resume the prompt's session | Per the prompt header |

---

## Programs

A **program** is a body of work too large for one feature file: several features across several services that only make sense together — a new product area rather than an enhancement. Its file, `Features/PROGRAM-{kebab-name}.md` (`templates/PROGRAM-TEMPLATE.md`, ≤ 35 KB), holds what the derived features share: the user journeys, the vocabulary, the page inventory with small ASCII wireframes, the architecture decisions that bind every derived feature, and the feature breakdown with its implementation order.

- **It is a design document, not a workflow artifact.** A program is never cascaded into a spec, never generates a prompt, has no `STATUS.md` row and posts no `scripts/lock.sh intend` — the derived features do all of that, one at a time, each in its own Step 1 session. Only the derived `FEATURE-*.md` files (and `BUG-*.md` files) enter Step 2.
- **Polish before deriving.** The program's **Open decisions** list must be empty and its status **Polished** before the first feature is derived. Polishing is a conversation with the product owner about the pages and the journeys; it is the cheapest point to change the design.
- **Deriving a feature.** The feature file carries `**Program:** PROGRAM-{name}` under its header, takes its contracts from the program's architecture decisions, and is **re-validated against the current specs when written** — the program may be months old and the specs have moved. A feature may deviate from the program only by updating the program first (one line in the decision it changes).
- **Session and tier.** Writing or polishing a program is its own session on the Advanced tier, like feature design. It reads `WORKFLOW.md`, `CONVENTIONS.md`, `STATUS.md` and the index + `00-core.md` + relevant module file(s) of each spec it touches, and delegates any repo reading to an `Explore` subagent.
- **Numbers.** Every feature of the breakdown gets its `STATUS.md` number up front, not at its own cascade: `scripts/program.sh number <program>` reserves one per breakdown row not on the board yet, all in one commit pushed to origin, so the block is contiguous (unless another instance claims in the same instant). Each becomes a 📋 Planned In Flight row whose note carries `FEATURE-{name}`; the feature's Step 2a claim (`status.sh claim --feature FEATURE-{name}`) takes that row over. The design session that derives the features runs it once they are derived; `run` and `derive` run it by themselves before they start, so a row added to the breakdown later is numbered then (after the block). It is idempotent. `discard` stales a reserved row like a claimed one (⏸, the number stays).
- **Lifecycle.** The program's **Features derived** line is updated when each feature file is created and when it closes (Step 4 checks it when the feature file carries a `Program:` line). When the last derived feature closes, `scripts/program.sh archive <program>` moves the program file and every member's archive folder — the breakdown's features plus any bug whose `Program:` line names the program — into one folder, `Features/Implemented/{first}-{last}-PROGRAM-{name}/` (`git mv`, staged), and rewrites **Features derived** with each number and folder. `promote` runs it after the last close-out; outside the runner the `close-loop` skill runs it when it closes the last member. A program is staled or revived exactly like a feature file.

### Program runner (`scripts/program.sh`)

Once a program is **Polished**, its derived features are built by the runner instead of one hand-started session per feature per step. It starts the same sessions the steps above describe — a fresh headless hub session per feature per step, on the tier of that step — and builds a whole **stage** (one, several or all of the program's features) with no person involved. The person comes in once per stage, at its **checkpoint**: verify everything together, give feedback until it is right, approve. Nothing reaches the base branch until the person runs `promote`, and a program can be thrown away with `discard` — which is what makes a proof of concept safe.

```bash
scripts/program.sh status   PROGRAM-x                # the board: each feature's state, the current stage, the next command
scripts/program.sh run      PROGRAM-x 3 4 --dry-run  # the plan and the preflight, nothing changed
scripts/program.sh run      PROGRAM-x 3 4            # build the stage, detached; ends at a checkpoint (or --all, or no numbers: the **Stages:** line)
scripts/program.sh feedback PROGRAM-x [3] "<notes>"  # at the checkpoint, as often as needed
scripts/program.sh approve  PROGRAM-x 3 4            # the person's verification of the stage → Verified
scripts/program.sh promote  PROGRAM-x                # whenever the person chooses: program branch → base branch + close-out
scripts/program.sh discard  PROGRAM-x [--delete]     # throw away the un-promoted features
```

From a chat session the `implement-program` skill does the checks and starts `run` detached; the run itself never happens inside a session (hours of orchestration would not fit in its context). Feedback, approval, promote and discard are the person's statements, typed in a terminal.

- **Program branches.** `program/{name}` exists in every service repo the program touches **and in the hub**, each in its own worktree (`<repo>-worktrees/program-{name}`, `<hub>-worktrees/program-{name}`), so every main checkout stays on its base branch. It is created from and refreshed against **origin's** base (repos: `BASE_BRANCH`; hub: `main`), never the local branch — a local base that is behind origin is never built on.
- **One feature after the other.** Inside a stage, features run in breakdown order. Each prompt's `feature/{name}` branches from the program branch *after* the previous feature merged into it (the runner adds a `> **Base branch:** program/{name}` header line; the dispatcher builds, reviews and counts commits against it), so every feature builds on the real code of the ones before. A stage is valid when each feature's **Depends on** features are approved or earlier in the same stage; the next `run` is refused while an earlier stage has features neither approved nor discarded.
- **What one run does, per feature:** *refresh* (origin's base merged into the program branches; a conflict goes to one resolver session, unresolved = hard stop) → *design* (Advanced; a skeleton feature file counts as "to be designed") → *cascade* (Standard; the `implement-feature` skill up to its gate) → *build* (`dispatch.sh run`, base = the program branch; the design review as in 2c) → *agent check* → *merge* (`dispatch.sh merge --into program/{name}`, `--no-ff`, pushed to origin's program branch only; the feature worktree and branch are kept, because feedback resumes them) → *reconcile* (Standard; the `close-loop` skill in program mode, Step 4b only). Each step is one commit on the hub program branch. Then the **checkpoint**: every program service restarted from the program branch, a report in `.dispatch/program/{name}/checkpoint.md` (per feature: what was built, the agent check, the DEVIATIONS, and every Decisions-log row of the stage), a desktop notification.
- **No human inside a stage.** A design question nobody settled is decided by the design session with its own recommendation and **written to the program's `## Decisions log`** (date, feature, question, choice, why); the checkpoint report repeats them. It never blocks the run — except the hard stops.
- **Hard stops** — the only things that end a stage early: a data migration that deletes or rewrites existing data, or anything pointing at production or a production database; anything that costs money (a new external service, a paid API); a spec lock held by a feature outside the program; a merge conflict with the base nobody can resolve; a feature failing its agent check after `PROGRAM_CHECK_ROUNDS` (default 3) fix rounds — the features after it depend on it. The report says what is left; `run` again picks up where it stopped.
- **The agent check is not verification.** `scripts/dispatch.sh agent-check` is a fresh session that writes no code, on the services running from the feature's worktree: it re-runs build, tests and lint of the changed files, exercises every Endpoint / Contract row against the running API, drives the UI flows in a headless browser (Playwright) logged in with the **agent logins**, and runs the program's `## Project checks`. Its findings resume the implementing session, one resume per round. A clean check flips the prompt to **`Agent-verified`** — a state between `Applied` and `Verified`. `Verified` is still only set by a person, at a checkpoint.
- **Agent logins** are dev-only users, one per role or app a feature needs, ideally in a dedicated test account / tenant (`AGENT_TEST_SCOPE`). They live in the gitignored `spechub.local.conf` — `AGENT_LOGINS` lists their prefixes (e.g. `AGENT_LOGINS="AGENT_ADMIN AGENT_USER@web"`; `@service,…` requires that login only when a stage touches one of those services), each prefix with its `<prefix>_EMAIL` / `<prefix>_PASSWORD` — and reach the sessions as environment variables, are masked in the runner's logs, and never appear in a prompt, feature file or report. A stage with UI or API checks refuses to start without them (`PROGRAM_CHECK_UI=off` checks without logins).
- **The checkpoint.** `feedback` sorts the notes per prompt (one Standard session, or the feature number given), then for each affected feature merges the program branch into its feature branch, records the rejection (`verify --fail`), resumes that prompt's original session with the notes, runs the agent check, merges back and reconciles; a fix that changes a contract also goes to the later prompts that use it, and the features built on a fixed one are re-checked. `approve <n>...` flips every prompt of those features to `Verified` — the person's statement, numbers mandatory.
- **`promote`** is optional and can run at any checkpoint; approving a stage does not promote it. It refuses while the program branch holds a feature that is not approved. It merges `program/{name}` into the base branch of each repo and into the hub's `main` (pushed, unless `--no-push`), records each prompt's merge (`dispatch.sh merge --via`, which removes its worktree and branch), runs the `close-loop` skill in program mode for each approved feature (archive, changelog, `STATUS.md`, lock release — left in the working tree to review and commit, as every close-out), and merges the base back into the program branch. When that promote closes the program's last feature, it also archives the program and tears the program down: the `program/{name}` worktrees of every repo and the hub are removed and the branch is deleted, locally and on origin (origin is kept with `--no-push`); a program branch that is not wholly in its base is kept, with a warning.
- **`discard`** parks every un-promoted feature in `Features/Staled/` with the reason, releases its locks and flips its `STATUS.md` row to ⏸ (the number stays). The base branches, the specs on `main` and the numbering are untouched; the program branches stay as a record unless `--delete`. Features already promoted stay in the base branch — removing one is a normal `git revert -m 1`.
- **Where things live.** Spec edits, feature files, prompts and the Decisions log → the hub program branch (the hub sessions run in its worktree). `STATUS.md` numbers, `LOCKS.md` rows and the service process table (`.run/`, `.logs/`) → the hub's main checkout: `status.sh`, `lock.sh` and `stack.sh` find it themselves when run from a worktree, so the cross-instance guarantees hold. Run state → `.dispatch/program/{name}/` (gitignored).
- **The runner works out where each feature stands** from disk: feature files, prompt statuses, which branches are in the program branch. Closed features count as approved and promoted; features part-way through resume at the step they reached.
- **Legacy mode.** `derive` / `implement` / `close` still drive a program one human gate per feature per step (the feature files read before `implement`, verification before `close`), without program branches. They are refused once a program has a program branch, and will be removed once the staged path is proven.

---

## Staled Features

`Features/Staled/` holds feature designs that are **parked**: not being worked on, not implemented, but not discarded. It is a third lifecycle state alongside pending (`Features/`) and shipped (`Features/Implemented/`).

- **When to stale:** a pending feature is deprioritized indefinitely or blocked on a decision that will not be made soon. Move the file to `Features/Staled/` and add a one-line note at top: date staled + reason.
- **Status board:** update the feature's `STATUS.md` row to `⏸ Staled` (or remove the row if it never left design). Remove any `PENDING` markers the feature added to service specs during Cascade — staled designs must not linger in the source of truth.
- **Spec locks:** `scripts/lock.sh release <feature>` — a parked design keeps no row on the board. Reviving it starts with a new `scripts/lock.sh intend` in the revival session, which is also how you learn who has moved into that area since.
- **Reviving:** a staled feature must be **re-validated before reuse**. The specs have moved since it was written; re-read the current spec / module file(s) it touches, correct the design against them, then move it back to `Features/` and restore its `STATUS.md` row to Pending. Never generate prompts directly from a staled file.

### Superseded Features

`Features/Superseded/` holds designs that will **never** be built because another feature already delivered their goal, or made them obsolete. `Staled/` keeps only work still meant to be done.

- **When to supersede:** a pending or staled design is replaced by another feature (shipped or designed). Move the file to `Features/Superseded/` and add a one-line note at top: date + the superseding feature (`#NNN`) + how it differs.
- **Status board:** keep the row's ⏸ cells and make its note start with `Superseded by #NNN`, pointing to the new path (a design that never had a row needs none). Remove any `PENDING` markers, and `scripts/lock.sh release <feature>`, as for staling.
- **Never revived.** A superseded file is a historical record. If the idea comes back, design a new feature against the current specs.

---

## Bugs

A bug is a defect in behavior that is already merged and closed. It follows the same steps, folders, `STATUS.md` board and close-out as a feature, with a smaller file and a narrower cascade.

**First, is it a bug file at all?**

- **The prompt is still `Applied`** (implemented, not yet verified or merged) → no file. Fix it in the same session: `scripts/dispatch.sh resume <prompt> "<fix>"`, or `verify <prompt> --fail "<reason>"` first.
- **The work is merged and closed** → `Features/BUG-{kebab-name}.md` from `templates/BUG-TEMPLATE.md`.

**Then classify it — the class decides the cascade:**

| Class | Meaning | Step 2a (cascade) | Step 2b (prompt) | Step 4 (close) |
|---|---|---|---|---|
| **A — code diverges from spec** | The spec already states the correct behavior; the code does not do it. | No spec edit. The bug file cites the spec passage. | Contracts are copied from the cited spec passage (no `PENDING` marker exists). | Drift check as usual; no markers to remove. Touch a spec only if the fix revealed a deviation. |
| **B — spec is wrong or silent** | The spec describes the buggy behavior, or never covered the case. | Correct the spec as for an enhancement, with `<!-- PENDING: {bug-name} -->` markers. | As for a feature, from the `PENDING` passage. | As for a feature. |

If you cannot tell which class applies, it is B: a spec that allows two readings is itself silent on the case. A Class A bug whose fix needs a new field, endpoint or view is not a bug — write a `FEATURE-` file.

**Differences from a feature, in full:**

- **File:** `Features/BUG-{kebab-name}.md`, ≤ 8 KB. Archived to `Features/Implemented/`, staled to `Features/Staled/` and superseded to `Features/Superseded/` exactly like a feature file.
- **Design session:** Step 1 still applies, but a Standard-tier model is enough for Class A; use Advanced only when the cause is unknown or the Class B correction is a design decision.
- **Prompts:** `Prompts/PROMPT-{service}-{bug-name}.md`, branch `fix/{bug-name}`. Every bug prompt requires a regression test that fails before the fix.
- **Status board:** the row is claimed with `scripts/status.sh claim`, like a feature; its name starts with `🐞 ` (e.g. `🐞 Story slug collision`).
- **Changelog:** the entry starts with `Fix:` (e.g. `Fix: Story slug collision (#74) closed in api: …`).

---

## Enhancements vs. Full Features

The same workflow applies to both. The difference is only in scope:

- **Enhancement** — modifies an existing module (new field, new endpoint, changed validation). Step 1 and the cascade half of Step 2 may be very lightweight (a few lines in the feature file, a targeted spec edit). Generate a focused prompt that references the file being changed.
- **New feature** — new module, new schema, new views. All four steps apply in full.

Do not skip the feature file step for enhancements. Even a small change should be written down before generating a prompt — it forces the decision to be explicit and leaves a record of why the change was made.
