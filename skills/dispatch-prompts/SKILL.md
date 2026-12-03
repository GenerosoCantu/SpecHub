---
name: dispatch-prompts
description: Dispatch generated implementation prompts from the spec hub (WORKFLOW.md 2c — forked by the implement-feature skill) and fix rejected ones (WORKFLOW.md Step 3) — runs each PROMPT-{service}-{feature}.md as a headless coding-agent session in its own git worktree of the target repo, all in parallel, via scripts/dispatch.sh, behind the mechanical pre-dispatch gate. Use when the cascade session reaches 2c, or when the user says "dispatch", "run the prompts", asks to resume or fix a dispatched prompt, reports a verification failure, or asks to mark a prompt verified.
context: fork
agent: hub-ops
---

> Runs forked in the `hub-ops` subagent (Standard tier) where the tool supports it, so the orchestration never enters the calling session's context; otherwise run it in a fresh session. Request: **$ARGUMENTS** (if empty, or just a feature name: dispatch every `Generated` prompt — the 2c invocation; a rejection or a fix request: the Step 3 invocation, §5).

# Dispatch Implementation Prompts (2c) and Fix Rejected Ones (Step 3)

Run every `Generated` prompt as its own headless session inside a git worktree of its target repo, in parallel, from this workspace, after the pre-dispatch gate has passed. The hub stays the only place that triggers implementation; each prompt still gets a fresh, isolated context in the service codebase. The same skill handles the follow-up of a human verification that failed (§5): the fix resumes the prompt's own session.

## 0. Required reads — nothing more

1. The dispatch header (first ~8 lines) of each prompt in `Prompts/` you are about to dispatch or resume

Do NOT read `WORKFLOW.md`, service specs, feature files, or the prompt bodies — the headless session reads the prompt; you only orchestrate. Do not read a prompt's body to judge the gate's verdict either: the gate compares it with the spec, which you do not open.

## 1. Preconditions

- The prompt(s) exist in `Prompts/` with `Status: Generated`. Check with `scripts/dispatch.sh status`.
- Each header names a `Target repo:` path that exists locally (a git root), a `Branch:`, and — required for monorepos, where several services share one repo — a `Service:` id from `spechub.conf`. `run --all --dry-run` prints the resolved service per prompt; "(none)" means the header needs a `Service:` line.
- **Prerequisites do not gate dispatch.** All prompts of a feature go out together, even when a prerequisite prompt is not implemented yet. Prerequisites only order verification and merge.
- Never dispatch a prompt whose Status is `Applied` or `Verified` — use `resume` for follow-ups on an `Applied` prompt.

## 2. Gate, plan, dispatch

**The gate first.** `scripts/dispatch.sh check --all` (`scripts/promptcheck.py`) checks every `Generated` prompt: dispatch header complete and well-formed, size cap, no spec-hub path in the body, every data row of a Schema / Endpoint / Naming / Contract table found verbatim in the service's spec files, a `PENDING` marker present in that spec (feature branches), and — for a feature with an approved design — the `Design` header and Design Reference of every frontend prompt, the design imported and untouched, every board mapped and every mapped board in a prompt (`scripts/design.sh check`, run by the same command). `run` applies the same gate and refuses while any prompt fails. **A ✖ is never fixed here**: the fix is in the spec, by the session that generated the prompt (its §6) — quote the ✖ lines verbatim in your report and stop. Do not pass `--no-check` or set `DISPATCH_CHECK=off` unless the user asked for it by name. A ⚠ line is reported, not acted on.

**Then the plan.** `scripts/dispatch.sh run --all --dry-run` prints the resolved repo, service, branch, worktree, agent and model per prompt, plus a `design:` line for a prompt that has one; keep that block for the report.

**Then launch and wait.** `run` returns immediately: the sessions run under a detached supervisor that survives the end of this agent's turn, the Bash tool's timeout, or a closed terminal. **Never launch it with `run_in_background`** (a background Bash task dies with the agent that started it — that is how runs get lost). Block on `wait` in the foreground:

