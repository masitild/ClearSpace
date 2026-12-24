# Contributing to ClearSpace

Thank you for helping make ClearSpace safer and better for macOS users.

## Core Safety Rule

**ClearSpace launches in Read-Only Safe Mode and contains zero permanent deletion APIs.** Do not introduce `removeItem(`, `unlink(`, `rmdir(`, or `truncate(` anywhere in `Sources/`. `FileManager.trashItem` is permitted **only** inside `Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift`, strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`. The automated `SafetyAuditTests` suite and `.agents/hooks/deletion_guard.py` (best-effort guardrail) enforce this policy.

## Development Setup

- **macOS 14.0+**
- **Apple Command Line Tools** (`xcode-select --install`) — full Xcode is not required
- **Python 3** (standard library only, used for safety hook and MCP integration tests)
- **Zero third-party dependencies** — please keep `Package.swift` free of external packages unless clearly justified

## Common Commands

```bash
# Build ClearSpace.app (with generated AppIcon.icns) and ClearSpaceMCP
bash scripts/build_app.sh

# Run all tests (hook tests, Swift unit tests + static safety audit, MCP stdio tests)
make test

# Run individual suites
make test-hooks
make test-swift
make test-mcp
```

## macOS HIG & Accessibility Checklist

- Give icon buttons concise visible labels (`.labelStyle(.titleAndIcon)`) or explicit text labels where ambiguous.
- Provide VoiceOver `.accessibilityLabel`, `.accessibilityValue`, `.accessibilityHint`, and `.accessibilityAddTraits` on custom tiles, charts, and rows.
- Never convey selection or status by color alone (**Differentiate Without Color** — pair colors with checkmarks, icons, or text).
- Respect `@Environment(\.accessibilityReduceMotion)` for animations and transitions.
- Never open dataless cloud placeholder files (`allocatedSize == 0` or `notDownloaded`) during hashing or scanning.

## Git Conventions

- Use **Conventional Commits** (`feat:`, `fix:`, `docs:`, `chore:`, `test:`) with clear, scoped summaries.
- Keep commits focused and passing `make test` before pushing to `main`.

## Pull Request Checklist

- [ ] `make test` passes with zero failures and zero new warnings
- [ ] `bash scripts/build_app.sh` builds both `ClearSpace.app` and `ClearSpaceMCP` cleanly
- [ ] No hardcoded machine-specific paths (like `/Users/<name>`) added to tracked files
- [ ] `docs/` and `CHANGELOG.md` updated if behavior, tools, or architecture changed
- [ ] Any new MCP tool sets `readOnlyHint: true` and `destructiveHint: false`
