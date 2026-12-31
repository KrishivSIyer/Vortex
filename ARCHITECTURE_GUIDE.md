# Vortex / JARVIS-Ops — Complete Architecture & How-It-Works Guide

This guide explains **every major file**, **every pipeline stage**, and **every subtle detail** in `C:\Users\krish\jarvis-ops` so you can confidently explain or debug any part of the system.

---

## 1. Big-Picture Architecture

Vortex has two connected layers:

1. **Hermes (Web UI Intake & Router)** — powered by local Ollama (`qwen3.5-4b-64k`).
   - All prompts enter through the **Hermes Intake** chatbox in the Mission Control Web UI (`vortex` / `http://127.0.0.1:8080`).
   - Hermes classifies every message into one of three intents:
     - **`chat`** — general Q&A, answered directly by Ollama.
     - **`repo_setup`** — creating a folder / initializing a Git repo, executed **natively by Hermes** (`git init` + initial empty commit).
     - **`coding`** — building or modifying code, **automatically escalated to Vortex**.
2. **Vortex (PowerShell 7 Coding Pipeline)** — `orch.ps1` + the `JarvisOps` module in `src/`.
   - Runs a structured, isolated, fail-closed pipeline where **`agy_cli`** acts as the manager (`spec`, `plan`, `critic`) and **`opencode_cli`** acts as the builder (with `agy_cli` as automatic failover).

```mermaid
flowchart LR
    U[You in Browser] --> H["Hermes Intake\n(Ollama qwen3.5-4b-64k)"]
    H -->|intent: chat| R[Direct Reply in Chat]
    H -->|intent: repo_setup| G["Native git init\n+ initial commit"]
    H -->|intent: coding| V["Vortex Pipeline\n(orch.ps1)"]
    V --> S["SPEC (agy_cli)"]
    S --> P["PLAN (agy_cli)"]
    P --> A{"Approval Gate\n(y / n in UI)"}
    A -->|Reject| X[Status: REJECTED]
    A -->|Approve| B["BUILD (opencode_cli\n-> fallback agy_cli)"]
    B --> VF["VERIFY GATE\n(PS / npm / pytest)"]
    VF --> C["CRITIC (agy_cli)"]
    C -->|REQUEST_CHANGES| B
    C -->|APPROVE| D["DONE + HANDOFF.md\n+ Vortex Chat Outro"]
```

---

## 2. File-by-File Map

### Root Files
| File | What it does |
|---|---|
| `orch.ps1` | Main CLI entry point. Supports `run`, `task`, `verify`, `status`, `clean`, `help`. Accepts `--prompt`/`-p`, `--repo`/`-r`, `--mode`/`-m` (`gated`/`auto`/`guided`), `--mock`, and `--config`/`-c`. Always loads `$PSScriptRoot\orchestrator.json` by default so it never falls back to built-in defaults when run from another directory. |
| `orchestrator.json` | Single source of truth for agent profiles (`agy_cli`, `opencode_cli`, `ollama_local`), role priority lists (`triage`, `spec`, `planner`, `builder`, `critic`), token budgets (`max_spec_tokens`, `max_plan_tokens`, `max_build_tokens`, `max_log_lines`), retry/parallel limits, and TTS settings (`ultron`). |
| `AGENTS.md` | Global engineering rules for AI agents operating on this repo ($0 cost, PowerShell 7 stack, fail-closed safety, deterministic verification). |
| `ARCHITECTURE_GUIDE.md` | This document. |

