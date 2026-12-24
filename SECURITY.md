# Security Policy

## Threat Model & Guarantees

ClearSpace is built to inspect macOS disk usage with **least privilege** and **strict safety gates** before any file is moved to Trash:

- **Read-only by default; opt-in Move to Trash only (Phase 2)**:
  - `ClearSpaceApp` **always launches in Read-Only Safe Mode** (`.readOnlyLocked`). Users may explicitly unlock **Cleanup Mode (Move to Trash)** for the current session only (`⌘⇧S`); it automatically resets to Read-Only on restart.
  - **Zero permanent deletion APIs** (`removeItem`, `unlink`, `rmdir`, `truncate`) exist anywhere under `Sources/` (verified on every test run by `SafetyAuditTests`).
  - `FileManager.trashItem` is permitted **only** inside [Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift](Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift), strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`, kept-duplicate SHA-256 verification (for duplicate extras), and cloud-content refusal.
  - `ClearSpaceMCP` remains **100% read-only**.
- **Local execution & MCP data-flow transparency**:
  - `ClearSpaceApp` makes **zero network requests** and sends no telemetry anywhere.
  - When you attach `ClearSpaceMCP` to an LLM client (such as Antigravity or Claude Desktop), **tool responses contain scanned file names, sizes, and paths** and are sent to that MCP client/LLM provider.
  - **App snapshot isolation**: by default, `ClearSpaceMCP` uses its own isolated snapshot directory (`~/Library/Application Support/ClearSpace/mcp-snapshots`) and **cannot read** snapshots saved by `ClearSpaceApp` unless you explicitly set `CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1`.
- **No elevated privileges**: runs as the normal user without `sudo`, LaunchDaemons, Login Items, Accessibility, or Automation permissions.
- **Optional Full Disk Access**: macOS restricts protected locations gracefully; ClearSpace skips unreadable directories instead of escalating privileges.
- **Persistent audit log**: mode changes, blocked attempts, authorizations, and Move to Trash outcomes are appended to `~/Library/Application Support/ClearSpace/safety-audit.jsonl` (with cross-process `flock` locking), surviving restarts and readable by `ClearSpaceMCP`'s `get_safety_status` tool.
- **Defense-in-depth hooks**:
  - Agent hook (best-effort reminder, **not** an unbypassable sandbox): [.agents/hooks/deletion_guard.py](.agents/hooks/deletion_guard.py) — pattern matching cannot catch every obfuscated shell command, so treat it as a guardrail alongside human review.
  - In-app guard: [Sources/ClearSpaceCore/Safety/SafetyGuard.swift](Sources/ClearSpaceCore/Safety/SafetyGuard.swift)
  - Full safety architecture: [docs/SAFETY.md](docs/SAFETY.md)
- **Code signing & notarization**:
  - Local builds default to ad-hoc signing (`codesign --force --deep --sign -`), binding `CFBundleIdentifier` and `Info.plist`.
  - Release builds distributed outside your Mac should set `CODESIGN_IDENTITY="Developer ID Application: ..."` and `NOTARY_PROFILE="<keychain-profile>"` when running `scripts/build_app.sh` so Gatekeeper accepts the app without warnings.

## Reporting a Vulnerability

If you discover a safety bypass (for example, a way for `deletion_guard.py` or `SafetyGuard` to miss a destructive operation, a path traversal issue in `ScanSnapshotStore`, or an unintended file mutation):

1. Please open a **private security advisory** via GitHub's *Security → Advisories → Report a vulnerability* tab (if enabled on the fork/repo) rather than posting exploit details publicly.
2. Include the affected file/component, reproduction steps, and expected vs. actual behavior.
