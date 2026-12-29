# CONTEXT.md — Project Architecture Summary

**JARVIS-Ops V2** is a free, open-source, token-efficient AI coding orchestrator built as a **100% PowerShell** module (`JarvisOps`) driven by `orch.ps1`.

## Core Pipeline
`Trigger -> Parallel Git Worktree Herd -> Safety & Agent-Trust Gate -> Token Slasher (AST + Log Trim) -> Spec Gate -> Plan Gate -> Milestone Build/Verify/Rollback Loop -> Adversarial Critic Review -> Handoff / PR -> Async JARVIS TTS`

## Current Implementation Status
- **Phase 1 (Complete):** PowerShell module manifest/loader (`src/JarvisOps.psd1`, `src/JarvisOps.psm1`), JSON config loader & validator (`src/Core/Config.ps1`), `orchestrator.json`, and `orch.ps1` CLI entry point (`run`, `verify`, `status`, `clean`, `help`).
- **Phases 2–8:** Not yet started.

## Key Constraints
- External tools (agent CLIs, TTS backend, GitHub CLI) are configured via `orchestrator.json`.
- Target runtime is PowerShell 7.4+ (`pwsh`); Phase 1 code avoids PS7-only syntax where practical so it passes cleanly on both Windows PowerShell 5.1 and PowerShell 7.4+.
- Runtime artifacts belong in `.runs/` (git-ignored) and isolated worktrees in `worktree_root`.
