# PROGRAM — {Name}

**Status:** Designing (UX) | Polished (ready to derive features) | In progress ({n} of {m} features closed) | Done
**Scope:** {affected service identifiers, from spechub.conf}
**Features derived:** {none yet | `FEATURE-a`, `FEATURE-b`, … in implementation order}
**Stages:** {optional — the default stages of the staged program runner, e.g. `1 2 | 3 4` (`scripts/program.sh run` with no numbers builds the first group not yet approved); omit the line to always name the stage}

> **What this file is.** A program is a body of work too large for one feature file: several features across several services that only make sense together. This file holds the shared design — the user experience, the vocabulary, the page inventory, the architecture decisions every derived feature must respect, and the feature breakdown with its order. It is **never cascaded** into a spec and **never generates a prompt**; only the derived `FEATURE-*.md` files do. Target ≤ 35 KB. Wireframes are ASCII and small; code reconnaissance goes to an `Explore` subagent, never pasted here.

## Problem

{What is hard or impossible for the user today, in a paragraph. Name the existing modules/specs this builds on.}

## Vocabulary

| Term | Meaning | Lives in |
|---|---|---|
| {term} | {one line} | {service / collection / file} |

## User journeys

### {Actor} — {journey name}
1. {step — one line each; name the page in the inventory}

## Page inventory

| # | Page | Route | Service | Who | Purpose |
|---|---|---|---|---|---|
| 1 | {name} | `{route}` | {service} | {role} | {one line} |

### {Page needing a wireframe}
```text
{ASCII wireframe, ≤ 25 lines}
```
{Behavior notes: states, actions, what happens on save.}

## Architecture decisions

{Numbered. Each: the decision, two or three lines of why, and the alternative rejected. These bind every derived feature.}

## Feature breakdown

| # | Feature file | Services | Depends on | Tier | Summary |
|---|---|---|---|---|---|
| 1 | `FEATURE-{name}` | {services} | — | {Light/Standard/Advanced} | {one line} |

**Implementation order:** {1 → 2 → (3 ∥ 4) → 5}

## Project checks

{Optional. What the staged runner's agent check must also run for every feature of this program, beyond build, tests, contract rows and UI flows — one bullet each, with the repo it runs in, e.g. "- in `web`: `npm run seed:demo`, then reload the changed pages". Delete the section when there is none.}

## Open decisions

- {Must be empty before the program is marked Polished and the first feature is derived.}

## Decisions log

{Written by the staged program runner (`scripts/program.sh run`): every design question a headless design session decided on its own, so nobody had to be asked inside a stage. The checkpoint report repeats the rows added in that stage; the product owner reviews them there. Empty until the first staged run.}

| Date | Feature | Question | Choice | Why |
|---|---|---|---|---|

## Lifecycle

- [ ] UX polished with the product owner (status → Polished)
- [ ] First feature derived (each derived feature file carries `**Program:** PROGRAM-{name}` and is re-validated against the current specs when written)
- [ ] All derived features closed → move this file to `Features/Implemented/`
