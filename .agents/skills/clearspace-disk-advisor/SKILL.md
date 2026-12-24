---
name: clearspace-disk-advisor
description: Analyze macOS disk usage, identify large files, caches, installers, not-needed clutter, and duplicate files using the read-only ClearSpace MCP server without ever deleting files.
---

# ClearSpace Disk Advisor

Use this skill whenever the user asks questions about what is using space on their Mac, wants to find large files or specific file formats, asks for safe cleanup recommendations, or wants to find duplicate files.

## Mandatory Safety Rules

1. **Strictly read-only**: NEVER execute `rm`, `rmdir`, `unlink`, `trash`, `mv` to Trash, or any deletion command when answering disk space queries.
2. **Use ClearSpace MCP tools first**: Always inspect space via the read-only `ClearSpaceMCP` server tools (`readOnlyHint: true`, `destructiveHint: false`).
3. **Distinguish safety levels clearly**: Always separate:
   - **Safe Cache** (regenerable app caches, Xcode `DerivedData`, `__pycache__`, logs, `.DS_Store`)
   - **Review Recommended** (installers like `.dmg`/`.pkg`, `node_modules`, Trash items, duplicate files)
4. **Never claim anything was deleted**: All outputs are recommendations and inspection reports only. If the user later explicitly requests deletion, follow the workspace policy in `AGENTS.md` and state explicitly that it **WILL DELETE** the exact paths, count, and total size before asking confirmation.

## Recommended Investigation Workflow

1. **Check disk headroom**: Call `get_volume_status` to show total, used, and free space.
2. **Start with hotspots or snapshots**: Call `scan_hotspots` to quickly check `Downloads`, `Caches`, `DerivedData`, `Logs`, `Trash`, and Backups, or call `list_snapshots` to see already-saved locations. Call `scan_directory` when inspecting a specific folder (`exclude_cloud_drives` defaults to `true`, and `max_depth` gives a fast upper-level overview).
3. **Drill into the user's question**:
   - *"What's taking up space?"* → `get_space_breakdown` + `list_largest_items` (limit 15–25).
   - *"What can I safely clean up?"* → `find_not_needed_files` (group by `appCaches`, `developerArtifacts`, `logsAndDiagnostics`, `installersAndDiskImages`, `trash`, `tempAndMetadata`).
   - *"Find huge videos / installers / archives"* → `list_largest_items` with `category`, `extensions`, or `min_size_mb`.
   - *"Do I have duplicate files?"* → `find_duplicate_files` (exact SHA-256 verified, hardlink-safe).
   - *"Is this path safe to touch?"* → `get_safety_status` with `check_path`.
4. **Present clear, actionable summaries**: Use compact Markdown tables with Size, Category/Safety badge, Item Count, and Exact Path. Always summarize total potentially reclaimable space without double-counting nested junk folders.