```bash
scripts/dispatch.sh status                       # the board, with a LAST RUN column
scripts/dispatch.sh check --all                  # the gate; exit 1 names what is wrong
scripts/dispatch.sh run --all --dry-run          # gate + plan only, touches nothing
scripts/dispatch.sh run --all                    # gate, then every Generated prompt in parallel — returns at once
scripts/dispatch.sh run PROMPT-api-x PROMPT-web-x   # a subset
scripts/dispatch.sh wait --timeout 540           # block; exit 0 all ok, 1 a run failed/was killed, 2 still running
```

Call `wait --timeout 540` with the Bash tool's `timeout` set to 600000 and **repeat it while it exits 2**. Runs take minutes to tens of minutes. Say which prompts are running after the first call.

For each prompt the script: creates `feature/...` from the base branch (`BASE_BRANCH` in `spechub.conf`) in its own worktree (`<repo>-worktrees/<branch>`), copies gitignored local files (`WORKTREE_COPY_FILES`), links dependency dirs (`WORKTREE_LINK_DIRS`), for Claude Code pre-registers the worktree as trusted in `~/.claude.json`, runs the headless CLI named by `AGENT_CLI` there with the model mapped from the header's **Recommended model** tier and tool use pre-approved, then flips the header to `Applied` and appends a **Dispatch Run Report** section to the prompt file. Logs land in `.dispatch/runs/` (gitignored).

**A prompt with a `Design:` header** also gets its feature's approved canvas copied into the worktree as untracked `.design/` (never committed), and its session is told to build the look from those boards and to end with a `DESIGN CONFORMANCE` section. Once that session has finished ok, the script runs the **design review** by itself, before the services are restarted: a fresh read-only session compares the branch with the boards; if it finds mismatches they go back to the implementing session as one resume, and the branch is reviewed again — up to `DESIGN_REVIEW_ROUNDS` fix rounds (default 2). `wait` covers the whole loop. These automatic resumes are not verification failures and are not recorded as such. Do not start a review yourself after `run`; `--no-review` skips it only when the user asks.

When all sessions have finished, the script restarts every applied prompt's service from its worktree through `scripts/stack.sh` (and starts the rest of the stack if it is down), so the user can verify without switching anything by hand. `scripts/dispatch.sh serve --all` repeats that on demand (e.g. after the user stopped the stack).

