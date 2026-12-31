---
summary: "Modular Orca local usage tracking for Antigravity, Codex, and Claude, plus upstream sync workflow."
---

# Orca Local Usage Tracking

This fork adds automatic machine-local Orca session history tracking for **Antigravity**, **Codex**, and **Claude Code** while keeping upstream file edits minimal and isolated under dedicated `Orca/` directories.

## Preference & Scope

- **Usage & Spend → Include Orca local usage** (`orcaLocalHistoryEnabled` user default, **on by default**, read by both the macOS app and `codexbar cost` / `codexbar serve`).
- **Usage & Spend → Include T3 Antigravity local usage** (`t3AntigravityLocalHistoryEnabled` user default, **on by default**, read by both the macOS app and `codexbar cost` / `codexbar serve`) — automatically discovers non-symlink Antigravity conversation stores under `~/.t3/userdata/providers/antigravity/*`.
- **Usage & Spend → Remote host nodes** (`~/.codexbar/remote-cost-nodes.json`, mode `0600`) — pull local token and cost usage from remote Linux/Mac hosts running `codexbar serve --host 0.0.0.0 --port 8080 --token <token>` (`GET /cost?days=...&localOnly=1`) and merge into both the macOS Spend Dashboard and this Mac's own `codexbar serve` (`/cost` and `/dashboard/v1/snapshot`).
- Does not change sign-in, live quotas, or explicit single-account/scoped home overrides.

## Data Sources

### Antigravity

- Automatically includes `~/Library/Application Support/orca/agy-sessions` on macOS (or `${XDG_CONFIG_HOME:-~/.config}/orca/agy-sessions` on Linux) when `orcaLocalHistoryEnabled` is on.
- Custom roots or individual session folders can still be added under **Settings → Providers → Antigravity → Additional Gemini profile homes** (`antigravityAdditionalProfileHomes`); duplicate paths are deduplicated.
- Reads `<session>/conversations/*.db` (plus optional bounded `substr(title, 1, 256)` titles from sibling `conversation_summaries.db`), skips hidden and symlinked session directories, and treats a linked `conversations` directory as incomplete.
- Decodes prompt cache writes (`usage.cacheWrite`), fallback usage records, and step-table timestamp/timing recovery (`stepUUID` and `stepIndices → steps.idx` bound strictly to the owning LLM generation step, never falling back to file mtimes).
- Publishes windowed conversation rows and turn timing metrics (TTFT, whole-turn output rate, median/P95 duration, and cache reuse) in **Usage & Spend → Sessions**, the menu bar Cost History submenu, and `codexbar cost --provider antigravity --group-by session`.

### Codex

- When `orcaLocalHistoryEnabled` is on and no managed/profile home or explicit `CODEX_HOME` is active, automatically scans Orca's isolated runtime homes:
  - `~/Library/Application Support/orca/codex-runtime-home/home/{sessions,archived_sessions}`
  - `~/Library/Application Support/orca/codex-runtime-home/{sessions,archived_sessions}`
  (or `${XDG_CONFIG_HOME:-~/.config}/orca/...` on Linux), skipping symlinks and deduplicating within the shared ambient Codex store alongside `~/.codex`.
- Thread titles and project names also enrich from sibling `state_<N>.sqlite` and `session_index.jsonl` files in the Orca runtime home.

### Claude Code

- When `orcaLocalHistoryEnabled` is on and no single-account Claude config directory override is active, performs bounded, non-symlink discovery of `projects/` directories under `~/Library/Application Support/orca` on macOS (or `${XDG_CONFIG_HOME:-~/.config}/orca` on Linux), skipping caches, plugin helpers, and unrelated data stores.
- **Settings → Providers → Claude → Additional Claude config homes** (`claudeAdditionalConfigHomes` in `~/.codexbar/config.json`) lets you optionally add extra `CLAUDE_CONFIG_DIR` or `projects` folders combined into local token/cost history and deduplicated by `message.id + requestId`.

## Modular Layout

All Orca-specific logic and tests are isolated into dedicated directories so upstream files carry only thin hook sites:

- `Sources/CodexBarCore/Orca/` — path discovery, Antigravity session/performance/title & protobuf/step extensions, Codex multi-home metadata, Claude additional-home resolution.
- `Sources/CodexBar/Orca/` — standalone bilingual (`en` / `zh-Hans`) strings, `SettingsStore+Orca`, `UsageStore+Orca`, `SpendDashboard+Orca`, `ClaudeProviderImplementation+Orca`.
- `Sources/CodexBarCLI/Orca/` — CLI defaults lookup, session grouping sets, tokens-only session text rendering.
- `Tests/CodexBarTests/Orca/` — focused tests covering Antigravity, Codex, Claude, and Orca path discovery.

## Updating from Upstream

Run the helper script to rebase on `origin/main`, automatically regenerate `CodexParserHash.generated.swift` if needed, rebuild a local Release `CodexBar.app`, replace `/Applications/CodexBar.app`, and clean temporary build caches:

```bash
./Scripts/sync_and_install_orca.sh
```
