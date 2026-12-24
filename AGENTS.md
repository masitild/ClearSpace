# ClearSpace Safety Policy & Engineering Guidelines

## Mandatory Deletion Safety Contract

1. **No Deletion Without Explicit Permission**:
   - Never delete, move to Trash, overwrite, or truncate any user or system file without explicit, informed user permission.
2. **Explicit "WILL DELETE" Disclosure**:
   - Any deletion/Trash flow, prompt, or hook MUST explicitly state in plain language that it **WILL DELETE** (or **WILL MOVE TO TRASH**) the targeted items, listing exact file paths, item count, and total byte size before requesting confirmation.
3. **Phase 2 Safe Move-to-Trash Only (Starts Read-Only)**:
   - `ClearSpaceApp` **always launches in Read-Only Safe Mode** (`.readOnlyLocked`). Users may explicitly unlock **Cleanup Mode (Move to Trash)** for the current session via the shield button (`⌘⇧S`); it automatically resets to Read-Only on restart.
   - **Zero permanent deletion APIs** (`removeItem`, `unlink`, `rmdir`, `truncate`) are permitted anywhere in `Sources/`.
   - `FileManager.trashItem` is permitted **ONLY** inside `Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift`, strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`.
   - `ClearSpaceMCP` remains **100% read-only**.
4. **Defense-in-Depth Hooks**:
   - **Layer 1 (Workspace Agent Hook)**: `.agents/hooks.json` + `.agents/hooks/deletion_guard.py` intercepts destructive shell commands, destructive API writes into `Sources/`, and modifications to the hook itself with `force_ask`.
   - **Layer 2 (In-App `SafetyGuard`)**: `ClearSpaceCore.SafetyGuard` enforces `.readOnlyLocked` default, `ProtectedSystemPathHook`, `ExplicitDisclosureHook`, and an append-only `SafetyAuditEntry` log.
   - **Layer 3 (Static Source Audit)**: `SafetyAuditTests` verifies zero permanent deletion APIs across all of `Sources/` and ensures `.trashItem(` exists only inside `SafeTrashExecutor.swift`.
