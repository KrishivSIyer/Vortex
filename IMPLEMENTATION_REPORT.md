# JARVIS-Ops V2 — Current Implementation Report

## Snapshot

The repository currently implements the **Phase 1 scaffold**: a PowerShell module, JSON configuration loading and validation, and a command-line entry point. The broader orchestration pipeline in the blueprint is **not implemented yet**. In particular, `run`, `verify`, and `clean` are not connected to agent execution, verification, or worktree management.

The project is configured for a free/open-source, PowerShell-based design. Agent commands, role preferences, token budgets, and TTS settings are data in `orchestrator.json`; this configuration does not itself execute those tools.

## Files and responsibilities

| File | Current responsibility |
|---|---|
| [`orch.ps1`](./orch.ps1) | CLI entry point. Imports the module, parses command-line options, loads configuration where needed, and handles `help`, `status`, `run`, `verify`, and `clean`. |
| [`orchestrator.json`](./orchestrator.json) | Default runtime settings: autonomy mode, retry/parallel limits, worktree root, agent profiles and role order, token limits/exclusions, and TTS options. It is configuration only; no configured agent or TTS backend is invoked by the current code. |
| [`src/JarvisOps.psd1`](./src/JarvisOps.psd1) | Module manifest: metadata, version `0.2.0`, minimum PowerShell version `5.1`, and the two exported functions. |
| [`src/JarvisOps.psm1`](./src/JarvisOps.psm1) | Module loader. Enables strict mode, dot-sources `.ps1` files in known subsystem directories in sorted filename order, and exports available public config functions. At this snapshot, only `Core/Config.ps1` exists under those directories. |
| [`src/Core/Config.ps1`](./src/Core/Config.ps1) | Defines configuration defaults, fills missing top-level sections/properties from defaults, validates supported modes, retry/parallel bounds, role/profile references, token limits, TTS backend/quiet hours/word limit, and loads JSON through `Get-OrchConfig`. |
| [`tests/Config.Tests.ps1`](./tests/Config.Tests.ps1) | Pester coverage for config loading, missing explicit config paths, invalid modes, default merging for omitted sections, and basic CLI help/status/run-stub behavior. |
| [`AGENTS.md`](./AGENTS.md) | Repository guidance for contributors and coding agents: free/open-source constraints, PowerShell stack, phase boundaries, safety expectations, and verification commands. |
| [`CONTEXT.md`](./CONTEXT.md) | Compact architecture and implementation-status summary. Its status says Phase 1 is complete and Phases 2–8 have not started. |
| [`jarvis_ops_v2_powershell_blueprint.md`](./jarvis_ops_v2_powershell_blueprint.md) | Target architecture and phased implementation specification. It describes intended future behavior; it is not evidence that those phases exist in code. |
| [`HANDOFF.example.md`](./HANDOFF.example.md) | Template for future task handoffs and verification results; no handoff-generation code currently consumes it. |
| [`.gitignore`](./.gitignore) | Ignores runtime artifacts, worktrees, secrets, caches, audio/temp files, and common editor/OS files. |

## Control flow

### Module/configuration path

1. A caller imports `src/JarvisOps.psd1`.
2. The manifest loads `JarvisOps.psm1`.
3. The module sets strict mode and checks each known subsystem directory (`Core`, `Safety`, `Slasher`, `Agents`, `Verify`, `TTS`, `Integrations`); existing `.ps1` files are dot-sourced alphabetically.
4. `Get-OrchConfig` and `Test-OrchConfig` are exported if found.
5. `Get-OrchConfig` uses an explicit `-Path` when supplied; otherwise it looks for `orchestrator.json` in the **current working directory**. If the default-path file is absent, it returns built-in defaults. If an explicitly named file is absent, it throws.
6. When JSON is found, it is parsed, absent top-level sections and missing section properties are filled from defaults, then validated. Invalid configuration throws an argument exception containing validation messages. A `_Source` property identifies the loaded file or `defaults`.

### CLI path

1. `orch.ps1` requires PowerShell 5.1 or later, enables strict mode and stop-on-error behavior, then imports the module manifest beside the script.
2. It parses the first argument as a command (default `help`) and the rest as options/positional arguments. IDs are split on commas or whitespace. Supported options include `--mode`/`-m`, `--mock`, `--config`/`-c`, and `--help`/`-h`.
3. Help is printed without loading configuration. Other recognized commands load the selected config (or the default lookup path).
4. `status` prints the version, PowerShell version, config source, default mode, retry/parallel limits, worktree root, configured profile names, token budgets, and TTS settings.
5. `run` requires at least one ID, selects the requested or configured default mode, rejects modes outside `guided`, `gated`, and `auto`, then prints a queued-task message. The `--mock` flag only changes that message. No task is actually queued or run.
6. `verify` prints a placeholder message; it does not run analyzers, tests, safety checks, or a critic.
7. `clean` only checks whether `.runs` exists and reports its presence/absence; it does not delete anything. The current `.gitignore` also excludes `.runs/` and `.worktrees/`.
8. Unknown commands and invalid/missing run arguments throw errors.

## Configuration currently supplied

- **General:** `gated` default mode; three milestone retries; three parallel tasks; worktree root `../.worktrees`.
- **Agent profiles:** `agy`, `opencode`, and `ollama_local`, each with a command, trust capability, tier, and (for the local profile) model name.
- **Role order:** preferred profile sequences for spec, planner, builder, and critic roles.
- **Token-slasher settings:** phase token budgets, log-line cap, and exclusion globs.
- **TTS settings:** enabled flag, `piper` backend and executable/model names, Windows SAPI fallback, quiet hours, and word limit.

These are validated as configuration values, but the agents, token processing, TTS, role routing, and execution policies are not operational in this implementation.

## Implemented validation rules

`Test-OrchConfig` currently checks:

- `general.default_mode` is `guided`, `gated`, or `auto`.
- Retries are in the range 0–10; parallel tasks are in the range 1–16.
- All four required roles exist, each has at least one candidate, and candidates name configured profiles.
- Each token/log budget is positive.
- TTS backend is `piper`, `sapi`, or `console`; quiet hours contain either zero or two values; `max_words` is positive.

Missing properties are defaulted before validation when they occur at the top level or directly within a section. This is not a full schema/type validator for arbitrary malformed nested JSON.

## Tests and verification coverage

The current test file covers seven cases: loading the repository config, throwing for an explicitly missing path, rejecting an unsupported mode, applying defaults to a partial config, printing help, displaying status, and printing IDs/mode/mock in the run stub.

The tests do not exercise agent execution, worktrees, concurrency, safety/trust decisions, token reduction, rollback, verification gates, TTS, GitHub operations, or end-to-end task completion because those implementations are not present.

## Not implemented yet

The blueprint’s Phases 2–8 remain future work: persistent run state; Git worktrees/checkpoints/rollback; safety and agent-trust gates; AST repo maps and log/token compression; agent CLI adapters and failover routing; change-aware verification and critic review; TTS notifications; parallel task herding; GitHub issue/PR integration; and benchmark reporting. Corresponding source folders/files and tests are absent from the current tree.

## Compatibility/status notes

- Repository guidance and context target `pwsh` 7.4+, while the current entry script and module manifest declare a PowerShell 5.1 minimum.
- `Get-OrchConfig` resolves the default config relative to the process working directory, not relative to `orch.ps1`.
- The worktree root is reported/configured but not used by current CLI behavior.
- The project has no commits at this snapshot; the repository files appeared untracked when inspected.
