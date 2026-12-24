import json
import os
import subprocess
import unittest
import uuid

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
MCP_BINARY = os.environ.get(
    "CLEARSPACE_MCP_BIN",
    os.path.join(REPO_ROOT, "build", "ClearSpaceMCP"),
)


class MCPClient:
    def __init__(self, binary_path: str, snapshot_dir: str) -> None:
        env = os.environ.copy()
        env["CLEARSPACE_SNAPSHOT_DIR"] = snapshot_dir
        self.proc = subprocess.Popen(
            [binary_path],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            env=env,
        )
        self._next_id = 1

    def send_notification(self, method: str, params: dict | None = None) -> None:
        payload: dict = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        assert self.proc.stdin is not None
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()

    def request(self, method: str, params: dict | None = None) -> dict:
        req_id = self._next_id
        self._next_id += 1
        payload: dict = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            payload["params"] = params
        assert self.proc.stdin is not None and self.proc.stdout is not None
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            stderr_out = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"MCP server closed stdout unexpectedly. stderr={stderr_out}")
        resp = json.loads(line)
        if resp.get("id") != req_id:
            raise AssertionError(f"Mismatched JSON-RPC id: expected {req_id}, got {resp.get('id')}")
        return resp

    def call_tool(self, name: str, arguments: dict | None = None) -> dict:
        resp = self.request("tools/call", {"name": name, "arguments": arguments or {}})
        result = resp["result"]
        if result.get("isError"):
            raise AssertionError(f"Tool {name} returned error: {result}")
        text = result["content"][0]["text"]
        return json.loads(text)

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        if self.proc.stdout:
            self.proc.stdout.close()
        if self.proc.stderr:
            self.proc.stderr.close()
        self.proc.wait(timeout=5)


