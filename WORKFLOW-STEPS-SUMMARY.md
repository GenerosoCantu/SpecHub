# SpecHub Workflow — Steps at a Glance

Condensed from [WORKFLOW.md](WORKFLOW.md). Rule: **one step per session, one model per step.**

Tier → model (Claude CLI defaults in `scripts/dispatch.sh`, override in `spechub.conf`): **Light = Haiku · Standard = Sonnet · Advanced = Opus**.

| Step | What it does | Session | Model |
|---|---|---|---|
| **0 — Bootstrap** (once per project) | `scripts/bootstrap.sh init`, then `bootstrap-specs` skill: fact sheets → service specs, overview, CONVENTIONS, STATUS, repo-instructions | New session | Standard (Sonnet) |
| **1 — Design** | `lock.sh intend`, then write `Features/FEATURE-{name}.md` (contracts, decisions, per-service tier) | New session | Advanced (Opus) |
| **1 — Design (bug, Class A)** | Write `Features/BUG-{name}.md` citing the spec it violates | New session | Standard (Sonnet); Advanced if cause unknown / Class B |
| **2a — Cascade** | Claim STATUS row + locks, write the feature into the service spec(s) with `PENDING` markers | New session (shared with 2b) | Standard (Sonnet) |
| **2b — Prompts** | Generate `Prompts/PROMPT-{service}-{feature}.md` from the cascaded spec | Same session as 2a | Standard (Sonnet) |
| **2c — Gate + Dispatch** | `scripts/dispatch.sh check` (contract rows verbatim in the spec, header, size, no hub paths, `PENDING`), then `dispatch-prompts` skill: one worktree + headless run per prompt, in parallel, wait, services on worktrees | Same session, forked into `hub-ops` (report only) | Standard (Sonnet) |
| **2c — Implement** (per prompt) | Headless session in the worktree implements the prompt | Headless, auto-spawned | Per prompt header (Light/Haiku by default) |
| **3 — Verify** | Read diff, build, exercise endpoints/UI, in implementation order | Human decision | — |
| **3 — Reject / fix** | `dispatch-prompts` skill: `dispatch.sh verify --fail` + `resume "<fix>"` | New session (forked `hub-ops`); the fix runs in the resumed implementation session | Standard (Sonnet); fix run per prompt header |
| **4a — Verify + merge** | `dispatch.sh verify` + `merge`: merge to base, push, remove worktrees | New session (`close-loop`, forked `hub-ops`) | Standard (Sonnet) |
| **4b — Reconcile specs** | Drift check against merged code (Explore subagent), remove `PENDING` | Same close-loop session | Standard (Sonnet) |
| **4c — Status board** | Move STATUS row to Shipped | Same close-loop session | Standard (Sonnet) |
| **4d — Changelog** | `changelog.sh add` (≤ 900 chars, with commit SHAs) | Same close-loop session | Standard (Sonnet) |
| **4e — Archive feature file** | Move to `Features/Implemented/{NNN}-{name}/` + ARCHIVED banner | Same close-loop session | Standard (Sonnet) |
| **4f — Archive prompts** | Move into the same `Features/Implemented/{NNN}-{name}/` folder | Same close-loop session | Standard (Sonnet) |
| **4g — Sync repo instructions** | Update `CONVENTIONS.md` / `repo-instructions/` and copy them into repos (only if conventions changed) | Same close-loop session | Standard (Sonnet) |
| **4h — Release locks** | `lock.sh release --no-push` | Same close-loop session | Standard (Sonnet) |
| **Stale a feature** | Move to `Features/Staled/`, drop `PENDING` markers, release the lock | Human decision | — |
| **Supersede a feature** | Move to `Features/Superseded/` (note names the superseding `#NNN`), drop `PENDING` markers, release the lock | Human decision | — |

**Design handoff.** A feature whose look was approved on a Claude Design canvas carries the canvas with it: Step 1 imports the board files into `Features/design/{name}/` and maps each board to its component files (`import-design` skill, `scripts/design.sh`); Step 2 re-checks the canvas version, puts the map in every frontend prompt (the gate requires it), copies the boards into each worktree as `.design/`, and runs a design review — a fresh read-only session whose findings go back to the implementing session — before you verify; Step 4 archives the folder with the feature. See `WORKFLOW.md` → Design Handoff.
