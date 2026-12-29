# HANDOFF — Task `<id>`

- **Mode:** `guided | gated | auto` (effective: `...`)
- **Agent Profile(s):** `agy | opencode | ollama_local`
- **Branch / Worktree:** `orch/task-<id>`
- **Status:** `DONE | BLOCKED | FAILED`

## Summary of Changes
- Describe the minimal set of changes made.

## Files Created / Modified
- `path/to/file.ps1` — brief description

## Verification Results
```powershell
Invoke-ScriptAnalyzer -Path .\src, .\orch.ps1 -Recurse -Severity Error
Invoke-Pester -Path .\tests -Output Detailed
```
- Paste concise summary (pass/fail counts and analyzer findings).

## Token Efficiency, Safety & Critic
- **Raw vs. Slashed Tokens:** `<raw>` -> `<slashed>` (`<pct>%` saved)
- **Safety / Trust Downgrades:** None | `<reason>`
- **Checkpoints / Rollbacks:** `<checkpoints>` checkpoints, `<rollbacks>` rollbacks
- **Critic Verdict:** `APPROVE | REQUEST_CHANGES`

## Open Questions / Next Steps
- Note any assumptions or follow-ups for the next phase or reviewer.
