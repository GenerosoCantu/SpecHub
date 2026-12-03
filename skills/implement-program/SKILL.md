---
name: implement-program
description: Build a stage of a polished program (PROGRAM- file in Features/) with no person involved — the staged program runner (WORKFLOW.md → Programs → Program runner) designs, cascades, implements, agent-checks and merges each feature of the stage on a program branch, one after the other, and stops at a checkpoint for the person. This skill only checks the request and starts `scripts/program.sh run` detached; the run itself never happens in a chat session. Use when the user says "implement the program", "build stage …", "run features 3 and 4 of the program", "run the whole program", or asks where a staged program run stands.
---

> Runs in the calling session — it is a handful of commands and a short report. Request: **$ARGUMENTS** (the program, and the stage: feature numbers, `--all`, or nothing for the program's default `**Stages:**`).

# Implement a Program Stage

A staged run takes hours of orchestration: one fresh headless hub session per feature per step, the implementing sessions, the agent checks. None of it may happen inside this chat — it would not fit in a session's context, and a stage must not depend on this window staying open. This skill decides whether the run can start, starts it detached, reports the board and **stops**.

**Required reads — nothing more:** the program file's header lines (`sed -n '1,8p' Features/PROGRAM-{name}.md`) and the outputs of the commands below. Do not read `WORKFLOW.md`, specs, feature files, prompts or boards: the runner's sessions do.

## 1. Resolve the request

- The program: a file `Features/PROGRAM-{name}.md`. None matches → stop and list `ls Features/PROGRAM-*.md`.
- The stage: the feature numbers the user named (`3 4`), `--all` for every feature not yet approved, or nothing — then the program's `**Stages:**` line decides (the first group not yet approved). The user names numbers; never pick them yourself beyond that default.
- Feedback, approval, promote or discard requests are **not** this skill: they are the person's statements. Give the user the command to run in a terminal (`scripts/program.sh feedback|approve|promote|discard <program> …`, see §4) and stop.

## 2. Check it

```bash
scripts/program.sh status PROGRAM-{name}
scripts/program.sh run PROGRAM-{name} <n>... --dry-run
```

- `status` says **RUNNING** → a run is going: report the board and the log path, start nothing.
- The program is not `Polished` (the dry run refuses) → stop: its Open decisions are settled with the product owner first.
- The dry run refuses the stage (a dependency neither approved nor earlier in the stage; an earlier stage neither approved nor discarded) → report the refusal verbatim and stop.
- The dry run's **Preflight** lists a problem (uncommitted hub or repo changes, origin unreachable, an agent login missing from `spechub.local.conf`) → report every line and stop. The user fixes it; never commit, edit `spechub.local.conf` or set `PROGRAM_CHECK_UI=off` on their behalf.

## 3. Start it

```bash
scripts/program.sh run PROGRAM-{name} <n>...
```

It returns at once: the supervisor runs detached (its pid and log path are printed). Do not wait for it, poll it or tail its log in this session.

## 4. Report and stop

Under 15 lines:

- the stage started (feature numbers and names), the supervisor pid and `tail -f .dispatch/program/{name}/run.log` to follow it;
- that it ends at a **checkpoint** (desktop notification; report in `.dispatch/program/{name}/checkpoint.md`) or at a **hard stop** (destructive data migration or production / a production database, anything that costs money, a spec lock held outside the program, an unresolvable merge conflict, a feature failing its agent check after the cap) — `scripts/program.sh status PROGRAM-{name}` says which;
- what the person does at the checkpoint, from a terminal: verify the stage on the services (they run from the program branch), then `scripts/program.sh feedback PROGRAM-{name} [<n>] "<notes>"` as often as needed, `scripts/program.sh approve PROGRAM-{name} <n>...` when it is right, and `scripts/program.sh promote PROGRAM-{name}` whenever they choose (or `discard`). Nothing reaches the base branch before `promote`.

Then end the session.
