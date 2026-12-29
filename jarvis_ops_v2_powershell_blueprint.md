# Project Blueprint (V2): JARVIS-Ops — 100% PowerShell 7 AI Coding Orchestrator

> **Purpose:** Complete, end-to-end architectural specification and phased implementation guide for a **100% PowerShell 7 (`pwsh`)** multi-agent coding orchestrator. Designed to be fed directly into an AI coding agent (e.g., Antigravity CLI / `agy`, OpenCode, etc.) to build phase-by-phase with deterministic Pester & PSScriptAnalyzer verification gates.
>
> **Core Challenge Constraint:** **100% Free & Open-Source Stack ($0.00 cost).** Every component—models, agent CLIs, sandboxes, token compression, parallel herding, and Text-to-Speech (TTS)—must run for free using local tools or free-tier APIs.

---

## 1. System Vision & Architecture ("The Best of Both + Our Twist")

JARVIS-Ops V2 combines the strict human-in-the-loop guardrails of a dual-agent cockpit with next-level free-tier engineering:

1. **Dual-Agent Cockpit with Per-Agent Trust Policies:** Coordinates multiple agent CLIs (e.g., `agy`, `opencode`, `aider`, `ollama`) with explicit trust boundaries—e.g., only sandboxed CLIs are permitted in `auto` mode; unsandboxed CLIs are automatically blocked or downgraded to `gated`.
2. **Spec, Plan & Milestone Gates:** Separates **Spec Approval** from **Plan Approval**, and enforces per-milestone human checkpoints in `guided` mode.
3. **Parallel Worktree Herding (`herdr`-style in `pwsh`):** Uses PowerShell 7 `Start-ThreadJob` + isolated `git worktree` directories so you can dispatch multiple GitHub issues concurrently (`.\orch.ps1 run 12,15,18`) without branch conflicts.
4. **The Token Slasher Engine:** Cuts context by 60–80% before every LLM call using native PowerShell AST parsing (`[System.Management.Automation.Language.Parser]`), regex symbol maps for other languages, diff-only retries, and aggressive error-log trimming.
5. **Free-Tier Failover Router:** Routes lightweight tasks to fast/local models and heavy reasoning to your strongest free-tier CLI, automatically rotating to a backup provider on HTTP 429 rate limits or timeouts.
6. **Adversarial Reviewer + Git Auto-Rollback:** Creates lightweight Git checkpoints after each passing milestone. If a retry makes tests worse, it auto-rolls back. Before PR creation, a separate **Critic Agent** reviews *only* the `git diff` and original spec to catch edge cases.
7. **Async JARVIS TTS Bus:** Non-blocking background `Start-ThreadJob` audio alerts via local **Piper TTS** (with built-in Windows `System.Speech.Synthesis` as a zero-install fallback).

### End-to-End Execution Pipeline

```text
[1. Trigger]          .\orch.ps1 run 12,15 --mode gated
        │
        ▼
[2. Parallel Herd]    Spawn isolated Git Worktree + ThreadJob per issue
        │             (Branch: orch/task-<id>)
        ▼
[3. Safety & Trust]   Scan issue text + agent trust policy -> Fail-closed downgrade
        │             (Unsandboxed CLI or sensitive scope => auto -> gated)
        ▼
[4. Token Slasher]    Build AST/Symbol Repo Map + Enforce hard token budget
        │
        ▼
[5. Spec Gate]        Generate SPEC.md (scope, acceptance criteria, non-goals)
        │             [Human Approval: ALL modes] + JARVIS: "Spec ready"
        ▼
[6. Plan Gate]        Generate PLAN.md broken into discrete Milestones (M1, M2...)
        │             [Human Approval: guided / gated] + JARVIS: "Plan ready"
        ▼
[7. Milestone Loop]   For each Milestone in PLAN.md:
        │               ├── Builder Agent implements milestone in worktree
        │               ├── Verify Gate (PSScriptAnalyzer / Pester / repo tests)
        │               ├── Fail? -> Slash logs -> Retry (Auto-Rollback if worse)
        │               ├── Pass? -> Create Git Checkpoint commit
        │               └── [Human Approval: guided mode only]
        ▼
[8. Critic & Audit]   Post-build Diff Safety Audit + Adversarial Reviewer Agent
        │             (Critic sees ONLY Spec + git diff; rejects => back to Builder)
        ▼
[9. Handoff & PR]     Generate HANDOFF.md + Metrics -> gh pr create -> JARVIS: "PR ready"
```

