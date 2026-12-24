# Security Policy

## Threat Model & Guarantees

ClearSpace is built to inspect macOS disk usage with **least privilege**:

- **Zero deletion capability in Phase 1**: no destructive filesystem APIs exist anywhere under `Sources/` (verified on every test run by `SafetyAuditTests`).
- **Zero network access**: ClearSpace runs 100% locally and sends no telemetry or file metadata anywhere.
- **No elevated privileges**: runs as the normal user without `sudo`, LaunchDaemons, Login Items, Accessibility, or Automation permissions.
- **Optional Full Disk Access**: macOS restricts protected locations gracefully; ClearSpace skips unreadable directories instead of escalating privileges.
- **Defense-in-depth hooks**:
  - Agent hook: [.agents/hooks/deletion_guard.py](.agents/hooks/deletion_guard.py)
  - In-app guard: [Sources/ClearSpaceCore/Safety/SafetyGuard.swift](Sources/ClearSpaceCore/Safety/SafetyGuard.swift)
  - Full safety architecture: [docs/SAFETY.md](docs/SAFETY.md)

## Reporting a Vulnerability

If you discover a safety bypass (for example, a way for `deletion_guard.py` or `SafetyGuard` to miss a destructive operation, a path traversal issue in `ScanSnapshotStore`, or an unintended file mutation):

1. Please open a **private security advisory** via GitHub's *Security → Advisories → Report a vulnerability* tab (if enabled on the fork/repo) rather than posting exploit details publicly.
2. Include the affected file/component, reproduction steps, and expected vs. actual behavior.
