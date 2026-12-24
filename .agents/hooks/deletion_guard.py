#!/usr/bin/env python3
"""Best-effort Antigravity PreToolUse safety hook / reminder against unintended file deletion.

Reads camelCase PreToolUse JSON from stdin and emits strict camelCase JSON on stdout:
- {"decision": "allow"}
- {"decision": "force_ask", "reason": "..."}

NOTE: Pattern matching cannot catch every obfuscated shell or scripting invocation; treat this
hook as a helpful guardrail/reminder, not an unbypassable security boundary.
On unreadable or malformed stdin, it fails closed with `force_ask`.
"""

from __future__ import annotations

import json
import os
import re
import sys
from typing import Any

# Prefix matching command position (start of string/segment, wrappers, or subshell starts).
_CMD_POS = (
    r"(?:^|(?:[;&|\n`(]|\$\()\s*)"
    r"(?:(?:sudo|env|command|nohup|time|builtin|exec)\s+(?:-[A-Za-z0-9-]+\s+)*)*"
    r"(?:xargs\s+(?:-[A-Za-z0-9-]+\s+(?:\S+\s+)?)*)?"
)
_OPTIONAL_BIN = r"(?:(?:/usr/bin/|/bin/|/opt/homebrew/bin/)?)"
_Q = r"[\\'\"]?"

# Patterns matching deletion/destructive shell commands or inline scripting deletions.
COMMAND_DELETION_PATTERNS: list[tuple[str, str]] = [
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"r" + _Q + r"m\b", "rm"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"rmdir\b", "rmdir"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"unlink\b", "unlink"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"shred\b", "shred"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"srm\b", "srm"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"trash\b", "trash"),
    (r"\bgio\s+trash\b", "gio trash"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"truncate\b", "truncate"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"dd\b[^\n;&|]*\bof=", "dd of="),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"find\b[^\n;&|]*\s-delete\b", "find -delete"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"find\b[^\n;&|]*\s-exec(?:dir)?\s+(?:\\|/usr/bin/|/bin/)?(?:rm|rmdir|unlink|trash)\b", "find -exec delete"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"git\b[^\n;&|]*\bclean\b", "git clean"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"git\b[^\n;&|]*\breset\b[^\n;&|]*--hard\b", "git reset --hard"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"rsync\b[^\n;&|]*--delete(?:-[a-z-]+)?\b", "rsync --delete"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"diskutil\b[^\n;&|]*\b(?:erase|secureErase|zeroDisk|apfs\s+delete)\b", "diskutil delete/erase"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"tmutil\b[^\n;&|]*\bdelete\b", "tmutil delete"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"brew\b[^\n;&|]*\bcleanup\b", "brew cleanup"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"xcrun\s+simctl\s+delete\b", "simctl delete"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"mv\b[^\n;&|]*(?:\.Trash\b|/Trash\b)", "mv to Trash"),
    (_CMD_POS + _OPTIONAL_BIN + _Q + r"osascript\b[^\n;&|]*\b(?:delete|empty)\b", "osascript delete/empty"),
    (r"\bos\.remove\s*\(", "os.remove"),
    (r"\bos\.unlink\s*\(", "os.unlink"),
    (r"\bshutil\.rmtree\s*\(", "shutil.rmtree"),
    (r"\.unlink\s*\(", "Path.unlink()"),
    (r"\bsend2trash\b", "send2trash"),
    (r"\bremoveItem\s*\(", "FileManager.removeItem"),
    (r"\btrashItem\s*\(", "FileManager.trashItem"),
]

# Patterns for sub-commands invoked via shell -c or eval.
SUBSHELL_CMD_PATTERN = re.compile(
    r"\b(?:bash|sh|zsh|dash|ksh)\s+(?:-[a-zA-Z]*c[a-zA-Z]*)\s+(?:'([^']*)'|\"([^\"]*)\"|(\S+))"
    r"|\beval\s+(?:'([^']*)'|\"([^\"]*)\"|([^\n;&|]+))",
    re.IGNORECASE,
)

