# ClearSpace Safety Policy & Engineering Guidelines

## Mandatory Deletion Safety Contract

1. **No Deletion Without Explicit Permission**:
   - Never delete, move to Trash, overwrite, or truncate any user or system file without explicit, informed user permission.
2. **Explicit "WILL DELETE" Disclosure**:
   - Any future deletion flow, prompt, or hook MUST explicitly state in plain language that it **WILL DELETE** (or **WILL MOVE TO TRASH**) the targeted items, listing exact file paths, item count, and total byte size before requesting confirmation.
3. **Phase 1 Strictly Read-Only**:
   - Phase 1 delivers interactive disk space visualization, filtering, and safe "not needed / useless files" identification only.
   - Zero destructive filesystem APIs (`removeItem`, `trashItem`, `unlink`, `rmdir`, `truncate`) are permitted in `Sources/` during Phase 1 (verified by `SafetyAuditTests` and `.agents/hooks/deletion_guard.py`).
4. **Defense-in-Depth Hooks**:
   - **Layer 1 (Workspace Agent Hook)**: `.agents/hooks.json` + `.agents/hooks/deletion_guard.py` intercepts destructive shell commands, destructive API writes into `Sources/`, and modifications to the hook itself with `force_ask`.
   - **Layer 2 (In-App `SafetyGuard`)**: `ClearSpaceCore.SafetyGuard` enforces `.readOnlyLocked` mode, `ProtectedSystemPathHook`, `ExplicitDisclosureHook`, and an append-only `SafetyAuditEntry` log.