### `src/` — The `JarvisOps` PowerShell Module
| File | What it does |
|---|---|
| `src/JarvisOps.psd1` / `.psm1` | Module manifest & loader. Dot-sources every `.ps1` file under `Core`, `Safety`, `Slasher`, `Agents`, `Verify`, `TTS`, and `Integrations`, then exports public functions. |
| `src/Core/Config.ps1` | `Get-OrchConfig`, `Test-OrchConfig`, `Get-DefaultOrchConfig`. Validates modes, role/profile references, retry bounds, token budgets, and TTS config. |
| `src/Core/State.ps1` | Atomic JSON state machine saved at `<repo>\.runs\task-<id>\state.json`. Allowed phases: `INTAKE`, `SPEC`, `PLAN`, `APPROVAL`, `BUILD`, `VERIFY`, `CRITIC`, `HANDOFF`, `DONE`, `REJECTED`, `FAILED`. |
| `src/Core/GitOps.ps1` | Git helpers: `Initialize-OrchTargetRepo` (creates missing dirs, runs `git init`, makes initial empty commit), `New-OrchWorktree`, `Remove-OrchWorktree`, `New-OrchCheckpoint`, `Invoke-OrchRollback`, `Get-OrchChangedFiles`, and `Get-OrchCompactDiff` (includes newly created **untracked** text files as synthetic unified diff blocks). |
| `src/Core/Herder.ps1` | `Invoke-OrchTaskPipeline` (full end-to-end pipeline for one task) and `Start-OrchHerd` (parallel worktree runner using `Start-ThreadJob`). Also handles local `--prompt` intake, gated approval pausing, per-stage `[STAGE:<role>] Agent: <profile>` logging, `-OnRetry` self-healing loop, and writing `HANDOFF.md` + `metrics.json`. |
| `src/Agents/Router.ps1` | `Invoke-AgentRole`, `Get-OrchRoleCandidate`, `Resolve-OrchRoleName`. Walks a role's priority list in `orchestrator.json` and automatically fails over to the next agent on timeout, HTTP 429, rate limit, non-zero exit code, or sandbox block. |
| `src/Agents/CliAdapter.ps1` | `Invoke-AgentCli`, `Invoke-OpenAIAgentEndpoint`, `Invoke-MockAgentAdapter`. Runs external CLIs with timeout protection and sandbox enforcement. Resolves Windows `.exe`/`.cmd`/`.bat` shims via `Get-Command` so npm-installed tools like `opencode` (`opencode.cmd`) launch cleanly through `ProcessStartInfo`. |
| `src/Safety/SafetyGate.ps1` | `Test-OrchSafety`. Fail-closed risk detector that downgrades `auto` mode to `gated` when touching sensitive areas (auth/crypto, secrets/env, migrations, dependencies, CI/CD configs) or unsandboxed CLIs. |
| `src/Slasher/RepoMap.ps1` | Builds a compact AST/file summary of the target repo while respecting `exclude_globs`. |
| `src/Slasher/Budget.ps1` | Estimates tokens (`~4 chars/token`), enforces phase token caps, and computes `New-OrchCompressionReport` (`RawTokens`, `SlashedTokens`, `PercentSaved`). |
| `src/Slasher/LogTrim.ps1` | Trims noisy failure output to `max_log_lines` before sending retry feedback to the builder/critic. |
| `src/Verify/VerifyGate.ps1` | `Invoke-OrchVerifyGate`, `Invoke-CriticReview`, `Invoke-VerifyAndCriticLoop`. Change-aware checks: runs `PSScriptAnalyzer`/`Pester` only if PowerShell files / `tests/*.Tests.ps1` exist in the target repo; otherwise checks for `npm test` (non-placeholder `scripts.test`), `pytest`, or skips cleanly. Passes `-WorkingDirectory $WorktreePath` to the critic. |
| `src/TTS/JarvisVoice.ps1` | Async TTS notifications (Piper `ultron` preset with Windows SAPI fallback and quiet hours). |
| `src/Integrations/GitHubOps.ps1` | `Get-OrchGitHubIssue` (`gh issue view`) and `Publish-OrchPullRequest` (`gh pr create`). Completely skipped during local `--prompt` runs. |

