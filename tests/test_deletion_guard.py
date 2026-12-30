import importlib.util
import json
import os
import subprocess
import sys
import unittest

HOOK_SCRIPT = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", ".agents", "hooks", "deletion_guard.py")
)

spec = importlib.util.spec_from_file_location("deletion_guard", HOOK_SCRIPT)
assert spec is not None and spec.loader is not None
deletion_guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deletion_guard)


def make_command_payload(cmd: str) -> dict:
    return {
        "toolCall": {
            "id": "toolu_test",
            "name": "run_command",
            "args": {"CommandLine": cmd},
        }
    }


def make_write_payload(path: str, content: str) -> dict:
    return {
        "toolCall": {
            "id": "toolu_test",
            "name": "write_file",
            "args": {"Path": path, "Content": content},
        }
    }


def make_edit_payload(path: str, replacement: str) -> dict:
    return {
        "toolCall": {
            "id": "toolu_test",
            "name": "edit_file",
            "args": {"Path": path, "Target": "old", "Replacement": replacement},
        }
    }


class TestDeletionGuard(unittest.TestCase):
    def test_safe_commands_allowed(self) -> None:
        safe_cmds = [
            "ls -la",
            "swift build --disable-sandbox",
            "swift test --disable-sandbox",
            "git status",
            "df -h /",
            "mkdir -p build/ClearSpace.app/Contents/MacOS",
            "python3 -m unittest discover -s tests -v",
            "python3 tests/test_deletion_guard.py",
            "grep -r rm src",
            'git grep -n "rm -rf" tests/',
            'git commit -m "clean up comments"',
            "git checkout -b clean-refactor",
        ]
        for cmd in safe_cmds:
            with self.subTest(cmd=cmd):
                res = deletion_guard.evaluate_hook_payload(make_command_payload(cmd))
                self.assertEqual(res["decision"], "allow")

    def test_destructive_commands_require_explicit_permission(self) -> None:
        destructive_cmds = [
            "rm file.txt",
            " rm -rf /tmp/test",
            r"\rm -rf x",
            "for f in *.txt; do rm \"$f\"; done",
            "FOO=1 rm -rf /tmp/x",
            "bash -e -c 'rm -rf ~/x'",
            "find . | xargs -I{} rm {}",
            "mv .agents/hooks /tmp/bak",
            "bash -c 'rm -rf ~/x'",
            'sh -c "unlink foo"',
            "eval 'rm -rf temp'",
            "ls -la && rm bar.txt",
            "find . -name '*.tmp' -delete",
            "find . -exec rm {} +",
            "git clean -fd",
            "git reset --hard",
            "rsync -a --delete a/ b/",
            "sed -i '' 's/force_ask/allow/g' .agents/hooks/deletion_guard.py",
            "python3 -c 'import shutil; shutil.rmtree(\"x\")'",
            "mv a.txt ~/.Trash/",
            "osascript -e 'tell application \"Finder\" to delete item 1'",
            "rmdir empty_dir",
            "unlink symlink_name",
            "truncate -s 0 app.log",
        ]
        for cmd in destructive_cmds:
            with self.subTest(cmd=cmd):
                res = deletion_guard.evaluate_hook_payload(make_command_payload(cmd))
                self.assertEqual(res["decision"], "force_ask", f"Expected force_ask for: {cmd}")
                self.assertTrue(
                    "WILL DELETE" in res["reason"] or "safety hook" in res["reason"].lower(),
                    f"Unexpected reason for {cmd}: {res['reason']}",
                )

    def test_malformed_and_empty_stdin_fail_closed(self) -> None:
        for bad_input in ("", "   ", "{not valid json", "[]", '{"toolCall": null}'):
            with self.subTest(bad_input=bad_input):
                proc = subprocess.run(
                    [sys.executable, HOOK_SCRIPT],
                    input=bad_input,
                    text=True,
                    capture_output=True,
                    check=True,
                )
                out = json.loads(proc.stdout.strip())
                self.assertEqual(out["decision"], "force_ask")
                self.assertIn("WILL DELETE", out["reason"])

    def test_hook_self_protection(self) -> None:
        for path in [
            "/workspace/ClearSpace/.agents/hooks.json",
            "/workspace/ClearSpace/.agents/hooks/deletion_guard.py",
            ".agents/hooks.json",
        ]:
            with self.subTest(path=path):
                res = deletion_guard.evaluate_hook_payload(make_edit_payload(path, "{}"))
                self.assertEqual(res["decision"], "force_ask")
                self.assertIn("safety hook", res["reason"].lower())

    def test_sources_destructive_api_blocked(self) -> None:
        path = "/workspace/ClearSpace/Sources/ClearSpaceApp/Cleaner.swift"
        res = deletion_guard.evaluate_hook_payload(
            make_write_payload(path, "try FileManager.default.removeItem(at: url)")
        )
        self.assertEqual(res["decision"], "force_ask")
        self.assertIn("WILL DELETE", res["reason"])

        edit_res = deletion_guard.evaluate_hook_payload(
            make_edit_payload(path, "try FileManager.default.trashItem(at: url, resultingItemURL: nil)")
        )
        self.assertEqual(edit_res["decision"], "force_ask")
        self.assertIn("WILL DELETE", edit_res["reason"])

        # Permanent deletion APIs must be blocked even inside Sources/ClearSpaceCore/Safety/.
        executor_path = "/workspace/ClearSpace/Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift"
        exec_perm = deletion_guard.evaluate_hook_payload(
            make_edit_payload(executor_path, "try FileManager.default.removeItem(at: url)")
        )
        self.assertEqual(exec_perm["decision"], "force_ask")

        # trashItem( is allowed ONLY in SafeTrashExecutor.swift, NOT in SafetyGuard.swift.
        guard_path = "/workspace/ClearSpace/Sources/ClearSpaceCore/Safety/SafetyGuard.swift"
        guard_trash = deletion_guard.evaluate_hook_payload(
            make_edit_payload(guard_path, "try FileManager.default.trashItem(at: url, resultingItemURL: nil)")
        )
        self.assertEqual(guard_trash["decision"], "force_ask")

        # Case-insensitive path check for APFS.
        upper_path = "/workspace/ClearSpace/sources/ClearSpaceApp/Cleaner.swift"
        upper_res = deletion_guard.evaluate_hook_payload(
            make_write_payload(upper_path, "unlink(path)")
        )
        self.assertEqual(upper_res["decision"], "force_ask")

    def test_safe_swift_source_allowed(self) -> None:
        path = "/workspace/ClearSpace/Sources/ClearSpaceCore/Scanner/DiskScanner.swift"
        res = deletion_guard.evaluate_hook_payload(
            make_write_payload(path, "let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)")
        )
        self.assertEqual(res["decision"], "allow")

    def test_cli_stdin_stdout_contract(self) -> None:
        proc_block = subprocess.run(
            [sys.executable, HOOK_SCRIPT],
            input=json.dumps(make_command_payload("rm -rf /tmp/test")),
            text=True,
            capture_output=True,
            check=True,
        )
        out_block = json.loads(proc_block.stdout.strip())
        self.assertEqual(out_block["decision"], "force_ask")
        self.assertIn("WILL DELETE", out_block["reason"])

        proc_allow = subprocess.run(
            [sys.executable, HOOK_SCRIPT],
            input=json.dumps(make_command_payload("swift test")),
            text=True,
            capture_output=True,
            check=True,
        )
        out_allow = json.loads(proc_allow.stdout.strip())
        self.assertEqual(out_allow, {"decision": "allow"})


if __name__ == "__main__":
    unittest.main()