---

## 2. 100% Free & Open-Source PowerShell 7 Stack

| Layer | Role | Default Free / OSS Choice | Swappable Alternatives |
| :--- | :--- | :--- | :--- |
| **Runtime & CLI** | Core orchestrator & parallel jobs | **PowerShell 7.4+ (`pwsh`)** | — (100% native `pwsh`) |
| **Config & State** | Settings, trust rules, run state | `orchestrator.json` + native `ConvertFrom-Json` | `.psd1` PowerShell Data files |
| **Workspace Isolation** | Parallel safe execution | `git worktree` + `Start-ThreadJob` | Podman / Docker containers |
| **Agent CLIs (Free)** | Spec, Plan, Build, Critic | `agy` (sandboxed), `opencode`, `ollama` | `aider` + OpenRouter free, Gemini CLI |
| **Token Slasher** | AST mapping & log compression | Native `.NET` PowerShell AST + Regex + char estimator | `tree-sitter` CLI, `ctags` |
| **Verification** | Static analysis & unit tests | **PSScriptAnalyzer** + **Pester 5+** | Repo-native (`pytest`, `eslint`, `dotnet test`) |
| **TTS (JARVIS)** | Spoken status & approval alerts | **Piper TTS** (`piper.exe` + `.NET SoundPlayer`) | Built-in Windows `System.Speech.Synthesis`, `edge-tts` |
| **GitHub Integration** | Issue fetch & PR creation | GitHub CLI (`gh`) | GitHub REST API via `Invoke-RestMethod` |

---

## 3. Repository Layout

```text
.
├── orch.ps1                          # Single-command CLI entry point
├── orchestrator.json                 # Central config (agents, trust, budgets, TTS, safety)
├── AGENTS.md                         # Global rules & constraints for all AI agents
├── CONTEXT.md                        # Compact project architecture summary
├── HANDOFF.example.md                # Standard handoff template
├── prompts/
│   ├── spec.md                       # Drafts tight acceptance criteria & non-goals
│   ├── planner.md                    # Breaks spec into verifiable Milestones
│   ├── builder.md                    # Implements a single Milestone cleanly
│   └── critic.md                     # Adversarial diff-only reviewer
├── src/
│   ├── JarvisOps.psd1                # PowerShell Module Manifest
│   ├── JarvisOps.psm1                # Module loader
│   ├── Core/
│   │   ├── Config.ps1                # Loads & validates orchestrator.json
│   │   ├── State.ps1                 # Run state machine & JSON persistence (.runs/)
│   │   ├── GitOps.ps1                # Worktrees, checkpoints, diffs, auto-rollback
│   │   └── Herder.ps1                # Parallel ThreadJob manager & status dashboard
│   ├── Safety/
│   │   └── SafetyGate.ps1            # Fail-closed sensitivity & agent-trust classifier
│   ├── Slasher/
│   │   ├── RepoMap.ps1               # PowerShell AST + Regex symbol skeleton extractor
│   │   ├── LogTrim.ps1               # ANSI strip, deduplication, assertion-only trimmer
│   │   └── Budget.ps1                # Token estimator & hard budget enforcer
│   ├── Agents/
│   │   ├── Router.ps1                # Free-tier model router & 429 failover logic
│   │   └── CliAdapter.ps1            # Subprocess wrapper for agy / opencode / ollama / mock
│   ├── Verify/
│   │   └── VerifyGate.ps1            # Change-aware PSScriptAnalyzer / Pester / repo checks
│   ├── TTS/
│   │   └── JarvisVoice.ps1           # Async Start-ThreadJob TTS bus (Piper + SAPI + Console)
│   └── Integrations/
│       └── GitHubOps.ps1             # gh issue view & gh pr create wrappers
├── tests/
│   ├── SafetyGate.Tests.ps1
│   ├── Slasher.Tests.ps1
│   ├── StateAndGit.Tests.ps1
│   ├── Router.Tests.ps1
│   └── VerifyGate.Tests.ps1
├── scripts/
│   └── Benchmark.ps1                 # Generates Markdown scorecard from .runs/*/metrics.json
└── .runs/                            # Git-ignored per-task artifacts (plans, logs, metrics)
```

---

## 4. Core Subsystem Specifications

### 4.1 Autonomy Modes, Trust Policies & Fail-Closed Safety