@unittest.skipUnless(os.path.isfile(MCP_BINARY) and os.access(MCP_BINARY, os.X_OK), "ClearSpaceMCP binary not built yet")
class TestClearSpaceMCPServer(unittest.TestCase):
    def setUp(self) -> None:
        run_id = uuid.uuid4().hex
        self.snapshot_dir = os.path.join("/tmp", f"clearspace-mcp-snaps-{run_id}")
        self.fixture_dir = os.path.join("/tmp", f"clearspace-mcp-test-{run_id}")
        self.client = MCPClient(MCP_BINARY, self.snapshot_dir)

        os.makedirs(os.path.join(self.fixture_dir, "Downloads"), exist_ok=True)
        os.makedirs(os.path.join(self.fixture_dir, "Videos"), exist_ok=True)

        with open(os.path.join(self.fixture_dir, "Videos", "clip.mp4"), "wb") as f:
            f.write(b"V" * 160_000)
        with open(os.path.join(self.fixture_dir, "Downloads", "Installer.dmg"), "wb") as f:
            f.write(b"D" * 120_000)
        with open(os.path.join(self.fixture_dir, "debug.log"), "wb") as f:
            f.write(b"L" * 16_000)
        with open(os.path.join(self.fixture_dir, ".DS_Store"), "wb") as f:
            f.write(b"M" * 4_096)

    def tearDown(self) -> None:
        self.client.close()

    def test_initialize_ping_and_resources(self) -> None:
        init_resp = self.client.request(
            "initialize",
            {"protocolVersion": "2024-11-05", "clientInfo": {"name": "test", "version": "1.0"}},
        )
        self.assertEqual(init_resp["result"]["serverInfo"]["name"], "clearspace-mcp")
        self.client.send_notification("notifications/initialized")

        ping_resp = self.client.request("ping")
        self.assertEqual(ping_resp["result"], {})

        res_list = self.client.request("resources/list")
        uris = {r["uri"] for r in res_list["result"]["resources"]}
        self.assertIn("clearspace://volume/status", uris)
        self.assertIn("clearspace://safety/policy", uris)

        safety_res = self.client.request("resources/read", {"uri": "clearspace://safety/policy"})
        safety_data = json.loads(safety_res["result"]["contents"][0]["text"])
        self.assertTrue(safety_data["read_only"])
        self.assertFalse(safety_data["deletion_enabled"])

    def test_all_tools_declared_read_only(self) -> None:
        tools_resp = self.client.request("tools/list")
        tools = tools_resp["result"]["tools"]
        names = {t["name"] for t in tools}
        for expected in (
            "get_volume_status",
            "get_safety_status",
            "scan_hotspots",
            "scan_directory",
            "list_largest_items",
            "find_not_needed_files",
            "get_space_breakdown",
            "list_snapshots",
            "find_duplicate_files",
        ):
            self.assertIn(expected, names)
        for tool in tools:
            ann = tool.get("annotations", {})
            self.assertTrue(ann.get("readOnlyHint"), f"{tool['name']} must set readOnlyHint=true")
            self.assertFalse(ann.get("destructiveHint"), f"{tool['name']} must set destructiveHint=false")

    def test_scan_filter_junk_breakdown_and_safety(self) -> None:
        scan = self.client.call_tool("scan_directory", {"path": self.fixture_dir})
        self.assertTrue(scan["read_only"])
        self.assertFalse(scan["from_snapshot"])
        self.assertEqual(scan["total_files_scanned"], 4)
        self.assertGreater(scan["reclaimable_bytes"], 0)

        videos = self.client.call_tool(
            "list_largest_items",
            {"path": self.fixture_dir, "extensions": ["mp4"]},
        )
        self.assertEqual(videos["total_matched_count"], 1)
        self.assertEqual(videos["items"][0]["name"], "clip.mp4")

        junk = self.client.call_tool("find_not_needed_files", {"path": self.fixture_dir})
        self.assertEqual(junk["total_item_count"], 3)

        breakdown = self.client.call_tool("get_space_breakdown", {"path": self.fixture_dir})
        cat_names = {c["category"] for c in breakdown["categories"]}
        self.assertIn("videos", cat_names)
        self.assertIn("installers", cat_names)

        protected = self.client.call_tool("get_safety_status", {"check_path": "/System/Library"})
        self.assertTrue(protected["is_protected_path"])
        not_protected = self.client.call_tool("get_safety_status", {"check_path": self.fixture_dir})
        self.assertFalse(not_protected["is_protected_path"])

    def test_snapshot_persists_across_mcp_restarts(self) -> None:
        first_scan = self.client.call_tool("scan_directory", {"path": self.fixture_dir})
        self.assertFalse(first_scan["from_snapshot"])
        self.client.close()

        # Brand-new MCP process pointing at the same snapshot directory must reload from disk.
        self.client = MCPClient(MCP_BINARY, self.snapshot_dir)
        snaps = self.client.call_tool("list_snapshots")
        self.assertEqual(snaps["count"], 1)
        self.assertEqual(snaps["snapshots"][0]["total_files_scanned"], 4)

        reloaded = self.client.call_tool("scan_directory", {"path": self.fixture_dir})
        self.assertTrue(reloaded["from_snapshot"])
        self.assertEqual(reloaded["total_files_scanned"], 4)

    def test_find_duplicate_files_tool(self) -> None:
        dup_path = os.path.join(self.fixture_dir, "Downloads", "clip-copy.mp4")
        with open(dup_path, "wb") as f:
            f.write(b"V" * 160_000)

        dups = self.client.call_tool(
            "find_duplicate_files",
            {"path": self.fixture_dir, "min_size_kb": 100, "force_rescan": True},
        )
        self.assertTrue(dups["read_only"])
        self.assertEqual(dups["total_duplicate_groups"], 1)
        self.assertEqual(dups["total_extra_copies"], 1)
        self.assertGreaterEqual(dups["total_wasted_bytes"], 160_000)
        group = dups["groups"][0]
        self.assertEqual(len(group["sha256"]), 64)
        names = {item["name"] for item in group["files"]}
        self.assertEqual(names, {"clip.mp4", "clip-copy.mp4"})

    def test_exclude_cloud_drives_and_quick_scan_depth(self) -> None:
        dropbox_dir = os.path.join(self.fixture_dir, "Dropbox")
        deep_dir = os.path.join(self.fixture_dir, "Projects", "App", "Nested")
        os.makedirs(dropbox_dir, exist_ok=True)
        os.makedirs(deep_dir, exist_ok=True)
        with open(os.path.join(dropbox_dir, "cloud.bin"), "wb") as f:
            f.write(b"C" * 50_000)
        with open(os.path.join(deep_dir, "deep.bin"), "wb") as f:
            f.write(b"Z" * 40_000)

        excluded = self.client.call_tool(
            "scan_directory",
            {"path": self.fixture_dir, "exclude_cloud_drives": True, "force_rescan": True},
        )
        self.assertTrue(excluded["exclude_cloud_drives"])
        self.assertEqual(excluded["excluded_cloud_drive_count"], 1)
        self.assertEqual(excluded["total_files_scanned"], 5)

        included = self.client.call_tool(
            "scan_directory",
            {"path": self.fixture_dir, "exclude_cloud_drives": False, "force_rescan": True},
        )
        self.assertFalse(included["exclude_cloud_drives"])
        self.assertEqual(included["excluded_cloud_drive_count"], 0)
        self.assertEqual(included["total_files_scanned"], 6)

        quick = self.client.call_tool(
            "scan_directory",
            {"path": self.fixture_dir, "exclude_cloud_drives": True, "max_depth": 1, "force_rescan": True},
        )
        self.assertEqual(quick["max_depth"], 1)
        self.assertEqual(quick["total_files_scanned"], 5)
        self.assertGreater(quick["total_allocated_bytes"], 300_000)

    def test_scan_hotspots_tool(self) -> None:
        mock_home = os.path.join("/tmp", f"clearspace-mcp-home-{uuid.uuid4().hex}")
        os.makedirs(os.path.join(mock_home, "Downloads"), exist_ok=True)
        os.makedirs(os.path.join(mock_home, "Library", "Caches"), exist_ok=True)
        os.makedirs(os.path.join(mock_home, "Documents"), exist_ok=True)
        with open(os.path.join(mock_home, "Downloads", "big.dmg"), "wb") as f:
            f.write(b"D" * 16_384)
        with open(os.path.join(mock_home, "Library", "Caches", "cache.bin"), "wb") as f:
            f.write(b"C" * 16_384)
        with open(os.path.join(mock_home, "Documents", "private.pdf"), "wb") as f:
            f.write(b"P" * 32_768)

        res = self.client.call_tool("scan_hotspots", {"home_directory": mock_home})
        self.assertTrue(res["read_only"])
        self.assertEqual(res["total_files_scanned"], 2)
        names = {item["name"] for item in res["top_items"]}
        self.assertEqual(names, {"Downloads", "App & System Caches"})


if __name__ == "__main__":
    unittest.main()
