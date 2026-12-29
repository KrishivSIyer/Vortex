# Vortex

> **A 100% Free, Open-Source, Token-Efficient AI Coding Orchestrator built natively in PowerShell 7.**

![PowerShell 7](https://img.shields.io/badge/PowerShell-7%2B-5391FE?logo=powershell&logoColor=white)
![Cost](https://img.shields.io/badge/Stack%20Cost-%240.00-brightgreen)
![License](https://img.shields.io/badge/License-MIT-blue)
![Status](https://img.shields.io/badge/Build-Phased%20V2-orange)

**Vortex** turns chaotic back-and-forth AI coding chats into a deterministic, parallel, voice-assisted engineering pipeline. Designed from the ground up for **$0/month free-tier and local LLM stacks**, it aggressively compresses context before every model call, isolates every task in its own Git worktree, enforces fail-closed safety boundaries, and speaks key workflow alerts aloud via a non-blocking local TTS engine.

---

## Core Philosophy & Key Features

| Feature | What It Solves |
| :--- | :--- |
| **100% Free & Open-Source Stack** | Zero paid APIs or vendor lock-in. Runs on local models, free-tier CLIs, and native PowerShell 7 tooling. |
| **The Token Slasher Engine** | Cuts prompt size by **60–80%** using AST/symbol repo maps, diff-only retries, ANSI/log deduplication, and hard per-phase token budgets. |
| **Free-Tier Failover Router** | Routes lightweight tasks (triage, summaries, commit messages) to fast/local models and heavy reasoning to stronger free models—automatically failing over on `429` rate limits. |
| **Dual-Agent Cockpit & Trust Rules** | Supports multiple agent CLIs (e.g., Antigravity CLI, OpenCode, Ollama, Aider) with strict per-agent trust policies (e.g., `auto` mode restricted strictly to sandboxed CLIs). |
| **Fail-Closed Safety Gates** | Scans both issue scope and post-build `git diff` for sensitive areas (auth, secrets, migrations, dependencies, CI/CD). Any match—or parser failure—automatically downgrades `auto` to `gated`. |
| **Parallel Session Herding (`herdr`-style)** | Uses isolated `git worktree` environments + PowerShell 7 `Start-ThreadJob` / `-Parallel` to run multiple GitHub issues concurrently without branch conflicts. |
| **Adversarial Reviewer Agent** | A separate critic pass inspects *only* the `git diff` and original spec to catch edge cases, bugs, and security flaws before human review. |
| **Git Checkpointing & Auto-Rollback** | Creates lightweight checkpoint commits on green milestones and automatically rolls back (`git reset --hard`) if a retry introduces more test failures. |
| **Async JARVIS Voice Alerts (TTS)** | Non-blocking background speech queue (Piper TTS / Kokoro-82M / Edge-TTS / Windows `System.Speech`) announces plan approvals, safety downgrades, and PR readiness so you can multitask. |

---

## End-to-End Architecture

```text
[1. Trigger]            ./orch.ps1 run 12,15 --mode gated
         │
         ▼
[2. Parallel Herding]   Spin up isolated Git worktrees (orch/task-<id>) via pwsh ThreadJobs
         │
         ▼
[3. Fail-Closed Gate]   Scan issue & labels -> Enforce per-agent trust & sensitivity rules
         │              (auto -> gated if Auth / Secrets / DB / Deps / CI detected)
         ▼
[4. Token Slasher]      Build AST/Symbol Repo Map + Relevant Snippets -> Enforce Token Cap
         │
         ▼
[5. Spec & Plan Gate]   Planner outputs SPEC.md & PLAN.md -> [Human Approval] + TTS Alert
         │
         ▼
[6. Milestone Build]    Builder implements steps in worktree with Git checkpoint commits
         │              (Free-Tier Router handles model selection & 429 failover)
         ▼
[7. Adversarial Review] Critic agent audits raw git diff against SPEC.md
         │              (Rejected? -> Loops back to Builder with compressed feedback)
         ▼
[8. Verify & Rollback]  PSScriptAnalyzer + Pester + Post-Build Diff Safety Audit
         │              (Fails? -> Slasher trims logs -> Auto-Rollback if worse -> Retry)
         ▼
[9. Handoff & PR]       Generate HANDOFF.md + Metrics -> Open PR via `gh` -> TTS: "PR Ready"
```

---

## Autonomy Modes & Safety Boundaries

| Mode | Human Approval Required | Allowed Execution |
| :--- | :--- | :--- |
| **`guided`** | Spec, Plan, **Every Milestone**, Final Merge | Interactive, step-by-step |
| **`gated`** *(default)* | Spec, Plan, Final Merge | Automated build, review & verify; human merge |
| **`auto`** | Spec & Final Merge only | **Sandboxed CLI only** (untrusted CLIs blocked from `auto`) |

### Fail-Closed Sensitive Triggers
If an `auto` task references or modifies any of the following, it is **immediately downgraded to `gated`** and announced via TTS:
- **Auth & Crypto:** `auth`, `oauth`, `jwt`, `session`, `crypto`, `keys`
- **Secrets & Env:** `.env`, `secret`, `credential`, `vault`
- **Data & Migrations:** `migration`, `schema`, `drop`, `delete`, `prisma`, `alembic`
- **Dependencies:** `package.json`, `pyproject.toml`, `*.lock`, `requirements*.txt`
- **CI/CD & Orchestrator Config:** `.github/`, `Dockerfile`, `orchestrator.json`, `orch.ps1`

---

## 100% Free & Open-Source PowerShell 7 Stack

All external tools live behind thin adapter interfaces so you can swap any component in `orchestrator.json`.

| Layer | Default Tool (Free / OSS) | Swappable Alternatives |
| :--- | :--- | :--- |
| **Runtime & CLI** | PowerShell 7 (`pwsh`) + `orch.ps1` / `Vortex.psm1` | — |
| **Concurrency** | Native `Start-ThreadJob` + `git worktree` | Docker / Podman |
| **Config & State** | `orchestrator.json` + `.runs/task-<id>/state.json` | `.psd1` |
| **Token Slasher** | Native PowerShell AST Parser + Regex Symbol Extractor | `tree-sitter`, `repomix` |
| **Agents / LLMs** | Antigravity CLI (`agy`), OpenCode, local Ollama | Gemini CLI (free tier), Aider + OpenRouter free models, Groq |
| **Verification** | `PSScriptAnalyzer` (lint) + `Pester` (unit tests) | Repo-native test suites (`pytest`, `vitest`, `cargo test`) |
| **JARVIS TTS** | **Piper TTS** (local ONNX) + `.NET SoundPlayer` | **Kokoro-82M**, `edge-tts`, Windows `System.Speech`, Console |
| **GitHub Ops** | GitHub CLI (`gh`) | GitHub REST API via `Invoke-RestMethod` |

---

## Quick Start

### 1. Prerequisites
- **PowerShell 7+** (`pwsh`)
- **Git** (with `git worktree` support)
- **GitHub CLI (`gh`)** authenticated (`gh auth login`)
- At least one free agent CLI (e.g., `agy`, `opencode`, or `ollama`)
- *(Optional for voice)* Local **Piper TTS** binary + voice model (falls back gracefully to Windows `System.Speech` or console output)

### 2. Install Verification Modules
```powershell
Install-Module -Name PSScriptAnalyzer -Scope CurrentUser -Force
Install-Module -Name Pester -Scope CurrentUser -Force -SkipPublisherCheck
```

### 3. Run Your First Task
```powershell
# Run a single GitHub issue in default gated mode
./orch.ps1 task 14 --mode gated

# Run multiple issues in parallel isolated worktrees (herdr-style)
./orch.ps1 run 14,18,22 --mode gated

# Dry-run the entire pipeline with zero tokens using the mock agent
./orch.ps1 task 0 --mode gated --mock

# Run change-aware verification on the current worktree
./orch.ps1 verify

# Generate the Token Slasher & Challenge Scorecard
./scripts/Benchmark-Runs.ps1
```

---

## Repository Structure

```text
.
├── orch.ps1                    # Main CLI entry point
├── orchestrator.json           # Central config (agent profiles, failover, budgets, TTS, safety)
├── AGENTS.md                   # Global rules & constraints for all AI agents
├── CONTEXT.md                  # Compact architecture summary for agent onboarding
├── HANDOFF.example.md          # Standard handoff template between stages/humans
├── prompts/
│   ├── spec.md                 # Spec generation prompt
│   ├── planner.md              # Milestone planning prompt
│   ├── builder.md              # Implementation prompt
│   └── reviewer.md             # Adversarial diff-review prompt
├── src/
│   ├── Config.ps1              # Loads & validates orchestrator.json
│   ├── State.ps1               # Resumable state machine (.runs/)
│   ├── GitOps.ps1              # Worktrees, compact diffs, checkpoints & auto-rollback
│   ├── Safety.ps1              # Fail-closed sensitivity & agent-trust gate
│   ├── Slasher.ps1             # AST/symbol repo mapper, log trimmer & token budgeter
│   ├── Router.ps1              # Free-tier model router & 429 rate-limit failover
│   ├── Agents.ps1              # Pluggable CLI adapters + MockAgentAdapter
│   ├── Herd.ps1                # Parallel worktree runner (Start-ThreadJob)
│   ├── Verify.ps1              # Change-aware PSScriptAnalyzer/Pester + diff audit
│   ├── GitHubOps.ps1           # `gh` issue fetch & PR creation
│   └── Tts.ps1                 # Async non-blocking JARVIS TTS event bus
├── tests/                      # Pester unit & integration tests
├── scripts/
│   └── Benchmark-Runs.ps1      # Generates the Markdown efficiency scorecard
└── .runs/                      # Git-ignored per-task artifacts, logs & token metrics
```

---

## Benchmark & Challenge Scorecard

Every run logs structured telemetry to `.runs/task-<id>/metrics.json`. Running `./scripts/Benchmark-Runs.ps1` produces a verifiable scorecard:

- **Total Stack Cost:** `$0.00`
- **Token Efficiency:** Raw Tokens vs. Slashed Tokens (`% Saved` per phase)
- **First-Pass Verification Rate:** % of tasks passing `Verify.ps1` without retries
- **Failover & Rollback Resilience:** Rate-limit failovers handled + broken retries auto-reverted
- **Safety Enforcement:** Count of `auto` -> `gated` downgrades caught pre- and post-build

---

## License

MIT