### `web/` — Mission Control Web UI (Zero npm dependencies)
| File | What it does |
|---|---|
| `web/server.mjs` | Local HTTP + SSE bridge bound strictly to `127.0.0.1:8080` (`VORTEX_WEB_PORT`). Uses Node.js built-ins only. Serves static assets, `/api/health`, `/api/preflight`, `/api/stream` (SSE), `/api/run`, `/api/approve`, `/api/reject`, `/api/stop`, and `/api/chat` (the unified Hermes classifier & native `repo_setup` executor). |
| `web/public/index.html` | Full-viewport 2-column dark cockpit layout: 48px top bar (brand + clickable preflight dots + Live/State/TTS pills), left **Hermes Intake** chat, right stacked **Pipeline & Approval Gate** (with role labels under every step) + **Live Logs** terminal + collapsible **Agents & Worktrees** strip. |
| `web/public/style.css` | Edge-to-edge dark theme (`#09090b` / `#111114` / `#050507`, hairline `#27272a` borders), connected 8-step stepper with glow/pulse states, typing dots, blinking streaming cursor. |
| `web/public/app.js` | Connects SSE `/api/stream`, renders live **Hermes** typing dots & streamed replies, auto-escalates `coding` intents to Vortex, shows a live **`Vortex`** progress bubble inside the chat, and posts the final completion outro with the worktree location and tokens saved. |
| `web/tests/server.test.mjs` | Offline Node unit tests (`node --test web/tests/server.test.mjs`) covering validation, injection safety, mock `spawn`, approval gate `y\n`/`n\n`, preflight parsing, Hermes JSON classification, and native `repo_setup`. |

### `scripts/` & `prompts/` & `tests/`
| File | What it does |
|---|---|
| `scripts/Start-VortexWeb.ps1` | Launcher invoked by the global `vortex` shortcut (`C:\Users\krish\AppData\Roaming\npm\vortex.cmd`). Auto-starts `ollama serve` hidden if port `11434` isn't responding, opens the browser (unless `-NoBrowser`), and starts `node web\server.mjs`. |
| `scripts/Test-StackWiring.ps1` | Preflight doctor check for `orchestrator.json`, Ollama reachability/model, and CLI tools (`agy`, `opencode`, `herdr`, `gh`, `git`). Powers the clickable top-bar preflight strip in the Web UI. |
| `prompts/*.md` | Role templates loaded by `Get-AgentPromptTemplate` for `spec`, `planner`, `builder`, and `critic`. |
| `tests/*.Tests.ps1` | Pester 5 test suite (11 files, 99 tests) verifying config, routing, safety gate, token slasher, git/state, verify gate, voice, wiring, local prompt, approval pause, and Web UI layout. |

---

## 3. How Every "Small Thing" Actually Works

### A. How `TokensSavedPct` is calculated
During **Stage 4 (Token Slasher)** in `Herder.ps1`:
1. `raw_tokens` = estimated token count (`~4 chars/token`) of **all** source files in the target worktree (`*.ps1`, `*.psm1`, `*.py`, `*.js`, `*.ts`, `*.cs`).
2. `slashed_tokens` = estimated token count of the compact **Repo Map** (`Get-OrchRepoMap`) after applying `exclude_globs` and capping at `max_spec_tokens` (8000).
3. `percent_saved` = `((raw_tokens - slashed_tokens) / raw_tokens) * 100`.
- Why `jarvis-ops` shows `~97%`: it has many `.ps1` files compressed into a small repo map.
- Why an empty worktree shows `0.00%`: `raw_tokens` is `0`.