# Shell commands that modify hook files directly (bypassing edit_file/write_file guards).
HOOK_PATH_REFERENCE_PATTERN = re.compile(
    r"(?:\.agents/hooks\.json|deletion_guard\.py)", re.IGNORECASE
)
HOOK_MUTATION_PATTERN = re.compile(
    r"(?:\bsed\b|\bperl\b|\bawk\b|\btee\b|\bmv\b|\bcp\b|\bchmod\b|\bln\b|\bpython3?\b|\bruby\b|\brm\b|\btruncate\b|>>?)",
    re.IGNORECASE,
)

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


def _expand_subshells(command_line: str, depth: int = 0) -> list[str]:
    results = [command_line]
    if depth >= 3:
        return results
    for match in SUBSHELL_CMD_PATTERN.finditer(command_line):
        for group in match.groups():
            if group:
                unescaped = group.replace(r"\"", '"').replace(r"\'", "'")
                results.extend(_expand_subshells(unescaped, depth + 1))
    return results


def _command_modifies_hook_file(command_line: str) -> bool:
    for candidate in _expand_subshells(command_line):
        if HOOK_PATH_REFERENCE_PATTERN.search(candidate) and HOOK_MUTATION_PATTERN.search(candidate):
            return True
    return False


def find_command_deletions(command_line: str) -> list[str]:
    """Return labels of deletion patterns detected in a shell command (including shell -c / eval)."""
    matches: list[str] = []
    seen: set[str] = set()
    for candidate in _expand_subshells(command_line):
        for regex, label in COMPILED_COMMAND_PATTERNS:
            if label not in seen and regex.search(candidate):
                matches.append(label)
                seen.add(label)
    return matches


def find_swift_destructive_apis(text: str) -> list[str]:
    """Return labels of destructive filesystem APIs detected in source text."""
    matches: list[str] = []
    for regex, label in COMPILED_SWIFT_PATTERNS:
        if regex.search(text):
            matches.append(label)
    return matches


def _fail_closed(detail: str) -> dict[str, Any]:
    return {
        "decision": "force_ask",
        "reason": (
            "SAFETY HOOK — EXPLICIT DELETION WARNING: Could not safely evaluate tool call "
            f"({detail}). Explicit user permission is required (potential WILL DELETE risk)."
        ),
    }


def evaluate_hook_payload(payload: dict[str, Any]) -> dict[str, Any]:
    """Evaluate a PreToolUse hook payload and return a strict decision dictionary."""
    if not isinstance(payload, dict):
        return _fail_closed("payload is not a JSON object")

    tool_call = payload.get("toolCall")
    if not isinstance(tool_call, dict):
        return _fail_closed("missing or invalid toolCall")

    tool_name = tool_call.get("name", "")
    if not isinstance(tool_name, str) or not tool_name:
        return _fail_closed("missing toolCall.name")

    args = tool_call.get("args")
    if not isinstance(args, dict):
        return _fail_closed("missing or invalid toolCall.args")

    if tool_name == "run_command":
        cmd = args.get("CommandLine", "")
        if not isinstance(cmd, str):
            return _fail_closed("CommandLine is not a string")
        if _command_modifies_hook_file(cmd):
            return {
                "decision": "force_ask",
                "reason": (
                    "SAFETY HOOK: This command modifies or targets the deletion safety hook "
                    f"files. Explicit user permission is required. Command: {cmd}"
                ),
            }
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
            return _fail_closed("Path is not a string")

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
                        "Explicit user permission is required."
                    ),
                }

    return {"decision": "allow"}


def main() -> int:
    try:
        raw = sys.stdin.read()
    except OSError as exc:
        sys.stdout.write(json.dumps(_fail_closed(f"stdin read error: {exc}")) + "\n")
        return 0

    if not raw or not raw.strip():
        sys.stdout.write(json.dumps(_fail_closed("empty stdin")) + "\n")
        return 0

    try:
        payload = json.loads(raw)
    except json.JSONDecodeError as exc:
        sys.stdout.write(json.dumps(_fail_closed(f"invalid JSON: {exc.msg}")) + "\n")
        return 0

    result = evaluate_hook_payload(payload)
    sys.stdout.write(json.dumps(result) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
