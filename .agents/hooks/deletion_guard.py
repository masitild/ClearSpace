#!/usr/bin/env python3
"""Antigravity PreToolUse safety hook that guards against unintended file deletion.

Reads camelCase PreToolUse JSON from stdin and emits strict camelCase JSON on stdout:
- {"decision": "allow"}
- {"decision": "force_ask", "reason": "..."}

Every deletion or destructive operation requires explicit user permission with an
explicit warning stating that it WILL DELETE files or data.
"""

from __future__ import annotations

import json
import os
import re
import sys
from typing import Any

# Patterns matching deletion/destructive shell commands or inline scripting deletions.
COMMAND_DELETION_PATTERNS: list[tuple[str, str]] = [
    (r"(?:^|[;&|\s`(])\s*(?:/usr/bin/|/bin/)?rm\b", "rm"),
    (r"(?:^|[;&|\s`(])\s*(?:/usr/bin/|/bin/)?rmdir\b", "rmdir"),
    (r"(?:^|[;&|\s`(])\s*(?:/usr/bin/|/bin/)?unlink\b", "unlink"),
    (r"(?:^|[;&|\s`(])\s*shred\b", "shred"),
    (r"(?:^|[;&|\s`(])\s*srm\b", "srm"),
    (r"(?:^|[;&|\s`(])\s*trash\b", "trash"),
    (r"\bgio\s+trash\b", "gio trash"),
    (r"(?:^|[;&|\s`(])\s*truncate\b", "truncate"),
    (r"(?:^|[;&|\s`(])\s*dd\b[^\n]*\bof=", "dd of="),
    (r"\bfind\b[^\n]*\s-delete\b", "find -delete"),
    (r"\bfind\b[^\n]*\s-exec(?:dir)?\s+(?:rm|rmdir|unlink|trash)\b", "find -exec delete"),
    (r"\bgit\s+clean\b", "git clean"),
    (r"\bdiskutil\s+(?:erase|secureErase|zeroDisk|apfs\s+delete)\b", "diskutil delete/erase"),
    (r"\btmutil\s+delete\b", "tmutil delete"),
    (r"\bbrew\s+cleanup\b", "brew cleanup"),
    (r"\bxcrun\s+simctl\s+delete\b", "simctl delete"),
    (r"\bxargs\b[^\n]*\b(?:rm|rmdir|unlink)\b", "xargs rm/rmdir/unlink"),
    (r"\bmv\b[^\n]*(?:\.Trash\b|/Trash\b)", "mv to Trash"),
    (r"\bosascript\b[^\n]*\b(?:delete|empty)\b", "osascript delete/empty"),
    (r"\bos\.remove\b", "os.remove"),
    (r"\bos\.unlink\b", "os.unlink"),
    (r"\bshutil\.rmtree\b", "shutil.rmtree"),
    (r"\.unlink\s*\(", "Path.unlink()"),
    (r"\bsend2trash\b", "send2trash"),
    (r"\bremoveItem\s*\(", "FileManager.removeItem"),
    (r"\btrashItem\s*\(", "FileManager.trashItem"),
]

# Patterns matching destructive filesystem APIs inside Swift source code.
SWIFT_DESTRUCTIVE_PATTERNS: list[tuple[str, str]] = [
    (r"\bremoveItem\s*\(", "removeItem("),
    (r"\btrashItem\s*\(", "trashItem("),
    (r"\bDarwin\.unlink\s*\(", "Darwin.unlink("),
    (r"\bunlink\s*\(", "unlink("),
    (r"\brmdir\s*\(", "rmdir("),
    (r"\btruncate\s*\(", "truncate("),
]

COMPILED_COMMAND_PATTERNS = [
    (re.compile(pattern, re.IGNORECASE), label) for pattern, label in COMMAND_DELETION_PATTERNS
]
COMPILED_SWIFT_PATTERNS = [
    (re.compile(pattern), label) for pattern, label in SWIFT_DESTRUCTIVE_PATTERNS
]


