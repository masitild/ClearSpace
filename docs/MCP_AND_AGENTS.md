# MCP & Agentic LLM Integration (`ClearSpaceMCP`)

`ClearSpaceMCP` is a native Swift, zero-dependency, **strictly read-only** [Model Context Protocol](https://modelcontextprotocol.io) server over stdio. It lets you query your Mac's disk space using Antigravity, Claude Desktop, or any MCP-compatible LLM client.

## Build the MCP Binary

```bash
bash scripts/build_app.sh
```

This packages both:
- `build/ClearSpace.app` (native macOS SwiftUI GUI)
- `build/ClearSpaceMCP` (stdio MCP server binary)

## Configuration

### Antigravity (`~/.gemini/config/mcp_config.json`)
Copy the configuration from [mcp/mcp_config.example.json](../mcp/mcp_config.example.json):

```json
{
  "mcpServers": {
    "clearspace": {
      "command": "/path/to/ClearSpace/build/ClearSpaceMCP",
      "args": []
    }
  }
}
```

### Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`)
Use the exact same `mcpServers.clearspace` block shown above, then restart Claude Desktop.

> **Full Disk Access**: To let `ClearSpaceMCP` inspect restricted macOS directories (such as Mail or Messages), grant Full Disk Access to `ClearSpaceMCP` (or your host terminal/app) in **System Settings → Privacy & Security → Full Disk Access**.
>
> **Snapshot Isolation (Opt-In Sharing)**: By default, `ClearSpaceMCP` reads and writes its own isolated snapshot store (`~/Library/Application Support/ClearSpace/mcp-snapshots`) so private file names from `ClearSpaceApp` scans are **not** automatically exposed to an LLM. Set `CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1` in the server's `env` block to opt into sharing `ClearSpaceApp` snapshots, or set `CLEARSPACE_SNAPSHOT_DIR` to use a custom directory.
>
> **Snapshot Freshness**: Snapshots expire after `3600` seconds (1 hour) by default (override with `CLEARSPACE_MCP_MAX_SNAPSHOT_AGE_SECONDS` or per-call `max_age_seconds`). Every scan-based tool returns `from_snapshot`, `snapshot_captured_at`, and `snapshot_age_seconds`.
>
> **Audit Log**: `ClearSpaceMCP` reads the shared append-only audit log at `~/Library/Application Support/ClearSpace/safety-audit.jsonl` (override with `CLEARSPACE_AUDIT_LOG_PATH` or `CLEARSPACE_APP_SUPPORT_DIR`).

## Read-Only Tools Reference

All tools carry `readOnlyHint: true` and `destructiveHint: false`. Scan results are cached in memory per directory path for fast follow-up questions (pass `force_rescan: true` to refresh).

| Tool | Purpose | Key Parameters |
| :--- | :--- | :--- |
| `get_volume_status` | Total, used, and free space on the Mac volume + safety mode | `path` (default `/`) |
| `get_safety_status` | Active `SafetyGuard` hooks, audit log, and protected-path check | `check_path` (optional) |
| `scan_hotspots` | Fast scan of high-value cleanup folders (`Downloads`, `Caches`, `DerivedData`, `Logs`, `Trash`, Backups) | `home_directory` (default `~`), `exclude_cloud_drives`, `top_items_limit` |
| `scan_directory` | Read-only scan & cache summary with top items and categories | `path` (default `~`), `exclude_cloud_drives` (default `true`), `max_depth` (optional Quick Scan), `force_rescan`, `top_items_limit` |
| `list_largest_items` | Largest items with optional type, size, extension, search, and junk filters | `path`, `category`, `min_size_mb`, `max_size_mb`, `extensions`, `only_not_needed`, `junk_category`, `search`, `scope`, `limit`, `exclude_cloud_drives` |
| `find_not_needed_files` | Reclaimable files grouped by junk category (no double-counting) | `path`, `junk_category`, `items_per_group`, `exclude_cloud_drives`, `force_rescan` |
| `get_space_breakdown` | Space totals by `FileCategory` and top file formats (extensions) | `path`, `extensions_limit`, `exclude_cloud_drives`, `force_rescan` |
| `list_snapshots` | List persistent on-disk scan snapshots in MCP's store (isolated from `ClearSpaceApp` unless `CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1`) | *(none)* |
| `find_duplicate_files` | Detect exact SHA-256 duplicate files (hardlink & cloud-placeholder safe, 3-stage pipeline) | `path`, `min_size_kb`, `skip_inside_packages`, `limit`, `exclude_cloud_drives`, `force_rescan` |

## Resources

| URI | MIME Type | Description |
| :--- | :--- | :--- |
| `clearspace://volume/status` | `application/json` | Boot volume capacity, used, and available space |
| `clearspace://safety/policy` | `application/json` | Active `SafetyGuard` mode, hooks, and audit log |

## Example Questions You Can Ask an LLM

- *"How much free space is left on my Mac, and what are the top 10 biggest folders in my home directory?"*
- *"Find all `.dmg`, `.pkg`, and `.zip` files larger than 100 MB under `~/Downloads`."*
- *"Show me caches and developer build artifacts I can safely review to free up space."*
- *"Is `~/Library` protected by ClearSpace's safety hooks?"*
- *"Do I have duplicate files larger than 1 MB wasting space in my Downloads or Documents?"*
- *"What scan snapshots are already saved on disk so I don't need to rescan?"*
- *"Quickly check my cleanup hotspots (Downloads, caches, Xcode DerivedData, logs, Trash) without touching my cloud drives."*

## Workspace Agent Skill

This repository includes [.agents/skills/clearspace-disk-advisor/SKILL.md](../.agents/skills/clearspace-disk-advisor/SKILL.md), which instructs compatible coding agents to use `ClearSpaceMCP` tools safely, distinguish `Safe Cache` vs `Review Recommended`, and never run deletion commands.
