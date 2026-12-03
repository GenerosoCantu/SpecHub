---
name: implement-feature
description: Implement a designed feature or bug fix (FEATURE- or BUG- file in Features/) — cascade it into the service specs, generate its stateless implementation prompts and dispatch them, in one session (WORKFLOW.md Step 2 — 2a, 2b, then 2c forked into hub-ops); formerly cascade-and-prompt. Use when the user says "implement", "implement the feature", "step 2", "cascade", or asks to generate/regenerate PROMPT-{service}-{feature}.md files for a designed feature or bug.
---

> **Session rule:** this step runs on a **Standard-tier** model in a fresh session (switch the model before invoking). It is transcription, not design. When the prompts are on disk, §7 forks the dispatch into `hub-ops`; when its report is in, **end the session**: Step 3 (verification) is human.

# Implement the Feature — Cascade, Prompt & Dispatch (Step 2)

For a feature that has completed Design (Step 1): write its contracts into the service spec(s) (2a), produce one stateless, self-contained prompt per affected service from those spec edits (2b), then dispatch the prompts (2c) by forking the `dispatch-prompts` skill. All three run in this one session, in that order, in one uninterrupted pass — do not stop between them unless the user explicitly asked for a checkpoint (after the cascade, or after the prompts and before the dispatch).

## 1. Required reads — in this order, nothing more