def _normalize_path(path: str) -> str:
    if not path:
        return ""
    return os.path.normpath(path).replace("\\", "/")


def _is_hook_file(path: str) -> bool:
    norm = _normalize_path(path)
    return (
        norm.endswith("/.agents/hooks.json")
        or norm == ".agents/hooks.json"
        or norm.endswith("/.agents/hooks/deletion_guard.py")
        or norm == ".agents/hooks/deletion_guard.py"
    )


def _is_guarded_app_source(path: str) -> bool:
    norm = _normalize_path(path)
    in_sources = "/Sources/" in norm or norm.startswith("Sources/")
    in_safety = "/Sources/ClearSpaceCore/Safety/" in norm or norm.startswith("Sources/ClearSpaceCore/Safety/")
    return in_sources and not in_safety


def _extract_written_text(args: dict[str, Any]) -> str:
    parts: list[str] = []
    for key in ("Content", "Replacement"):
        val = args.get(key)
        if isinstance(val, str):
            parts.append(val)
    edits = args.get("Edits")
    if isinstance(edits, list):
        for edit in edits:
            if isinstance(edit, dict):
                rep = edit.get("Replacement")
                if isinstance(rep, str):
                    parts.append(rep)
    return "\n".join(parts)


def find_command_deletions(command_line: str) -> list[str]:
    """Return labels of deletion patterns detected in a shell command."""
    matches: list[str] = []
    for regex, label in COMPILED_COMMAND_PATTERNS:
        if regex.search(command_line):
            matches.append(label)
    return matches


def find_swift_destructive_apis(text: str) -> list[str]:
    """Return labels of destructive filesystem APIs detected in source text."""
    matches: list[str] = []
    for regex, label in COMPILED_SWIFT_PATTERNS:
        if regex.search(text):
            matches.append(label)
    return matches


def evaluate_hook_payload(payload: dict[str, Any]) -> dict[str, Any]:
    """Evaluate a PreToolUse hook payload and return a strict decision dictionary."""
    tool_call = payload.get("toolCall")
    if not isinstance(tool_call, dict):
        return {"decision": "allow"}

    tool_name = tool_call.get("name", "")
    args = tool_call.get("args")
    if not isinstance(args, dict):
        args = {}

    if tool_name == "run_command":
        cmd = args.get("CommandLine", "")
        if not isinstance(cmd, str):
            return {"decision": "allow"}
        matches = find_command_deletions(cmd)
        if matches:
            matched_str = ", ".join(matches)
            return {
                "decision": "force_ask",
                "reason": (
                    "SAFETY HOOK — EXPLICIT DELETION WARNING: This command WILL DELETE "
                    f"or remove files/data (matched: {matched_str}). Explicit user permission "
                    f"is required before any deletion can occur. Command: {cmd}"
                ),
            }
        return {"decision": "allow"}

    if tool_name in ("write_file", "edit_file"):
        path = args.get("Path", "")
        if not isinstance(path, str):
            return {"decision": "allow"}

        if _is_hook_file(path):
            return {
                "decision": "force_ask",
                "reason": (
                    "SAFETY HOOK: This edit modifies the deletion safety hook "
                    f"({path}). Explicit user permission is required."
                ),
            }

        if _is_guarded_app_source(path):
            text = _extract_written_text(args)
            matches = find_swift_destructive_apis(text)
            if matches:
                matched_str = ", ".join(matches)
                return {
                    "decision": "force_ask",
                    "reason": (
                        "SAFETY HOOK — DESTRUCTIVE API WARNING: Writing to "
                        f"{path} introduces code that WILL DELETE files (matched: {matched_str}). "
                        "Phase 1 is read-only; explicit user permission is required."
                    ),
                }

    return {"decision": "allow"}


def main() -> int:
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw) if raw.strip() else {}
        if not isinstance(payload, dict):
            payload = {}
    except json.JSONDecodeError:
        payload = {}

    result = evaluate_hook_payload(payload)
    sys.stdout.write(json.dumps(result) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
