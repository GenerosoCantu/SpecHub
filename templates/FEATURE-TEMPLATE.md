# FEATURE — {Name}

**Status:** Pending (design)
**Scope:** {affected service identifiers, from spechub.conf}
**Implementation order:** {service → service → service, or "single service"}
**Program:** {PROGRAM-{name} when derived from a program file, else omit this line}
**Design:** {canvas title} — {canvas url} · version {id} · boards in `Features/design/{name}/`   <!-- written by the import-design skill when the look was approved on a Claude Design canvas; else omit this line -->

> **Size budget:** contracts and decisions only. Target ≤ 8 KB for an enhancement, ≤ 15 KB for a new module. Rationale is at most a few lines per decision — the spec gets the contract, the prompt gets the instructions, this file gets the *why*, briefly. Code reconnaissance should be delegated to an `Explore` subagent that returns a summary; do not paste source files here.

## Description

{What the feature does from the user's perspective.}

## Data Model

{New/changed fields, types, defaults, indexes — per entity, per service.}

## API Shape

{Endpoint paths, methods, guards, request/response shape.}

## Frontend Contract (when applicable)

{Views/routes affected, component/state ownership, loading/empty/error states, responsive behavior.}

## Design Map (only with a Design line)

{One row per board that is built — start from the table `scripts/design.sh import` prints. Component files are real paths in the service repo. Never restate sizes, colours or spacing here: the boards carry the look.}

| Board | File | View / route | Component file(s) | State shown |
|---|---|---|---|---|
| {board title} | `{Board}.dc.html` | {view or route} | `{path}` | {state the board shows} |

**Not built from the canvas:** `{Board}.dc.html` — {reason}; …

## Backend Contract (when applicable)

{Module boundaries, schema/index changes, validation/auth rules, side effects (file writes, events, jobs), failure semantics.}

## Confirmed design decisions

1. {…}

## Open design decisions

- {Must be empty before Step 2 — prompts are never generated over open questions.}

## Recommended model tier (per service)

- {service}: {Light | Standard | Advanced} — {one-line reason}

## Outstanding work (checklist)

- [x] Intent posted: `scripts/lock.sh intend {name} {services}` (Step 1, the design session's first action; Step 2a upgrades it to a hold on the exact module files)
- [ ] Design imported and mapped — `scripts/design.sh check {name}` passes (Step 1, only with a Design line)
- [ ] Cascade into {spec / module file(s)} as PENDING (Step 2a)
- [ ] Add row to STATUS.md
- [ ] Generate Prompts/PROMPT-{service}-{feature}.md (per service, in implementation order — Step 2b, same session)
- [ ] Gate (`scripts/dispatch.sh check`) and dispatch every prompt (Step 2c, same session, forked into `hub-ops`)
