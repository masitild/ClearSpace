<p align="center">
  <img src="docs/assets/app-icon.png" alt="ClearSpace App Icon" width="112" height="112" />
</p>

<h1 align="center">ClearSpace</h1>

<p align="center">
  <strong>Safe, read-only macOS disk space inspector with native GUI, duplicate detection, snapshots, and MCP support.</strong>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14%2B-0A84FF?style=flat-square" />
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square" />
  <img alt="Dependencies" src="https://img.shields.io/badge/dependencies-0-32D74B?style=flat-square" />
  <img alt="Safety" src="https://img.shields.io/badge/mode-read--only-16A34A?style=flat-square" />
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" />
</p>

**Starts strictly read-only — with optional Move to Trash.** ClearSpace visualizes what uses disk space on your Mac, highlights potentially unnecessary files and exact SHA-256 duplicates, persists compressed snapshots so you don't have to rescan every time, and exposes read-only tools over the **Model Context Protocol (MCP)**. Every launch starts in **Read-Only Safe Mode**; when you're ready to clean up, you can explicitly unlock session-only **Cleanup Mode (Move to Trash)** via the shield button (`⌘⇧S`), with every batch gated by `SafetyGuard` and an explicit **`WILL MOVE TO TRASH / WILL DELETE`** confirmation dialog.

## Highlights

- **Interactive Squarified Treemap**: Hover to inspect, click to select, double-click folders to zoom in, color-coded by file type with sparkle badges on unneeded items.
- **Breakdown Charts (Swift Charts)**: Donut chart of space by File Type and horizontal bar chart of Top 12 File Formats (extensions) with click-to-filter.
- **Sortable File List with Multi-Select Batching**: Hierarchy (**Current Folder**) or flat recursive (**All Matching Files**) views with proportional size bars, row checkboxes, `⌘`-click toggle / `⇧`-click range selection, `⌘⌥A` select all, batch **Reveal in Finder**, **Copy Paths**, nested-selection deduplication, and gated **Move N to Trash…** (`⌘⌫`) confirmation.
- **Incremental Tree Pruning & Live `FSEvents` Watch**: Trashing items updates sizes, counts, breakdowns, and saved snapshots immediately in memory without forcing a full rescan, while optional **Live Folder Watch** (`CoreServices` `FSEvents`) incrementally refreshes folders modified externally.
- **Not Needed / Useless Files Explorer**: Informed by open-source macOS cleanup categories (`mac-cleanup-py`, `Mole`), grouping caches, developer build artifacts (`DerivedData`, `node_modules`, `__pycache__`, Gradle/Simulator caches), logs/crash reports, installers (`.dmg`, `.pkg`, `.iso`, `.xip`), Trash, and temp/metadata clutter (`.DS_Store`, `._*`, `.tmp`, `.bak`, `.part`) without double-counting.
- **Duplicate File Detection (Exact SHA-256)**: 3-stage read-only detector (exact size + hardlink inode deduplication → partial head/tail hash → full streaming `CryptoKit.SHA256`) available in both the GUI **Duplicates** tab (`⌘5`) and MCP (`find_duplicate_files`).
- **Persistent Scan Snapshots**: Compressed LZFSE snapshots stored under `~/Library/Application Support/ClearSpace/snapshots/` (keyed by folder, depth, and cloud setting) so reopening the app loads instantly off the main thread. `ClearSpaceMCP` uses its own isolated `mcp-snapshots/` store by default with configurable freshness expiry; set `CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1` to opt into sharing GUI app snapshots.
- **Hotspots First (`⌘⇧H`) & Pre-Scan Access Check (`⌘⇧P`)**: Instantly scan the folders where big unneeded files usually hide (`Downloads`, `~/Library/Caches`, Xcode `DerivedData`/`Archives`, Simulator caches, `~/.cache`, `~/.npm/_cacache`, `~/Library/Logs`, Crash Reports, Trash, iOS backups) and pre-approve macOS folder permissions in one sheet before scanning.
- **Quick Scan (`⌘⇧K`) & Scan All (`⌘⇧A`)**: Choose **Quick Scan** for a fast upper-folder overview (2–4 levels deep, with exact subtree sizes summed rapidly via POSIX) or **Scan All** for a full deep scan + snapshot + duplicate detection.
- **Exclude Cloud Drives (On by Default)**: Automatically skips cloud-sync folders (iCloud Drive / `Mobile Documents`, `CloudStorage`, Google Drive, OneDrive, Dropbox, Box, MEGA, Nextcloud, etc.) and un-downloaded iCloud placeholders, with a toggle right in the sidebar, welcome screen, and MCP tools (`exclude_cloud_drives`).
- **Accessibility & macOS Design**: Labeled toolbar and tab icons, full VoiceOver labels/values/traits/actions across treemap tiles, charts, lists, and sidebar controls, **Differentiate Without Color** checkmarks on selected filters, **Reduce Motion** support, and reliable `Reveal in Finder` with parent-folder fallback for stale snapshots.
- **Read-Only MCP Server (`ClearSpaceMCP`)**: Query your disk space directly from Antigravity, Claude Desktop, or other MCP-compatible LLMs using 9 `readOnlyHint: true` tools and the bundled `.agents/skills/clearspace-disk-advisor/SKILL.md` skill.
- **Least Privilege & Zero Dependencies**: No `sudo`, no network access, no external Swift/Python packages — uses only Apple's built-in frameworks (`AppKit`, `Charts`, `CryptoKit`, `Darwin`, `Foundation`, `Observation`, `SwiftUI`, `UniformTypeIdentifiers`).

## Defense-in-Depth Safety