| Mode | Human Approval Gates | Agent Trust Requirement |
| :--- | :--- | :--- |
| `guided` | Spec, Plan, **Every Milestone**, Final Merge | Any configured CLI |
| `gated` *(default)* | Spec, Plan, Final Merge | Any configured CLI |
| `auto` | Spec and Final Merge only | **Sandboxed CLI ONLY** (e.g., `agy` with sandbox flag; `opencode` blocked) |

**Fail-Closed Rules (`SafetyGate.ps1`):**
1. **Pre-Run & Post-Build Checks:** Scans both issue text/labels AND `git diff --name-only` against sensitive patterns:
   - *Auth/Crypto:* `auth`, `oauth`, `jwt`, `session`, `crypto`, `keys`
   - *Secrets/Env:* `.env`, `secret`, `credential`, `vault`
   - *Data/Migrations:* `migration`, `schema`, `drop`, `delete`, `alembic`, `prisma`
   - *Dependencies:* `*.psd1`, `package.json`, `pyproject.toml`, `*.lock`, `requirements*.txt`
   - *CI/CD & Orchestrator Config:* `.github/`, `Dockerfile`, `orchestrator.json`, `SafetyGate.ps1`
2. **Trust Downgrade:** If `requested_mode -eq 'auto'` and the selected agent has `sandbox_capable = false` in `orchestrator.json`, immediately downgrade to `gated`.
3. **Fail-Closed Default:** If parsing fails or input is empty, default to `gated` and log the reason.

### 4.2 Configuration Schema (`orchestrator.json`)

```json
{
  "general": {
    "default_mode": "gated",
    "max_retries_per_milestone": 3,
    "max_parallel_tasks": 3,
    "worktree_root": "../.worktrees"
  },
  "agents": {
    "profiles": {
      "agy": {
        "command": "agy",
        "sandbox_capable": true,
        "tier": "primary"
      },
      "opencode": {
        "command": "opencode",
        "sandbox_capable": false,
        "tier": "secondary"
      },
      "ollama_local": {
        "command": "ollama",
        "model": "qwen2.5-coder:7b",
        "sandbox_capable": true,
        "tier": "fallback"
      }
    },
    "roles": {
      "spec": ["agy", "opencode", "ollama_local"],
      "planner": ["agy", "opencode", "ollama_local"],
      "builder": ["agy", "opencode", "ollama_local"],
      "critic": ["opencode", "ollama_local", "agy"]
    }
  },
  "token_slasher": {
    "max_spec_tokens": 8000,
    "max_plan_tokens": 12000,
    "max_build_tokens": 16000,
    "max_log_lines": 40,
    "exclude_globs": [".git/*", "node_modules/*", ".runs/*", "*.lock", "dist/*"]
  },
  "tts": {
    "enabled": true,
    "backend": "piper",
    "piper_exe": "piper.exe",
    "piper_model": "en_GB-alan-medium.onnx",
    "fallback_to_windows_sapi": true,
    "quiet_hours": ["23:00", "07:00"],
    "max_words": 20
  }
}
```

---

## 5. Phased Implementation Roadmap (AGY-Ready)

> **Instructions for AI Implementer:** Complete **one phase at a time** in strict order. Do not advance to Phase $N+1$ until all Verification Commands for Phase $N$ pass with zero errors.

---

### Phase 1: PowerShell 7 Module Scaffold, Config & CLI Entry Point
**Goal:** Establish a clean PowerShell 7 module (`JarvisOps`), validated JSON config, and single-command `orch.ps1` entry point.

**Files to Create:**
- `.gitignore`, `orchestrator.json`, `orch.ps1`
- `src/JarvisOps.psd1`, `src/JarvisOps.psm1`, `src/Core/Config.ps1`
- `AGENTS.md`, `CONTEXT.md`, `HANDOFF.example.md`

**Tasks:**
1. Create `JarvisOps.psd1` and `JarvisOps.psm1` to dot-source all `.ps1` files under `src/`.
2. Implement `Get-OrchConfig` in `Config.ps1` to load `orchestrator.json`, validate required keys, and apply safe defaults.
3. Implement `orch.ps1` supporting subcommands: `run <ids> [--mode guided|gated|auto] [--mock]`, `verify`, `status`, and `clean`.

**Definition of Done (Verification):**
```powershell
Invoke-ScriptAnalyzer -Path .\src, .\orch.ps1 -Recurse -Severity Error
.\orch.ps1 status
```

---

