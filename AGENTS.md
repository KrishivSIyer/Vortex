# AGENTS.md — Global Rules for AI Coding Agents

All AI agents operating on this repository must follow these rules:

1. **100% Free & Open-Source Only ($0.00 Cost):** Never add paid APIs, proprietary SDKs, or paid services. Keep external CLIs, models, and TTS backends swappable via `orchestrator.json`.
2. **100% PowerShell Stack (`pwsh` 7.4+):** Core orchestration lives in `src/` as the `JarvisOps` PowerShell module loaded by `orch.ps1`. Do not reintroduce Python orchestrator runtime code.
3. **Strict Phase Boundaries:** Implement only the phase currently requested. Do not pre-create files or stubs for later phases.
4. **Fail-Closed Safety & Agent Trust:** Treat auth/crypto, secrets/env, migrations/schemas, dependency manifests, and CI/CD or orchestrator configs as high-risk. Never run unsandboxed CLIs or sensitive changes in `auto` mode.
5. **Token Efficiency:** Use native PowerShell AST summaries, compact `git diff -U3`, and trimmed error logs rather than dumping full files or raw terminal output.
6. **Deterministic Verification:** Always run `Invoke-ScriptAnalyzer` and `Invoke-Pester` on the current phase scope and fix all errors before handoff.
7. **Approved Verbs & Clean Modules:** Use PowerShell approved verbs, `Set-StrictMode -Version Latest`, small testable functions, and zero unnecessary dependencies.