Optional knobs (environment variables): `DISPATCH_AGENT_CLI` / `DISPATCH_AGENT_BIN` (override `spechub.conf`), `DISPATCH_ALLOWED_TOOLS` (Claude Code), `DISPATCH_DEPS=install` (run the service's install command instead of linking), `DISPATCH_MAX_TURNS`, `DISPATCH_SERVE=affected|none` (restart only the affected services, or nothing), `DISPATCH_CHECK=off` (skip the gate — on request only). Only change them when the user asks or a run failed because of them.

## 3. When `wait` returns

A run cannot fail silently: every session ends with a **Run** entry in its prompt file whose `Result` is `ok`, `ERROR (exit n)` with a `Diagnosis` row, or `ABORTED` (the process was killed; leftover edits are stashed in the worktree). `wait` prints `FAILED:` lines and exits 1 for any of the latter two; a prompt that is still `Generated` after `wait` has failed, whatever the log looks like.

For each prompt, read only its **Dispatch Run Report** section (the last table in the file) — not the JSON log. Report, per prompt:

- Result (`ok` / error), agent and model, turns and cost where the CLI reports them
- Branch, worktree path, commits made
- The agent summary line — surface any `DEVIATIONS` verbatim; they must reach Step 3 triage and Step 4
- For a prompt with a design: the `Design conformance` row of its last Run/Resume entry, and the **Design review** entries — how many reviews ran, the `Mismatches` of the first and of the last one, how many fix rounds they triggered. **When the last review still lists mismatches, read the file its `Findings` row names and quote the lines verbatim**: they are what the user looks at first. A Design review entry with `Result: ERROR` is not a failed run — the prompt is `Applied` and its implementation stands; retry once with `scripts/dispatch.sh review <prompt> --wait`, and report it if it fails again
- Session ID (needed for `resume`)
- Which services are now running from worktrees (the script's `[dispatch] Services on worktrees:` line), with their URLs from `scripts/stack.sh list`

If a run failed, the prompt is left `Generated`; quote its `Diagnosis` row. The common causes are a Bash command outside the allowlist (extend `DISPATCH_ALLOWED_TOOLS` and re-run), a spec gap the agent could not resolve (fix the spec/prompt first; do not patch the prompt body with hub paths), the turn cap (`resume` it), or `ABORTED` — someone or something killed the process; re-run it. With Claude Code, the line `Ignoring 1 permissions.allow entry ... workspace has not been trusted` in a `.stderr.log` is **harmless** (it appears on successful runs too): the repo's own allow-list is ignored, the dispatcher passes its own. Do not report it as the cause of anything.

## 4. Follow-ups go to the same session

Bug fixes, missed edge cases, review comments: never open a new run for them.

```bash
scripts/dispatch.sh resume PROMPT-api-x "The DTO must reject empty slugs; add the validator and a test."
scripts/dispatch.sh wait --timeout 540           # same loop as after run
```

This resumes the recorded session ID inside the same worktree (detached, like `run`), so the model keeps the full implementation in context, appends a **Resume** entry to the report, and restarts that service from the worktree (dev servers serve stale modules after a resume otherwise).

**One resume per rejection, with everything in it.** Put every item the user reported in a single message — never one resume per item.

**When the rejection is about the look of a prompt that has a `Design:` header**, the reported item is rarely the only one. Name the board file in the message (`.design/<file>`, from the prompt's Design Reference) and tell the session to redo its design conformance pass for that whole board, not just the reported element. When the resume has finished, run the design review once more before handing back, so what else differs is found by the reviewer and not by the user's next look:

```bash
scripts/dispatch.sh review PROMPT-web-x --wait   # review → one consolidated fix → review, up to DESIGN_REVIEW_ROUNDS
```

Skip that review for a fix that has nothing to do with the look. For interactive debugging the user can resume the session inside the worktree with their CLI (`claude --resume <id>`, `codex resume <id>`, `copilot --resume <id>`).

## 5. Verification is human — never automate it (Step 3)

The script never flips `Verified`, and neither do you. The design review is not verification either: it removes what a reader of the code can see before the user looks, and the user still decides. The services are already running from the worktrees; the user reviews the diff, runs the build, and exercises the endpoints/UI in the feature's implementation order. **Verification has two outcomes, and both must be recorded.**

- **Accepted** → the user starts the `close-loop` skill in a new session and states which prompts they verified; that skill records the acceptance (`scripts/dispatch.sh verify <prompt>`) right before merging. Only run `verify <prompt>` here yourself when the user explicitly asks to mark a prompt verified without closing the loop yet (e.g. the backend is accepted, the frontend is still under review):

```bash
scripts/dispatch.sh verify PROMPT-api-x
```

- **Rejected** → this skill, in a Step 3 session, because the fix is a `resume`. Run:

```bash
scripts/dispatch.sh verify PROMPT-api-x --fail "the dropdown writes a string, not a boolean"
```

That keeps the prompt `Applied` (the correct state for "implemented, not accepted" — never flip it back to `Generated`, which would let `run` start a fresh session and lose the resume thread), appends a **Verification failed** entry, and records the rejection. Then fix it with `resume` as in §4, and wait for it as in §2.

Recording the rejection is not bookkeeping for its own sake: nothing else writes the failure side, so skipping it makes the pass rate 100% by construction and the board worthless. `resume` on an `Applied` prompt that has no verification since its last run records the failure for you automatically (`--no-verify-fail` opts out), so the honest path is also the default one.

Merging into the base branch is Step 4 (`close-loop` skill → `scripts/dispatch.sh merge`), not part of this skill.

## 6. Finish

Report: the gate result (✔/⚠ per prompt, or the ✖ lines that stopped you), the dry-run plan, which prompts were dispatched or resumed, their states on the board, commits and deviations per prompt, the design review outcome per prompt that has a design (reviews, fix rounds, mismatches left — quoted), which services run from which worktree, and what the user must verify next (with the implementation order from the prompts' `Prerequisites:` lines). Keep the report under 40 lines — it is all the calling session receives.

Verification is human. Once the user has verified, Step 4 (`close-loop`) starts in a **new session** whose request names the verified prompts; do not proceed into either.
