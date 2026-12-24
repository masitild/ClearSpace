# ClearSpace Safety Policy & Defense-in-Depth Design

ClearSpace is built around a strict **no deletion without explicit, informed permission** contract. `ClearSpaceApp` **always starts in Read-Only Mode**, `ClearSpaceMCP` is **100% read-only**, and Phase 2 adds an opt-in session-only **Move to Trash** mode with **zero permanent deletion APIs**.

## Defense-in-Depth Layers

### Layer 1: Workspace Agent Hook (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`)
Runs on `PreToolUse` for `run_command`, `write_file`, and `edit_file`:
> **Important limitation:** `deletion_guard.py` is a **best-effort guardrail / reminder**, not an unbypassable security boundary. Pattern matching cannot catch every obfuscated shell or scripting invocation, so human review remains essential. On unreadable, empty, or malformed stdin, it **fails closed** with `force_ask`.

- **Shell command inspection**: matches destructive binaries in command position (`rm`, `rmdir`, `unlink`, `shred`, `srm`, `trash`, `gio trash`, `truncate`, `dd of=`, `find -delete`, `find -exec rm`, `git clean`, `git reset --hard`, `rsync --delete`, `diskutil erase/delete`, `tmutil delete`, `brew cleanup`, `xcrun simctl delete`, `mv ... .Trash`, `osascript delete/empty`, inline Python/Swift deletions), expands `bash/sh/zsh -c` and `eval` sub-commands, handles backslash/quote escapes (`\rm`), and avoids false positives on non-command text such as `grep -r rm src`.
- **Source code guard**: intercepts writes/edits inside `Sources/` (outside `Sources/ClearSpaceCore/Safety/`) introducing `removeItem(`, `trashItem(`, `Darwin.unlink(`, `unlink(`, `rmdir(`, or `truncate(`.
- **Self-protection**: intercepts `write_file`/`edit_file` targeting `.agents/hooks.json` or `.agents/hooks/deletion_guard.py`, as well as shell commands that reference and mutate those files (e.g., `sed`, `perl`, `tee`, `>`, `mv`, `rm`).
- **Action**: emits `{"decision": "force_ask", "reason": "... WILL DELETE ..."}`, requiring explicit user approval.

### Layer 2: In-App `SafetyGuard` (`Sources/ClearSpaceCore/Safety/SafetyGuard.swift`)
Thread-safe hook pipeline enforced inside `ClearSpaceCore`, `ClearSpaceApp`, and `ClearSpaceMCP`:
1. **`ProtectedSystemPathHook`**: blocks OS roots, system paths, sensitive user directories (including everything inside them), user media/library/document roots, other users' home folders, and `/.agents/hooks` — **even when Cleanup Mode is unlocked**:
   - Exact roots: `/`, `/Applications`, `/Library`, `/Users`, `~`, `~/Library`, `~/Library/Application Support`, `~/Documents`, `~/Desktop`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music`.
   - Recursive prefixes (path + all descendants): `/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/var`, `/private`, `/Library/Apple`, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/Library/Keychains`, `~/Library/Mail`, `~/Library/Messages`, `~/Library/Calendars`, `~/Library/Contacts`, `~/Library/Passwords`.
   - Other users' home folders under `/Users/*` (outside the current user's home directory).
   - Evaluates both the literal path and `resolvingSymlinksInPath()` to prevent symlink bypasses.
2. **`ExplicitDisclosureHook`**: rejects any Move to Trash request unless:
   - `userPermissionGranted == true`
   - `explicitDisclosureStatement` explicitly contains `"WILL DELETE"` (case-insensitive)
   - `explicitDisclosureStatement` states the exact item count
3. **`ReadOnlyPhaseHook`**: locks every launch to `.readOnlyLocked` (`isDeletionEnabled == false`). Users must explicitly click **Unlock Cleanup Mode** (`⌘⇧S`) to enable Move to Trash for the current session only (resets to Read-Only on restart).
4. **Isolated `SafeTrashExecutor`**: `Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift` is the **only** file allowed to call `FileManager.trashItem`, strictly after:
   - `SafetyGuard.authorizeMoveToTrash(_:)` passes
   - **Duplicate kept-copy check**: when trashing duplicate extras, re-verifies that the kept copy exists outside Trash and still matches its recorded SHA-256 hash (`SafeTrashExecutionError.keptDuplicateMissingOrModified` / `keptDuplicateInTargets`)
   - **Cloud-content refusal**: walks each target (without following symlinks) and refuses to trash any folder containing synced cloud directories or un-downloaded cloud placeholders (`SafeTrashExecutionError.containsCloudContent`)
5. **Persistent Append-Only Audit Log**: records mode changes, blocked attempts, authorizations, and Trash results (`timestamp`, `action`, `targetSummary`, `outcome`, `reason`) in `~/Library/Application Support/ClearSpace/safety-audit.jsonl` using cross-process `flock` locking, inspectable in the GUI (`⌘⇧S`) and via MCP (`get_safety_status` or `clearspace://safety/policy`).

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

## Cloud-Download, Trash & Package Protection
- **No accidental cloud downloads or silent cloud deletion**: `Exclude Cloud Drives` is ON by default across GUI, `DiskScanner`, and `ClearSpaceMCP`, skipping `Library/CloudStorage`, `Library/Mobile Documents`, common sync folders (`Dropbox`, `OneDrive`, `Google Drive`, `Box`, `MEGA`, `Nextcloud`, etc.), and un-downloaded iCloud placeholder files (`ubiquitousItemDownloadingStatus == .notDownloaded`). Before Trash confirmation or execution, `CloudDriveClassifier.firstCloudItem(in:)` refuses to trash any folder containing skipped cloud content.
- **Dataless placeholder & Trash guard in `DuplicateDetector`**: skips `.Trash` / `.Trashes` so trashed files are never kept over live copies, and skips `allocatedSize == 0` / `.notDownloaded` placeholders before opening any `FileHandle`.
- **Conservative junk classification**: `Safe Cache` is used only in known cache and log folders (never for `.bak`, `.old`, `.tmp`, or `.log` in arbitrary user directories), and contents of macOS packages (`.app`, `.framework`, `.photoslibrary`, etc.) are ignored.
- **Least-privilege access precheck**: `AccessPrecheck` (`⌘⇧P`) probes standard folders as the current user without `sudo` or mandatory Full Disk Access; restricted locations are skipped gracefully.
