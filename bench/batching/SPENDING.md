# LLM spending log

Every live model call made for this project, one row per approved run. Dry runs (KeyedMock) and tests (MockLLM) make no model calls and are not listed.

Live runs use `claude-cc/<alias>` on the Claude Max subscription unless a row says otherwise. Extra usage is off on the account, so a run past the plan's limits fails instead of costing extra. Tokens are as recorded by `sigil_observe`; on claude-cc they include Claude Code's cached preamble (see NOTES Finding 4).

| Date | Model | Command | Calls | Prompt tok | Completion tok | Cost |
|---|---|---|---|---|---|---|
| — | — | (no live calls yet) | 0 | 0 | 0 | $0 |