1. **Workspace Agent Hook** (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`) — intercepts destructive shell commands, destructive API writes into `Sources/`, and edits to the hook itself with `force_ask` and an explicit **`WILL DELETE`** warning.
2. **In-App `SafetyGuard` & `SafeTrashExecutor`** (`Sources/ClearSpaceCore/Safety/`) — always launches in `.readOnlyLocked`; session-only unlock enables **Move to Trash** (recoverable in Finder, zero permanent deletion APIs) gated by `ProtectedSystemPathHook`, `ExplicitDisclosureHook`, and an append-only audit log viewable in the app (`⌘⇧S`) and via MCP (`get_safety_status`).
3. **Static Source Audit** (`tests/ClearSpaceCoreTests/SafetyAuditTests.swift`) — scans every `.swift` file in `Sources/` (`ClearSpaceCore`, `ClearSpaceApp`, `ClearSpaceMCP`), asserts **zero** permanent deletion APIs exist, and verifies `.trashItem(` exists **only** inside `SafeTrashExecutor.swift`. `ClearSpaceMCP` remains 100% read-only.

## Quick Start

### Prerequisites
- macOS 14.0 or later
- Apple Command Line Tools (`xcode-select --install`) — full Xcode is **not** required
- Python 3 (stdlib only, for safety hook & MCP integration tests)

### 1. Build the App (with Custom Icon) and MCP Server

```bash
bash scripts/build_app.sh
```

This builds both:
- `build/ClearSpace.app` (native macOS SwiftUI desktop app with custom `AppIcon.icns`)
- `build/ClearSpaceMCP` (stdio MCP server binary)

### 2. Launch or Install

```bash
open build/ClearSpace.app
```

You can also drag `build/ClearSpace.app` into `/Applications` or your Dock to launch it anytime from its icon.

### Homebrew Tap (Once Published)

See [packaging/homebrew/README.md](packaging/homebrew/README.md) and [docs/RELEASING_AND_HOMEBREW.md](docs/RELEASING_AND_HOMEBREW.md) for setup details:

```bash
brew tap masitild/tap
brew install --cask clearspace   # GUI app (ClearSpace.app)
brew install clearspace          # Read-only MCP server (clearspace-mcp)
```

### 3. Connect an LLM via MCP (Optional)

Copy [mcp/mcp_config.example.json](mcp/mcp_config.example.json) (replacing `/path/to/ClearSpace` with your checkout path) into `~/.gemini/config/mcp_config.json` or Claude Desktop's config — see [docs/MCP_AND_AGENTS.md](docs/MCP_AND_AGENTS.md) for the full tool reference and example queries.

### 4. Run All Tests & Safety Audits

```bash
make test
```

> **Note on Full Disk Access**: macOS restricts access to protected folders (such as Mail, Messages, or other users' directories). ClearSpace skips restricted folders gracefully and reports the count. Full Disk Access is strictly optional; if you want to inspect everything, grant it in **System Settings → Privacy & Security → Full Disk Access**.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘⇧H` | Scan Big Unneeded Hotspots First |
| `⌘⇧K` | Quick Scan Mac (Upper Folder Levels) |
| `⌘⇧A` | Scan All (Full Mac + Duplicates) |
| `⌘O` | Open Folder to Scan |
| `⌘R` | Rescan Current Location |
| `⌘1` – `⌘5` | Switch view (`Treemap`, `Breakdown`, `Files`, `Not Needed`, `Duplicates`) |
| `⌘↑` | Go Up One Folder |
| `⌘⌥R` | Reveal Selected Item(s) in Finder |
| `⌘⌥A` | Select All Visible Files |
| `⌘⌫` | Move Selected Items to Trash… (Cleanup Mode only, confirmation required) |
| `⌘⌥I` | Toggle Inspector Sidebar |
| `⌘⇧P` | Check Folder Access & Permissions |
| `⌘⇧S` | Show Safety Policy & Hooks |

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Module layout, APFS accuracy, snapshots, duplicate detection, and CLT test runner design
- [docs/SAFETY.md](docs/SAFETY.md) — Defense-in-depth deletion safety hooks, protected paths, and static audit contract
- [docs/MCP_AND_AGENTS.md](docs/MCP_AND_AGENTS.md) — Connecting `ClearSpaceMCP` to Antigravity or Claude Desktop, tool reference, and example queries
- [docs/RELEASING_AND_HOMEBREW.md](docs/RELEASING_AND_HOMEBREW.md) — Release checklist, optional Developer ID signing/notarization, and Homebrew tap automation
- [CONTRIBUTING.md](CONTRIBUTING.md) — Development setup and PR checklist
- [SECURITY.md](SECURITY.md) — Threat model, least-privilege permissions, and vulnerability reporting
- [CHANGELOG.md](CHANGELOG.md) — Version history

## Roadmap

- **Completed (Phase 2)**: Opt-in session-only **Cleanup Mode (Move to Trash)** gated by `SafetyGuard` + `SafeTrashExecutor`, with explicit **`WILL DELETE / WILL MOVE TO TRASH`** confirmation modal listing exact paths, item count, and total size.
- **Completed (Release Automation & v0.4.2 Hardening)**: GitHub Release workflow (`.github/workflows/release.yml`) with optional Developer ID signing/notarization, Homebrew Cask/Formula tap templates (`packaging/homebrew/`), and 6-specialist code review hardening across safety, scanner, SwiftUI concurrency, accessibility, and MCP JSON-RPC validation.
- **Completed (Incremental Updates & Multi-Select)**: Instant in-memory `DiskNode` pruning after Move to Trash, live `CoreServices` `FSEvents` folder watching (`Live Folder Watch`), and `FileListView` multi-select batching (`⇧`/`⌘`-click, checkboxes, batch Inspector & context menus).
- **Next**: Optional Apple Developer ID signing/notarization secrets for Gatekeeper-free distributed releases.

## License

Released under the [MIT License](LICENSE).
