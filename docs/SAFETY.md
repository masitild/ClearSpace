# ClearSpace Safety Policy & Defense-in-Depth Design

ClearSpace is built around a strict **no deletion without explicit, informed permission** contract. `ClearSpaceApp` **always starts in Read-Only Mode**, `ClearSpaceMCP` is **100% read-only**, and Phase 2 adds an opt-in session-only **Move to Trash** mode with **zero permanent deletion APIs**.

## Defense-in-Depth Layers

### Layer 1: Workspace Agent Hook (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`)
Runs automatically on `PreToolUse` for `run_command`, `write_file`, and `edit_file`:
- **Shell command inspection**: intercepts `rm`, `rmdir`, `unlink`, `shred`, `srm`, `trash`, `gio trash`, `truncate`, `dd of=`, `find -delete`, `find -exec rm`, `git clean`, `diskutil erase/delete`, `tmutil delete`, `brew cleanup`, `xcrun simctl delete`, `xargs rm`, `mv ... .Trash`, `osascript delete/empty`, and inline Python/Swift deletion calls (`os.remove`, `shutil.rmtree`, `removeItem(`, `trashItem(`).
- **Source code guard**: intercepts writes/edits inside `Sources/` (outside `Sources/ClearSpaceCore/Safety/`) introducing `removeItem(`, `trashItem(`, `Darwin.unlink(`, `unlink(`, `rmdir(`, or `truncate(`.
- **Self-protection**: intercepts edits targeting `.agents/hooks.json` or `.agents/hooks/deletion_guard.py`.
- **Action**: emits `{"decision": "force_ask", "reason": "... WILL DELETE ..."}`, bypassing any cached "Always Allow" permissions and requiring explicit user approval.

### Layer 2: In-App `SafetyGuard` (`Sources/ClearSpaceCore/Safety/SafetyGuard.swift`)
Thread-safe hook pipeline enforced inside `ClearSpaceCore`, `ClearSpaceApp`, and `ClearSpaceMCP`:
1. **`ProtectedSystemPathHook`**: blocks `/`, `/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/var`, `/private`, `/Library/Apple`, `/Applications` root, `/Library` root, `/Users` root, user home root `~`, `~/Library` root, `~/Documents` root, `~/Desktop` root, `~/Downloads` root, and any `/.agents/hooks` path — **even when Cleanup Mode is unlocked**.
2. **`ExplicitDisclosureHook`**: rejects any Move to Trash request unless:
   - `userPermissionGranted == true`
   - `explicitDisclosureStatement` explicitly contains `"WILL DELETE"` (case-insensitive)
   - `explicitDisclosureStatement` states the exact item count
3. **`ReadOnlyPhaseHook`**: locks every launch to `.readOnlyLocked` (`isDeletionEnabled == false`). Users must explicitly click **Unlock Cleanup Mode** (`⌘⇧S`) to enable Move to Trash for the current session only (resets to Read-Only on restart).
4. **Isolated `SafeTrashExecutor`**: `Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift` is the **only** file allowed to call `FileManager.trashItem`, strictly after `SafetyGuard.authorizeMoveToTrash(_:)` passes.
5. **Append-Only Audit Log**: records mode changes, blocked attempts, authorizations, and Trash results (`timestamp`, `action`, `targetSummary`, `outcome`, `reason`), inspectable in the GUI (`⌘⇧S`) and via MCP (`get_safety_status` or `clearspace://safety/policy`).

### Layer 3: Automated Static Source Audit & MCP Read-Only Contract
- `SafetyAuditTests` recursively parses every `.swift` file in `Sources/` (all targets: `ClearSpaceCore`, `ClearSpaceApp`, `ClearSpaceMCP`), strips comments, asserts **zero** occurrences of `.removeItem(`, `Darwin.unlink(`, `unlink(`, `rmdir(`, `truncate(`, or `rm -rf`, and asserts `.trashItem(` appears **only** inside `Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift`.
- Every tool exposed by `ClearSpaceMCP` declares:
  ```json
  "annotations": {
    "readOnlyHint": true,
    "destructiveHint": false,
    "idempotentHint": true,
    "openWorldHint": false
  }
  ```

## Cloud-Download & Least-Privilege Protection
- **No accidental cloud downloads**: `Exclude Cloud Drives` is ON by default across GUI, `DiskScanner`, and `ClearSpaceMCP`, skipping `Library/CloudStorage`, `Library/Mobile Documents`, common sync folders (`Dropbox`, `OneDrive`, `Google Drive`, `Box`, `MEGA`, `Nextcloud`, etc.), and un-downloaded iCloud placeholder files (`ubiquitousItemDownloadingStatus == .notDownloaded`).
- **Dataless placeholder guard in `DuplicateDetector`**: skips `allocatedSize == 0` files and re-checks `CloudDriveClassifier.isCloudOnlyPlaceholder` before opening any `FileHandle`, preventing SHA-256 hashing from forcing macOS FileProvider to download gigabytes onto the SSD.
- **Least-privilege access precheck**: `AccessPrecheck` (`⌘⇧P`) probes standard folders as the current user without `sudo` or mandatory Full Disk Access; restricted locations are skipped gracefully.

## Phase 2 Requirements (Future Opt-In Deletion)
When deletion options are eventually added:
1. Default to **Move to Trash** where possible, with explicit permanent-delete separation.
2. Present a modal dialog explicitly stating **"This action WILL DELETE / WILL MOVE TO TRASH N items (X GB)"** along with every exact file path.
3. Require fresh confirmation per batch routed through `SafetyGuard.requestDeletion(_:)`.
4. Never allow silent or automatic background deletion.
