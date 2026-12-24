# ClearSpace — Safe, Interactive macOS Disk Space Inspector

**Strictly read-only.** ClearSpace visualizes what uses disk space on your Mac, highlights potentially unnecessary files, and lets you query your disk space with LLMs via a read-only **Model Context Protocol (MCP)** server — with multi-layer safety hooks preventing accidental deletion.

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Module layout, APFS accuracy, concurrency, and CLT test runner design
- [docs/SAFETY.md](docs/SAFETY.md) — Defense-in-depth deletion safety hooks, protected paths, and static audit contract
- [docs/MCP_AND_AGENTS.md](docs/MCP_AND_AGENTS.md) — Connecting `ClearSpaceMCP` to Antigravity or Claude Desktop, tool reference, and example queries
- [CHANGELOG.md](CHANGELOG.md) — Version history

## Defense-in-Depth Safety

1. **Workspace Agent Hook** (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`) — intercepts destructive shell commands, destructive API writes into `Sources/`, and edits to the hook itself with `force_ask` and an explicit **`WILL DELETE`** warning.
2. **In-App `SafetyGuard`** (`Sources/ClearSpaceCore/Safety/SafetyGuard.swift`) — enforces `.readOnlyLocked`, `ProtectedSystemPathHook`, `ExplicitDisclosureHook`, and an append-only audit log viewable inside the app (`⌘⇧S`) and via MCP (`get_safety_status`).
3. **Static Source Audit** (`tests/ClearSpaceCoreTests/SafetyAuditTests.swift`) — scans every `.swift` file in `Sources/` (`ClearSpaceCore`, `ClearSpaceApp`, `ClearSpaceMCP`) and asserts **zero** destructive filesystem APIs exist.

## Features

- **Interactive Squarified Treemap**: Hover to inspect, click to select, double-click folders to zoom in, color-coded by file type with sparkle badges on unneeded items.
- **Breakdown Charts (Swift Charts)**: Donut chart of space by File Type and horizontal bar chart of Top 12 File Formats (extensions) with click-to-filter.
- **Sortable File List**: Hierarchy (**Current Folder**) or flat recursive (**All Matching Files**) views with proportional size bars, `Reveal in Finder`, and `Copy Path`.
- **Not Needed / Useless Files Explorer**: Informed by open-source macOS cleanup categories (`mac-cleanup-py`, `Mole`), grouping caches, developer build artifacts (`DerivedData`, `node_modules`, `__pycache__`, Gradle/Simulator caches), logs/crash reports, installers (`.dmg`, `.pkg`, `.iso`, `.xip`), Trash, and temp/metadata clutter (`.DS_Store`, `._*`, `.tmp`, `.bak`, `.part`) without double-counting.
- **Duplicate File Detection (Exact SHA-256)**: 3-stage read-only detector (exact size + hardlink inode deduplication → partial head/tail hash → full streaming `CryptoKit.SHA256`) available in both the GUI **Duplicates** tab (`⌘5`) and MCP (`find_duplicate_files`).
- **Persistent Scan Snapshots**: Compressed LZFSE snapshots stored under `~/Library/Application Support/ClearSpace/snapshots/` shared between `ClearSpaceApp` and `ClearSpaceMCP`, so reopening the app or querying an LLM loads instantly without rescanning.
- **Read-Only MCP Server (`ClearSpaceMCP`)**: Query your disk space directly from Antigravity, Claude Desktop, or other MCP-compatible LLMs using 8 `readOnlyHint: true` tools and the bundled `.agents/skills/clearspace-disk-advisor/SKILL.md` skill.
- **Rich Filters**: Combine filters by **File Type**, **Size** (presets or custom Min/Max MB), **File Format** (extension search or clickable chips), **Search**, and **Not Needed / Useless**.

## Quick Start

### 1. Build the GUI App and MCP Server

```bash
bash scripts/build_app.sh
```

This builds both:
- `build/ClearSpace.app` (native macOS SwiftUI desktop app)
- `build/ClearSpaceMCP` (stdio MCP server binary)

### 2. Launch the GUI

```bash
open build/ClearSpace.app
```

### 3. Connect an LLM via MCP (Optional)

Add [mcp/mcp_config.example.json](mcp/mcp_config.example.json) to `~/.gemini/config/mcp_config.json` (Antigravity) or Claude Desktop's config — see [docs/MCP_AND_AGENTS.md](docs/MCP_AND_AGENTS.md) for details and example prompts.

### 4. Run All Tests & Safety Audits

```bash
make test
```

> **Note on Full Disk Access**: macOS restricts access to protected folders (such as Mail, Messages, or other users' directories). ClearSpace skips restricted folders gracefully and reports the count. To inspect everything, grant **Full Disk Access** in **System Settings → Privacy & Security → Full Disk Access**.

## Roadmap

- **Phase 2 (Next)**: Opt-in **Move to Trash / Delete** flow gated by `SafetyGuard`, requiring an explicit **`WILL DELETE`** confirmation modal listing exact paths, item count, and total size.