1. `CONVENTIONS.md` — shared conventions every spec edit and prompt inherits
2. `Features/FEATURE-{name}.md` or `Features/BUG-{name}.md` — the feature or bug file (must exist in `Features/`; if it doesn't, stop and run Step 1 first; if it is in `Features/Staled/`, stop — staled designs must be re-validated and moved back before use)
3. For each affected service: its spec. **Single-file spec** (`NN-{service}.md`): read it. **Split spec** (`NN-{service}.md` is an index with a `NN-{service}/` directory): read the index, `NN-{service}/00-core.md`, and **only the module file(s) this feature touches**; read `01-conventions.md` only if env/config, constants or shared shapes are involved.
4. `STATUS.md` — to find the feature's row, if it already has one (the row itself is added by `scripts/status.sh claim`, §3)
5. `spechub.conf` — for each affected service, its `name` is the prompt's `Service` and the git root of its `dir` (resolved against `REPOS_ROOT`; `scripts/stack.sh repos` prints it relative to `REPOS_ROOT` as the 6th field) is the prompt's `Target repo`
6. Only when the feature file has a `**Design:**` line: `scripts/design.sh status <name>` — the pinned canvas version and the board table. **Never read a board file** (`Features/design/…/*.dc.html`): this session routes the design to the implementing session, it does not transcribe it.

Do NOT read every module file, `WORKFLOW.md`, `00-architecture-overview.md`, `CHANGELOG.md`, `bootstrap/`, or unrelated specs. Do not grep `archive/` or `Features/Implemented/`. These are the same files both halves need — that is why they share a session; do not re-read them between 2a and 2b except as §4 requires.

## 2. Preconditions — verify before touching a spec

- The feature file has no unresolved items under "Open design decisions". If any remain, stop and list them to the user — nothing is cascaded, and no prompt is generated, over an open question.
- Bug files: the `Class:` line is `A` or `B`, and "Open questions" is empty. Class A: the cited spec passage exists and states the expected behavior; if it does not, stop and tell the user the bug is Class B.
- Cross-service features: the feature file declares an `Implementation order` line and a `Recommended model tier` per service.
- **A feature with an approved design** (a `**Design:**` line): the hub's copy must be the canvas as it is now, and nobody is asked to fetch it.
  1. With the artifact tool, list the canvas's files (`list`, scope `files`, the URL of the Design line); the result's header names the live **version**.
  2. Same version as `scripts/design.sh status <name>` printed → nothing to do.
  3. A different version, or no folder yet: read every `project/` path of the canvas in one call (`read` with `paths`, default save folder), then `scripts/design.sh import <name> <saved folder> --url <url> --version <version>` and update the version in the feature file's Design line. "N board(s) changed" → continue, and name those boards in the final report. **Exit 3, "BOARD SET CHANGED" → stop**: the Design Map needs a design decision (Step 1, `import-design` skill); nothing is cascaded.
  4. No artifact tool in this session (headless, another CLI): continue with the imported copy and say in the final report that the canvas could not be re-checked. No imported copy either → stop: the design must be imported by an interactive session first.
  5. `scripts/design.sh check <name>` passes. A ✖ about the Design Map is a Step 1 defect — stop and report it; do not complete the map here.

## 3. Cascade (2a)

**Claim the number first — before any spec edit.** Run `scripts/status.sh claim "<Feature name>" <service>... --feature FEATURE-{name} --note "<one line>"` with the affected services' `spechub.conf` names (`--feature BUG-{name}` for a bug file). It fast-forwards the hub to origin, takes the next free number, adds the In Flight row (each service 🔄 Pending) and pushes it as its own commit, so another instance of the stack can never take the same number; it prints the number. Never pick a number or write the row by hand. A name already on the board prints its existing number (a regenerate run). A feature of a program usually already has a number: the runner reserved one per breakdown row (a 📋 Planned row whose note carries `FEATURE-{name}`), and the claim takes that row over — this name, these services 🔄, this note — instead of taking a new number. If it fails (origin unreachable, the hub diverged), stop and report the message: the user resolves it (`scripts/instance.sh sync`, or `--no-push` to claim offline).

**Then hold the spec files — still before any spec edit.** Run `scripts/lock.sh claim <feature> <spec-file>...` with the feature's kebab name (the `{name}` of its `FEATURE-`/`BUG-` file) and every spec / module file this cascade will edit — hub paths such as `02-api/orders.md`, or `api/orders`; a new module file may be named before it exists. The design session posted a coarse **designing** row for this feature; the claim upgrades it to **held** on exactly these files (or extends the hold when run again), as its own commit pushed to origin. If it refuses because another feature *holds* a file, stop and report the holder verbatim: nothing is cascaded over a held file, and no prompt is generated; the user coordinates with the holder or releases that row. A warning that another feature is merely *designing* against a file does not stop you — name it in the report so that designer knows to re-validate. Class A bugs edit no spec: release the intent instead (`scripts/lock.sh release <bug-name>`).

**Class A bug:** skip the spec edit below — the spec is already correct. Only claim the `STATUS.md` row (name prefixed `🐞 `), and record "no spec change; contracts from {cited spec passage}" as the cascade summary. **Class B bug:** cascade the "Spec change" section exactly as for a feature, markers named after the bug.

Write the feature into the affected spec(s) **as if it were already implemented**, in the exact format the surrounding spec uses — module, endpoints, schema/entity, DTO/class names, state slice, views, file/storage changes. Mark every added or changed contract with a `<!-- PENDING: {feature} -->` marker (Step 4 removes them on reconciliation).

- Split specs: edit the relevant **module file(s)**. A new module gets its own file in the directory (`templates/MODULE-TEMPLATE.md`) plus a row in the index file's File Map. Never add module content to an index file.
- Where the feature file's proposed name or shape conflicts with a convention already in the spec, the spec's convention wins — adapt the contract, and note the change for the report.

**Cascade summary — record it, do not pause.** Keep a list of each spec/module file touched and the `PENDING` contracts added, any index-table row, the `STATUS.md` row, and every place the cascade adapted the feature file's proposal to an existing convention. It opens the final report (§8). Then continue straight into §4. Nobody reviews the prompts before they are dispatched: the pre-dispatch gate (§7) checks mechanically that every contract row is in the spec, and a wrong name that slips through is caught at verification and fixed with `resume`.

## 4. Generate the prompts (2b)

**Re-read the cascaded spec/module file(s) from disk first.** Prompts are generated *from the spec text*, never from the feature file or from memory of it. Where the cascade adapted a name or shape, only the spec has the version the implementing session must receive.

File: `Prompts/PROMPT-{service}-{feature}.md`, one per affected service. Service identifiers are the `name` column of `spechub.conf`. Structure: `templates/PROMPT-TEMPLATE.md`.

Every prompt MUST open with the dispatch header:

```markdown
> **Target repo:** {git repo root, relative to `REPOS_ROOT` (e.g. `my-billing` or `my-monorepo`)}
> **Service:** {service id from spechub.conf}
> **Branch:** feature/{kebab-name}   <!-- fix/{kebab-name} for a BUG- file -->
> **Prerequisites:** {PROMPT-file(s) this one depends on — sets verification and merge order, or "none"}
> **Status:** Generated   <!-- Generated → Applied → Verified (a staged program run adds Agent-verified between Applied and Verified) -->
> **Recommended model:** {tier} — {one-line reason, carried from the feature file}
> **Design:** {feature kebab name}   <!-- only when the feature file has a Design line and this prompt builds a mapped board; a frontend prompt of such a feature that builds none: `none — {reason}` -->
```

Header rules the dispatcher (2c, `scripts/dispatch.sh`) relies on: `Target repo` is the git root relative to `REPOS_ROOT` (for a monorepo, the repo, not the service folder) — relative, so a prompt committed in one instance of the stack dispatches into the same repo of whichever instance runs it; an absolute path is still accepted; `Service` names the spechub.conf service, which tells the dispatcher which subtree the prompt owns and which service to restart; `Branch` is `feature/{kebab-name}`, or `fix/{kebab-name}` for a bug (unique per prompt — two prompts on the same repo need two branches); `Recommended model` starts with the tier name (`Light`, `Standard`, or `Advanced`) since it selects the session's model through `spechub.conf`. Prerequisites do not block dispatch — all prompts of a feature run in parallel — they order verification (Step 3) and merge (Step 4), and must reflect the feature file's `Implementation order` line.

Then the body, per WORKFLOW.md Step 2b:

- **Context** — what the feature does, in 2–5 sentences
- **Files to study** — existing repo files to read for patterns (keep it to 3–5)
- **Files to create/modify** — exact paths (for a monorepo service, relative to its folder, e.g. `apps/api/src/...` or stated as such)
- **Schema contract** — field names, types, defaults, indexes, verbatim from the spec
- **Endpoint definitions** — method, path, guard, request/response shape
- **Pattern references** — "follow the same structure as X"
- **Naming rules** — class/DTO names, state slice, route strings, verbatim from the spec
- **Build, test, lint** — the repo's commands; lint only changed files
- Backend prompts: input validation, auth/guard behavior, error/status semantics, required test updates
- Bug prompts: observed vs. expected behavior, the reproduction steps, the suspected cause as a starting point (not a certainty), and a **required regression test that fails before the fix** — from the bug file's "Regression test" section
- Frontend prompts: backend prerequisites, route/view/component changes, state updates, UX states (loading/empty/error/permission), acceptance criteria
- **Prompts of a feature with an approved design** — the `> **Design:** {name}` header line (the dispatcher reads it: it copies `Features/design/{name}/` into the worktree as untracked `.design/` and gives the session the design rules) and a **`## Design Reference`** section:
  - The rows of the feature file's **Design Map** that this service implements, copied mechanically (`sed -n`/`awk`, like every other table). This is the one table that comes from the feature file and not from the spec: the design folder is not built state and never enters a spec. Where the cascade adapted a component path or name, correct that cell to the spec's version.
  - The feature file's **Not built from the canvas** line, verbatim.
  - One line saying where the boards are, in the session's own terms: `The boards are in .design/ at the worktree root (File column).` Never write the hub path of the folder in the prompt body — the gate refuses hub paths.
  - One acceptance criterion: `Every mapped view matches its board — reported per board under DESIGN CONFORMANCE.`
  - **Never copy a size, colour, font or spacing value from a board into the prompt.** The session reads the boards; the size cap is unchanged. A value that appears in a cascaded spec table (because the contract fixes it) is copied from the spec like any other contract row.
  - Every mapped board must be in some prompt's Design Reference — two prompts on one service split the rows between them.

**Size and copy rules (WORKFLOW.md → Context Budget):**

- A prompt is **≤ 8 KB** for an enhancement, **≤ 12 KB** for a new module. Check with `wc -c` before finishing; trim narrative, never contracts.
- Schema, endpoint and naming tables are **copied mechanically** from the cascaded spec file — extract the `PENDING` passage with `sed -n '<start>,<end>p' <spec-file> >> <prompt-file>` (or `awk`), then edit around it. Do not retype or paraphrase a table: retyping costs output tokens and is how spec and prompt drift.
- Narrative is limited to the Context paragraph. Everything else is tables, file lists, and acceptance criteria.
- Lint instruction: tell the session to lint only the files it changed (`npx eslint <files>`, `ruff check <files>`, …), never a repo-wide `lint --fix`.

## 5. Quality gate

A prompt is complete only if a brand-new session in the target repo could implement it without asking a question or reading an unnamed file. Re-read each prompt against that bar before finishing. Do not include spec-hub file paths in the prompt body — the implementing session has no access to this workspace. Every contract in the prompt must appear, character for character, in a `PENDING`-marked spec passage written in 2a (for a Class A bug: in the spec passage the bug file cites); if one does not, fix the spec, not the prompt.

## 6. Mechanical gate — before the fork

Run `scripts/dispatch.sh check --all` (the same gate `run` applies before touching a repo). It checks every `Generated` prompt for a complete dispatch header, the size cap, spec-hub paths in the body, every data row of a Schema / Endpoint / Naming / Contract table found verbatim in the service's spec files, and a `PENDING` marker in that spec; and, for a feature with an approved design, that every frontend prompt carries the `Design` header and a Design Reference naming boards the imported canvas really has, and (`scripts/design.sh check`, run by the same command) that every mapped board reaches a prompt. A **✖** line is fixed here, while the spec and the prompts are still in context: fix the **spec** (or the header), regenerate the prompt from it with the copy rules of §4, re-run the check. Never patch a table row in the prompt by hand to make the check pass. A **⚠** line (prose contracts the gate cannot read, a header row that differs) is reported, not fixed. Do not fork while a ✖ remains — the fork would only refuse.

## 7. Dispatch (2c) — fork, do not read

Unless the user asked for a checkpoint before dispatch, invoke the `dispatch-prompts` skill now (`Skill(skill="dispatch-prompts", args="<feature-name>")`). It carries `context: fork` and runs in the `hub-ops` subagent: the board, the dry run, `run --all --wait`, the wait loop and the run reports stay in that isolated context, and only its report (under 40 lines) comes back here. Do not read the prompts again, do not call `scripts/dispatch.sh run` from this session, and do not poll: the fork blocks until every headless session has finished and the services are restarted from the worktrees. In a tool without forked skills, tell the user to run the `dispatch-prompts` skill in a fresh session next, and end here.

## 8. Finish

Report, in this order: the cascade summary from §3 (spec files changed, `PENDING` contracts, index/STATUS rows, the spec files held in `LOCKS.md`, convention adaptations), the generated prompt files with their sizes and the gate result (§6), then the dispatch report from §7 verbatim (run results, commits, `DEVIATIONS`, the design review's outcome per prompt, services on worktrees), and the order in which the prompts must be verified and merged. For a feature with an approved design, say which canvas version the prompts were built from and whether §2 re-imported it. This report is the review point for the whole step — the user's next action is to verify.

Then tell the user, in one line: **"Step 2 is done — the services run from the worktrees; verify them in the order above (Step 3), then start a new session for Step 4 (`close-loop`) naming the verified prompts."** Do not continue into verification or close-out in this session.
