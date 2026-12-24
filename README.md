# ClearSpace — Safe, Interactive macOS Disk Space Inspector

**Phase 1 is strictly read-only.** ClearSpace visualizes what is taking up disk space on your Mac and highlights potentially unnecessary files (caches, developer artifacts, logs, installers, Trash, and temp metadata) **without any deletion capabilities**.

## Defense-in-Depth Safety Hooks

1. **Workspace Agent Hook** (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`)
   - Intercepts destructive shell commands (`rm`, `rmdir`, `unlink`, `find -delete`, `git clean`, Trash moves, inline script deletions).
   - Intercepts edits that introduce destructive filesystem APIs (`removeItem(`, `trashItem(`, `unlink(`, `rmdir(`, `truncate(`) into `Sources/`.
   - Protects the hook files themselves from unapproved modification.
   - Always prompts with `force_ask` and an explicit **`WILL DELETE`** warning.
2. **In-App `SafetyGuard`** (`Sources/ClearSpaceCore/Safety/SafetyGuard.swift`)
   - `ReadOnlyPhaseHook`: locks Phase 1 to `.readOnlyLocked`.
   - `ProtectedSystemPathHook`: blocks OS roots, system folders, user home root, `~/Library` root, and `.agents/hooks`.
   - `ExplicitDisclosureHook`: enforces that any future deletion request includes `"WILL DELETE"`, exact item count, and explicit user permission.
   - Append-only `SafetyAuditEntry` log viewable inside the app (**Read-Only Safe Mode** badge or `⌘⇧S`).
3. **Automated Static Audit** (`Tests/ClearSpaceCoreTests/SafetyAuditTests.swift`)
   - Scans every Swift source file under `Sources/` and asserts zero destructive filesystem APIs exist.

## Features (Phase 1)

- **Interactive Squarified Treemap**: Hover to inspect, click to select, double-click folders to zoom in, with color coding by file type and sparkle badges on potentially unnecessary items.
- **Breakdown Charts (Swift Charts)**: Donut chart of space by File Type and horizontal bar chart of Top 12 File Formats (extensions) — click any row to filter immediately.
- **Sortable File List**: Works in both **Current Folder** (hierarchy) and **All Matching Files** (flat recursive search) modes, with inline proportional size bars and right-click `Reveal in Finder` / `Copy Path`.
- **Not Needed / Useless Files Explorer**: Informed by open-source macOS cleanup categories (`mac-cleanup-py`, `Mole`), grouping reclaimable space safely without double-counting nested files inside directories like `node_modules` or `DerivedData`:
  - App & System Caches
  - Developer & Build Caches (`DerivedData`, `node_modules`, `__pycache__`, Gradle/Simulator caches)
  - Logs & Crash Reports
  - Installers & Disk Images (`.dmg`, `.pkg`, `.iso`, `.xip`)
  - Trash
  - Temp & Metadata Clutter (`.DS_Store`, `._*`, `.tmp`, `.bak`, `.part`)
- **Rich Filters**: Combine filters by **File Type**, **Size** (presets or custom Min/Max MB), **File Format** (extension search or clickable chips), **Search**, and **Not Needed / Useless**.

## Quick Start

```bash
# Build & package build/ClearSpace.app
bash scripts/build_app.sh

# Launch the GUI app
open build/ClearSpace.app
```

You can also use the `Makefile`:

```bash
make test    # Runs Python hook tests + Swift unit tests & static safety audit
make app     # Builds release binary and packages build/ClearSpace.app
make run     # Packages and opens build/ClearSpace.app
```

> **Note on Full Disk Access**: macOS restricts apps from reading certain protected folders (such as Mail, Messages, or other users' folders). ClearSpace skips restricted directories gracefully and reports the count. To inspect everything, grant **Full Disk Access** to `ClearSpace.app` in **System Settings → Privacy & Security → Full Disk Access**.

## Phase 2 Roadmap

- Opt-in **Move to Trash** / **Delete** flow gated by `ClearSpaceCore.SafetyGuard`, requiring an explicit plain-language **`WILL DELETE`** confirmation modal listing exact paths, item count, and total size before any action runs.