### B. How the Gated Approval Pause works
In `gated` mode (during real runs, or when `-ApprovalPrompt` is passed in tests):
1. `Herder.ps1` updates `state.json` phase to `APPROVAL`.
2. It prints the first 12 lines of `PLAN.md` and `Awaiting approval [y/n]:` directly to `[Console]::Out` and calls `Flush()` immediately (so it doesn't pollute the function's returned `PSCustomObject` and doesn't buffer).
3. `web/server.mjs` watches stdout line-by-line via regex (`APPROVAL_PROMPT_PATTERN`), flips state to `awaiting_approval`, glows the **Approval** step amber, and pulses **Approve / Reject**.
4. Clicking **Approve** or **Reject** writes `y\n` or `n\n` to the child process's `stdin`, which `[Console]::In.ReadLine()` receives. Anything other than `y`/`yes` exits cleanly with `Status: REJECTED`.

### C. Why the Critic can review brand-new untracked files
Standard `git diff -U3 HEAD` returns **empty** for brand-new untracked files. `Get-OrchCompactDiff` in `src/Core/GitOps.ps1` also checks `git ls-files --others --exclude-standard` and appends synthetic `new file mode 100644` unified diff blocks for untracked text files so the Critic always sees what the builder created (without staging anything).

### D. How the self-healing retry loop works
`Invoke-VerifyAndCriticLoop` runs up to `max_retries_per_milestone` (default `3`). If **Verify** or **Critic** fails (`VERDICT: REQUEST_CHANGES`), `Herder.ps1` passes an `-OnRetry` callback that re-invokes the builder (`opencode_cli`) with the trimmed failure/critic feedback before running Verify & Critic again.

### E. Why uncommitted files aren't copied into a new worktree
`git worktree add -b orch/task-<id> <path> HEAD` creates an isolated checkout of **committed** files from `HEAD`. Any untracked files sitting in the target repo folder will **not** appear in the worktree until you commit them first (`git add . && git commit -m "baseline"`).

### F. Why `opencode` works on Windows now
`opencode` is installed via npm as `opencode.cmd`. `[System.Diagnostics.ProcessStartInfo]` with `UseShellExecute = $false` won't search for `.cmd` shims automatically, so `CliAdapter.ps1` resolves commands with `Get-Command -CommandType Application` (matching `.exe`, `.cmd`, `.bat`) before launching.

### G. How Hermes handles plain-text replies from small local models
`POST /api/chat` asks Ollama to return strict JSON (`intent`, `reply`, `repoPath`, `prompt`, `issues`). If `qwen3.5-4b-64k` ever ignores the JSON instruction and replies in plain English, `parseHermesDecision` has a deterministic fallback: if your message contains a coding verb (`add`, `build`, `create`, `fix`, `update`, etc.) plus a Windows path or coding noun, it still extracts `{ intent: "coding", repoPath, suggestedPrompt }` and escalates to Vortex.

### H. Security guarantees
- **Local-only:** `web/server.mjs` binds strictly to `127.0.0.1`.
- **No shell injection:** `POST /api/run` validates `issues` as comma-separated integers only (`/^\d+(?:\s*,\s*\d+)*$/`), validates `prompt` (max 4000 chars, no null bytes), and invokes `pwsh` / `git` via strict argument arrays (`spawn` / `spawnSync`) with no shell interpolation.
- **Fail-closed safety:** `SafetyGate.ps1` downgrades `auto` mode to `gated` for sensitive scopes or unsandboxed agents.

---

## 4. Common Commands Cheat Sheet

| Task | Command |
|---|---|
| Launch Web UI (auto-starts Ollama) | `vortex` |
| Launch Web UI on another port | `vortex -Port 8090` |
| Check stack wiring | `.\scripts\Test-StackWiring.ps1` |
| Run a local prompt via CLI | `.\orch.ps1 run --prompt "Build X" --repo "C:\path\to\repo" --mode gated` |
| Run Node unit tests | `node --test web/tests/server.test.mjs` |
| Run full Pester suite (PS7) | `Invoke-Pester -Path .\tests` |
| Run static analysis (PS7) | `Invoke-ScriptAnalyzer -Path .\src -Recurse` |
| Preview a completed run | `Get-Content "<repo>\.runs\task-<id>\HANDOFF.md"` |