### Phase 2: State Machine, Git Worktrees & Auto-Rollback Checkpoints
**Goal:** Isolate every task in its own Git worktree with persistent JSON state and automatic rollback on regressive retries.

**Files to Create:**
- `src/Core/State.ps1`
- `src/Core/GitOps.ps1`
- `tests/StateAndGit.Tests.ps1`

**Tasks:**
1. Implement `Initialize-RunState`, `Update-RunState`, and `Get-RunState` saving to `.runs/task-<id>/state.json` (tracking `phase`, `current_milestone`, `requested_mode`, `effective_mode`, `retries`, `token_metrics`, `checkpoints`).
2. Implement `GitOps.ps1`:
   - `New-OrchWorktree -TaskId <id>`: Creates branch `orch/task-<id>` in `worktree_root`.
   - `New-OrchCheckpoint -WorktreePath <path> -Label <msg>`: Creates a lightweight commit after each green milestone.
   - `Invoke-OrchRollback -WorktreePath <path>`: Hard-resets to the last green checkpoint if a retry increases test failures.
   - `Get-OrchChangedFiles` and `Get-OrchCompactDiff` (`git diff -U3`).

**Definition of Done (Verification):**
```powershell
Invoke-Pester -Path .\tests\StateAndGit.Tests.ps1 -Output Detailed
```

---

### Phase 3: Fail-Closed Safety & Dual-Agent Trust Gate
**Goal:** Enforce both sensitive-file protection and per-agent trust policies.

**Files to Create:**
- `src/Safety/SafetyGate.ps1`
- `tests/SafetyGate.Tests.ps1`

**Tasks:**
1. Implement `Test-OrchSafety -RequestedMode -AgentProfile -IssueText -ChangedFiles`.
2. Block `auto` mode if `AgentProfile.sandbox_capable -eq $false` OR if any sensitive keyword/path pattern matches.
3. Enforce fail-closed behavior on empty/null/malformed inputs.
4. Write Pester tests covering safe `auto` runs, unsandboxed CLI downgrades, sensitive diff downgrades, and malformed inputs.

**Definition of Done (Verification):**
```powershell
Invoke-Pester -Path .\tests\SafetyGate.Tests.ps1 -Output Detailed
```

---

### Phase 4: The Token Slasher Engine (Native PowerShell AST + Log Trimmer)
**Goal:** Slash LLM context size by 60–80% using native `.NET` PowerShell AST parsing and log deduplication.

**Files to Create:**
- `src/Slasher/RepoMap.ps1`
- `src/Slasher/LogTrim.ps1`
- `src/Slasher/Budget.ps1`
- `tests/Slasher.Tests.ps1`

**Tasks:**
1. **`RepoMap.ps1`:** Walk repo respecting `exclude_globs`. For `.ps1`/`.psm1` files, use `[System.Management.Automation.Language.Parser]::ParseFile()` to extract only function names, parameters, and class signatures. Use lightweight regex extraction for `.py`, `.js`, `.ts`, `.cs`.
2. **`LogTrim.ps1`:** Strip ANSI escape sequences, drop passing test lines (`[+]`), deduplicate repeated stack frames, and cap output to `max_log_lines`.
3. **`Budget.ps1`:** Estimate tokens (`[math]::Ceiling($text.Length / 3.8)`), enforce phase token caps, and return a `CompressionReport` (`RawTokens`, `SlashedTokens`, `PercentSaved`).
4. Write Pester tests proving **60%+ token reduction** on sample scripts and verbose Pester/test logs.

**Definition of Done (Verification):**
```powershell
Invoke-Pester -Path .\tests\Slasher.Tests.ps1 -Output Detailed
```

---

### Phase 5: Free-Tier Failover Router, Dual-Agent CLI Adapter & Prompts
**Goal:** Route each role (`spec`, `planner`, `builder`, `critic`) to its preferred free CLI with automatic 429/timeout failover.

**Files to Create:**
- `src/Agents/CliAdapter.ps1`
- `src/Agents/Router.ps1`
- `prompts/spec.md`, `prompts/planner.md`, `prompts/builder.md`, `prompts/critic.md`
- `tests/Router.Tests.ps1`

**Tasks:**
1. Implement `Invoke-AgentCli` with timeout handling, sandbox flag injection, and structured exit-code/rate-limit detection (`429`, `rate limit`, `quota exceeded`).
2. Implement `Invoke-AgentRole` in `Router.ps1` that walks the role's priority list in `orchestrator.json` and fails over automatically if the primary free provider hits a rate limit.
3. Add a `-Mock` mode for zero-token end-to-end testing.
4. Author tight, structured prompts in `prompts/` (making sure `critic.md` strictly audits only the `git diff` against `SPEC.md`).

**Definition of Done (Verification):**
```powershell
Invoke-Pester -Path .\tests\Router.Tests.ps1 -Output Detailed
```

---

### Phase 6: Change-Aware Verification Gate & Adversarial Critic Loop
**Goal:** Deterministically verify every milestone and run an adversarial diff review before human handoff.

**Files to Create:**
- `src/Verify/VerifyGate.ps1`
- `tests/VerifyGate.Tests.ps1`

**Tasks:**
1. Inspect `Get-OrchChangedFiles` to run only relevant checks (e.g., `.ps1` changed -> `PSScriptAnalyzer` + `Pester`; docs-only -> skip tests).
2. Run a post-build `Test-OrchSafety` check on the actual diff.
3. On failure, pipe raw output through `LogTrim.ps1` and track failure counts so `GitOps.ps1` can trigger `Invoke-OrchRollback` if a retry makes things worse.
4. Implement `Invoke-CriticReview` to pass `SPEC.md` + `Get-OrchCompactDiff` to the `critic` role and parse `APPROVE` vs. `REQUEST_CHANGES`.

**Definition of Done (Verification):**
```powershell
Invoke-Pester -Path .\tests\VerifyGate.Tests.ps1 -Output Detailed
.\orch.ps1 verify
```

---

### Phase 7: Async JARVIS TTS Notification Bus
**Goal:** Add non-blocking, personality-rich voice feedback that never slows down or crashes headless runs.

**Files to Create:**
- `src/TTS/JarvisVoice.ps1`

**Tasks:**
1. Implement `Send-JarvisAlert -Event <type> -Message <text>` using `Start-ThreadJob` so audio playback is 100% asynchronous.
2. Support three zero-cost backends with automatic fallback:
   - **Piper TTS:** Pipes text to local `piper.exe` -> plays WAV via `[System.Media.SoundPlayer]`.
   - **Windows SAPI Fallback:** Uses built-in `[System.Speech.Synthesis.SpeechSynthesizer]` if Piper isn't installed.
   - **Console Fallback:** Prints `[JARVIS]: <message>` if running headless or during `quiet_hours`.
3. Enforce `max_words` truncation so alerts stay crisp and punchy.

**Definition of Done (Verification):**
```powershell
Import-Module .\src\JarvisOps.psd1 -Force
Send-JarvisAlert -Event "TASK_STARTED" -Message "JARVIS Ops online. All systems nominal." -Wait
```

---

### Phase 8: Parallel `herdr`-Style Runner, GitHub Flow & Benchmark Scorecard
**Goal:** Wire the full pipeline into `orch.ps1` with parallel multi-issue execution, GitHub PR automation, and a benchmark report.

**Files to Create/Update:**
- `src/Core/Herder.ps1`
- `src/Integrations/GitHubOps.ps1`
- `orch.ps1` (full pipeline + live status table)
- `scripts/Benchmark.ps1`

**Tasks:**
1. Implement `Start-OrchHerd -TaskIds @(12,15)` in `Herder.ps1` using `Start-ThreadJob` capped by `max_parallel_tasks`, displaying a clean live status table in the terminal (Task ID, Mode, Phase, Milestone, Tokens Saved %, Status).
2. Wire `GitHubOps.ps1` (`gh issue view` for Intake, `gh pr create` for Handoff with `HANDOFF.md` as body).
3. Wire full lifecycle: `Intake -> Worktree -> Safety/Trust -> Token Slasher -> Spec Gate -> Plan Gate -> Milestone Build/Verify/Rollback Loop -> Critic Review -> PR -> JARVIS Alert`.
4. Build `scripts/Benchmark.ps1` to aggregate `.runs/*/metrics.json` into a Markdown scorecard showing **Total Cost ($0.00)**, **Average Token Savings (%)**, **First-Pass Verify Rate**, **Failovers Handled**, and **Safety Downgrades**.

**Definition of Done (Verification):**
```powershell
Invoke-ScriptAnalyzer -Path .\src, .\orch.ps1 -Recurse -Severity Error
Invoke-Pester -Path .\tests -Output Detailed
.\orch.ps1 run 0 --mode gated --mock
.\scripts\Benchmark.ps1
```