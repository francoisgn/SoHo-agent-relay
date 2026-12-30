#!/usr/bin/env python3
"""bin/drive (#73): Google Drive for the relay: list, read, download, store a new file. A stub stands for the real rclone and
answers from a small tree. Every refusal must leave no copy behind."""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELAY = Path(__file__).resolve().parent.parent
ROOT = "rootfolderid00001"
STUB = f"""#!{sys.executable}
import hashlib, json, os, shutil, sys
d = os.path.dirname(os.path.abspath(__file__))
a = sys.argv[1:]
env = dict(os.environ)
with open(d + "/calls", "a") as f: f.write(json.dumps({{"args": a, "env": env}}) + "\\n")
if os.path.exists(d + "/error"): sys.exit(open(d + "/error").read())
tree = json.load(open(d + "/tree.json"))
here = env["RCLONE_CONFIG_KB_ROOT_FOLDER_ID"]
def walk(i, prefix=""):
    for e in tree.get(i, []):
        yield dict(e, Path=prefix + e["Name"])
        if e["IsDir"] and "-R" in a: yield from walk(e["ID"], prefix + e["Name"] + "/")
def swap():  # when a copy starts, the folder ws/sub becomes a link to another folder
    if os.path.exists(d + "/swap"):
        os.rename(d + "/ws/sub", d + "/ws/moved")
        os.symlink(d + "/outside", d + "/ws/sub")
    if os.path.exists(d + "/appear"): open(d + "/ws/a.pdf", "w").write("mine")
if a[0] == "lsjson":
    print(json.dumps([e for e in walk(here) if e["IsDir"] or "--dirs-only" not in a]))
elif a[0] == "cat":
    swap()
    if os.path.exists(d + "/cut"):
        sys.stdout.write("cont")
        sys.stdout.flush()
        sys.exit("connection reset")
    sys.stdout.write("content")
elif a[0] == "copyto":
    swap()
    src, dst = a[-2:]
    if dst.startswith("kb:"):
        if not os.path.exists(d + "/lost"):
            data = open(src, "rb").read() + (b"!" if os.path.exists(d + "/corrupt") else b"")
            tree.setdefault(here, []).append({{"Name": dst[3:], "IsDir": False, "Size": len(data), "ID": "newfileid0000001",
                "ModTime": "", "Hashes": {{"md5": hashlib.md5(data).hexdigest()}}}})
            json.dump(tree, open(d + "/tree.json", "w"))
    else: open(dst, "w").write("content")
else: sys.exit("unexpected call: " + " ".join(a))
"""


def folder(name, fid):
    return {"Name": name, "IsDir": True, "Size": -1, "ID": fid, "ModTime": "2026-12-29T10:00:00.000Z"}


def file(name, fid, size=7):
    return {"Name": name, "IsDir": False, "Size": size, "ID": fid, "ModTime": "2026-12-29T10:00:00.000Z",
            "Hashes": {"md5": hashlib.md5(b"content").hexdigest()}}  # fmt: skip


TREE = {
    ROOT: [folder("Invoices", "invoicesid0000001"), folder("Twice", "twiceid0000000001"), folder("Twice", "twiceid0000000002"),
           folder("Pie\u0300ces", "piecesid000000001"), file("top.txt", "topid000000000001")],
    "invoicesid0000001": [folder("2026", "y2026id0000000001"), file("a.pdf", "aid00000000000001"),
                          file("short.txt", "shortid", 8)],
    "y2026id0000000001": [file("b.pdf", "bid00000000000001"), file("same.txt", "sid1"), file("same.txt", "sid2"),
                          file("big.txt", "bigid", 5_000_000), file("doc.docx", "docid", -1)],
}  # fmt: skip


@unittest.skipUnless(sys.platform == "linux", "the wrapper runs in the container and needs /proc: CI runs this")
class Drive(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name).resolve()
        self.ws = self.d / "ws"
        self.ws.mkdir()
        (self.d / "rclone").write_text(STUB)
        (self.d / "rclone").chmod(0o755)
        (self.d / "tree.json").write_text(json.dumps(TREE))
        self.cs, self.rt = "cs" + "x" * 12, "rt" + "y" * 12
        self.secret()
        src = (RELAY / "bin/drive").read_text()
        for line, value in (("REAL = ", self.d / "rclone"), ("SECRET = ", self.d / "secret"), ("WORKSPACE = ", self.ws)):
            old = next(x for x in src.splitlines() if x.startswith(line))
            src = src.replace(old, f'{line}"{value}"', 1)
        (self.d / "drive").write_text(src)
        (self.ws / "new.pdf").write_text("new file")

    def secret(self, **changes):
        token = json.dumps({"access_token": "at" + "z" * 12, "refresh_token": self.rt, "expiry": "2026-01-01T00:00:00Z"})
        s = {"type": "drive", "client_id": "id.apps.example", "client_secret": self.cs, "scope": "drive", "token": token,
             "root_folder_id": ROOT} | changes  # fmt: skip
        (self.d / "secret").write_text(json.dumps({k: v for k, v in s.items() if v is not None}))

    def run_drive(self, *args, **env):
        return subprocess.run([sys.executable, "-I", str(self.d / "drive"), *args], capture_output=True, text=True,
                              cwd=self.ws, env=os.environ | env)  # fmt: skip

    def calls(self):
        f = self.d / "calls"
        return [json.loads(x) for x in f.read_text().splitlines()] if f.exists() else []

    def ok(self, *args, **env):
        p = self.run_drive(*args, **env)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout

    def refused(self, *args, why="", code=1):
        p = self.run_drive(*args)
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        self.assertIn(why, p.stderr)
        self.assertEqual([c for c in self.calls() if c["args"][0] == "copyto"], [])
        return p.stderr

    def test_list(self):
        self.assertIn("top.txt", self.ok("ls"))
        out = self.ok("ls", "Invoices")
        self.assertIn("a.pdf", out)
        self.assertNotIn("b.pdf", out)
        self.assertIn("2026/b.pdf", self.ok("ls", "-R", "Invoices/"))

    def test_list_hides_control_characters(self):
        (self.d / "tree.json").write_text(json.dumps({ROOT: [file("x\n\x1b[2Jy", "id")]}))
        out = self.ok("ls")
        self.assertEqual(len(out.splitlines()), 1)
        self.assertNotIn("\x1b", out)

    def test_accents_in_either_form(self):
        self.ok("ls", "Pi\u00e8ces")
        self.ok("ls", "Pie\u0300ces")

    def test_cat(self):
        self.assertEqual(self.ok("cat", "Invoices/2026/b.pdf"), "content")
        self.refused("cat", "Invoices/2026/big.txt", why="drive get")
        self.refused("cat", "Invoices/2026/doc.docx", why="drive get")

    def test_get(self):
        self.ok("get", "Invoices/2026/b.pdf", str(self.ws))
        self.assertEqual((self.ws / "b.pdf").read_text(), "content")
        self.ok("get", "Invoices/a.pdf", "other.pdf")
        self.assertTrue((self.ws / "other.pdf").exists())
        self.ok("get", "Invoices/2026/doc.docx", ".")
        self.assertEqual(sorted(os.listdir(self.ws)), ["b.pdf", "doc.docx", "new.pdf", "other.pdf"])

    def swap(self):
        (self.ws / "sub").mkdir()
        (self.ws / "sub/f.txt").write_text("approved")
        (self.d / "outside").mkdir()
        (self.d / "outside/f.txt").write_text("other")
        (self.d / "swap").touch()

    def test_get_keeps_to_the_folder_it_opened(self):
        self.swap()
        self.ok("get", "Invoices/a.pdf", "sub/a.pdf")
        self.assertEqual(os.listdir(self.d / "outside"), ["f.txt"])
        self.assertEqual((self.ws / "moved/a.pdf").read_text(), "content")

    def test_put_keeps_to_the_file_it_opened(self):
        self.swap()
        self.assertIn("8 bytes, md5 checked", self.ok("put", "sub/f.txt", "Invoices"))
        self.assertIn(hashlib.md5(b"approved").hexdigest(), (self.d / "tree.json").read_text())

    def test_get_leaves_nothing_that_looks_complete(self):
        (self.d / "cut").touch()
        self.refused("get", "Invoices/a.pdf", ".", why="connection reset")
        (self.d / "cut").unlink()
        self.refused("get", "Invoices/short.txt", ".", why="not the file")
        self.assertEqual(os.listdir(self.ws), ["new.pdf"])

    def test_get_does_not_replace_a_file_that_appeared(self):
        (self.d / "appear").touch()
        self.refused("get", "Invoices/a.pdf", "a.pdf", why="appeared")
        self.assertEqual((self.ws / "a.pdf").read_text(), "mine")
        self.assertEqual(sorted(os.listdir(self.ws)), ["a.pdf", "new.pdf"])

    def test_get_refused(self):
        (self.ws / "out").symlink_to(self.d)
        for dest, why in (("new.pdf", "exists"), (str(self.d / "x.pdf"), "outside"), ("out/x.pdf", "outside"), ("no/x.pdf", "no folder")):
            with self.subTest(dest):
                self.refused("get", "Invoices/a.pdf", dest, why=why)
        self.refused("get", "Invoices", ".", why="not found")
        self.refused("get", "Invoices/2026/same.txt", ".", why="2 ")

    def test_put(self):
        out = self.ok("put", "new.pdf", "Invoices/2026")
        self.assertIn("newfileid0000001", out)
        copy = next(c for c in self.calls() if c["args"][0] == "copyto")
        self.assertEqual(copy["env"]["RCLONE_CONFIG_KB_ROOT_FOLDER_ID"], "y2026id0000000001")
        self.assertEqual(copy["args"][-1], "kb:new.pdf")
        self.assertRegex(copy["args"][-2], "^/proc/[0-9]+/fd/[0-9]+$")
        self.assertIn("--ignore-existing", copy["args"])
        self.ok("put", "new.pdf", "/")

    def test_put_expected_folder(self):
        self.refused("put", "new.pdf", "Invoices", "--folder-id", "anotherid0000001", why="id")
        self.ok("put", "new.pdf", "Invoices", "--folder-id", "invoicesid0000001")

    def test_put_refused(self):
        (self.ws / "b.pdf").write_text("other")
        (self.ws / "empty").mkdir()
        os.mkfifo(self.ws / "pipe")
        (self.ws / "link.pdf").symlink_to(self.d / "secret")
        for src, dest, why in (
            ("b.pdf", "Invoices/2026", "already"), ("new.pdf", "Missing", "not found"), ("new.pdf", "Invoices/2027", "not found"),
            ("new.pdf", "Twice", "2 "), ("new.pdf", "Invoices/../Twice", "path"), ("new.pdf", "", "path"),
            ("new.pdf", "Invoices/a.pdf", "not found"), (str(self.d / "secret"), "Invoices", "outside"),
            ("link.pdf", "Invoices", "outside"), ("empty", "Invoices", "not a file"), ("pipe", "Invoices", "not a file"), ("absent", "Invoices", "not a file"),
        ):  # fmt: skip
            with self.subTest(f"{src} {dest}"):
                self.refused("put", src, dest, why=why)

    def test_put_not_confirmed_by_drive(self):
        (self.d / "lost").touch()
        p = self.run_drive("put", "new.pdf", "Invoices")
        self.assertEqual(p.returncode, 1)
        self.assertIn("check", p.stderr)

    def test_put_stored_with_other_content(self):
        (self.d / "corrupt").touch()
        p = self.run_drive("put", "new.pdf", "Invoices")
        self.assertEqual(p.returncode, 1)
        self.assertIn("check", p.stderr)

    def test_other_commands_refused(self):
        for args in (["sync", "a", "b"], ["move", "a", "b"], ["delete", "a"], ["deletefile", "a"], ["purge", "a"], ["rmdir", "a"],
                     ["mkdir", "a"], ["link", "a"], ["config"], ["dedupe"], ["cleanup"], ["backend", "x"], ["rcat", "a"], [],
                     ["put", "new.pdf"], ["put", "new.pdf", "Invoices", "--drive-shared-with-me"], ["ls", "--config", "x"],
                     ["ls", "--drive-trashed-only"], ["get", "a"], ["cat", "--dump=headers", "a"], ["ls", "a", "b"]):  # fmt: skip
            with self.subTest(args):
                self.refused(*args, why="usage", code=2)
        self.assertEqual(self.calls(), [])

    def test_every_call_is_contained(self):
        self.ok("ls", "Invoices", RCLONE_DRIVE_SHARED_WITH_ME="true", RCLONE_CONFIG="/x", RCLONE_LOG_FILE="/x", GH_TOKEN="t")
        self.ok("cat", "top.txt")
        self.ok("put", "new.pdf", "Invoices")
        for c in self.calls():
            self.assertIn("--drive-skip-shortcuts", c["args"])
            self.assertEqual(c["args"][c["args"].index("--config") + 1], "")
            self.assertFalse(any(self.cs in x or self.rt in x for x in c["args"]))
            self.assertEqual({k for k in c["env"] if not k.startswith("RCLONE_CONFIG_KB_")} - {"PATH", "HOME", "LC_CTYPE"}, set())

    def test_secret(self):
        for change, why in (({"root_folder_id": None}, "root_folder_id"), ({"root_folder_id": "root"}, "root_folder_id"),
                            ({"type": "dropbox"}, "type"), ({"token": None}, "token"), ({"client_id": ""}, "client_id")):  # fmt: skip
            with self.subTest(change):
                self.secret(**change)
                self.refused("ls", why=why)
        (self.d / "secret").write_text("{bad " + self.cs)
        self.assertNotIn(self.cs, self.refused("ls", why="operator"))
        (self.d / "secret").unlink()
        self.refused("ls", why="operator")
        self.assertEqual(self.calls(), [])

    def test_errors_are_clear_and_masked(self):
        (self.d / "error").write_text(f"couldn't fetch token: invalid_grant {self.cs} {self.rt}")
        err = self.refused("ls", why="operator", code=4)
        self.assertNotIn(self.cs, err)
        self.assertNotIn(self.rt, err)
        (self.d / "error").write_text(f"HTTP 500 {self.cs}")
        self.assertNotIn(self.cs, self.refused("ls", why="HTTP 500"))


class Repository(unittest.TestCase):
    """The secret is neither exported nor logged, and the settings and the connector follow the same rules."""

    def test_relay_loop_does_not_export_the_secret(self):
        line = next(x for x in (RELAY / "bin/relay-loop").read_text().splitlines() if "oauth_token | gh_token" in x)
        self.assertIn("| drive_remote |", line)

    def test_log_masks_the_secret(self):
        with tempfile.TemporaryDirectory() as t:
            cs, rt, at = "dcs" + "1" * 9, "drt" + "2" * 9, "dat" + "3" * 9
            token = json.dumps({"refresh_token": rt, "access_token": at})
            Path(t, "drive_remote").write_text(json.dumps({"client_secret": cs, "token": token}))
            event = {"hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": {}, "tool_response": f"a {cs} b {rt} c {at}"}
            subprocess.run(["bash", str(RELAY / "policy/hooks/log-action.sh")], input=json.dumps(event), text=True, check=True,
                           env=os.environ | {"RELAY_SECRETS_DIR": t, "RELAY_LOG_DIR": t, "HOME": t})  # fmt: skip
            log = Path(t, "actions.jsonl").read_text()
            self.assertIn("a ***", log)
            for v in (cs, rt, at):
                self.assertNotIn(v, log)

    def log(self, d, response, **env):
        event = {"hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": {}, "tool_response": response}
        subprocess.run(["bash", str(RELAY / "policy/hooks/log-action.sh")], input=json.dumps(event), text=True, check=True,
                       env=os.environ | {"RELAY_SECRETS_DIR": d, "RELAY_LOG_DIR": d, "HOME": d} | env)  # fmt: skip
        return Path(d, "actions.jsonl").read_text()

    def test_log_passes_no_secret_as_an_argument(self):
        with tempfile.TemporaryDirectory() as t:
            cs = "dcs" + "4" * 9
            for name in ("drive_remote", "inbox_butler_credentials"):
                Path(t, name).write_text(json.dumps({"client_secret": cs + name[0]}))
            stub = Path(t, "bin", "jq")
            stub.parent.mkdir()
            stub.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" >>"{t}/args"\nexec "{shutil.which("jq")}" "$@"\n')
            stub.chmod(0o755)
            log = self.log(t, f"x {cs}d {cs}i", PATH=f"{stub.parent}:{os.environ['PATH']}")
            self.assertIn("x *** ***", log)
            self.assertIn("session_id", Path(t, "args").read_text())
            self.assertNotIn(cs, Path(t, "args").read_text())

    def test_log_keeps_the_other_masks(self):
        cs = "ibs" + "5" * 9
        for content in ("{}\n{}", "", "{bad", '{"client_secret": 3}'):
            with self.subTest(content), tempfile.TemporaryDirectory() as t:
                Path(t, "inbox_butler_credentials").write_text(json.dumps({"installed": {"client_secret": cs}}))
                Path(t, "drive_remote").write_text(content)
                self.assertIn("x ***", self.log(t, f"x {cs}"))

    def connector(self, tool, raw=None, **tool_input):
        event = raw or json.dumps({"tool_name": tool, "tool_input": tool_input})
        out = subprocess.run(["bash", str(RELAY / "policy/hooks/guard-drive.sh")], input=event, capture_output=True, text=True).stdout
        return json.loads(out)["hookSpecificOutput"]["permissionDecision"] if out else "allow"

    def test_connector(self):
        p = "mcp__claude_ai_Google_Drive__"
        for name in ("search_files", "get_file_metadata", "read_file_content", "download_file_content", "list_recent_files",
                     "get_file_permissions"):  # fmt: skip
            self.assertEqual(self.connector(p + name), "ask", name)  # the whole Drive, not one folder
        self.assertEqual(self.connector(p + "create_file"), "ask")
        self.assertEqual(self.connector(p + "create_file", contentMimeType="application/vnd.google-apps.folder"), "deny")
        for server in ("claude_ai_Google_Docs", "claude_ai_Google_Sheets", "google-slides"):
            self.assertEqual(self.connector(f"mcp__{server}__update_doc"), "ask", server)
        for name in ("share_file", "trash_file", "update_file", "copy_file", "delete_file", "request_access", "a_new_tool"):
            self.assertEqual(self.connector(p + name), "deny", name)
        self.assertEqual(self.connector("mcp__my_gdrive__share_file"), "deny")
        self.assertEqual(self.connector("mcp__claude_ai_Slack__share_file"), "allow")
        self.assertEqual(self.connector("Bash"), "allow")
        self.assertEqual(self.connector("", raw='{"tool_name": google_drive'), "deny")

    def test_managed_settings(self):
        s = json.loads((RELAY / "policy/managed-settings.json").read_text())
        p = "mcp__claude_ai_Google_Drive__"
        for name in ("share_file", "trash_file", "update_file", "copy_file"):
            self.assertIn(p + name, s["permissions"]["deny"])
        for name in ("create_file", "search_files", "read_file_content", "download_file_content"):
            self.assertIn(p + name, s["permissions"]["ask"])
        self.assertIn("Bash(drive put *)", s["permissions"]["ask"])
        for c in ("ls", "cat", "get"):
            self.assertIn(f"Bash(drive {c} *)", s["permissions"]["allow"])
        hooks = [h["command"] for g in s["hooks"]["PreToolUse"] if g["matcher"] == "mcp__.*" for h in g["hooks"]]
        self.assertIn("/etc/claude-code/hooks/guard-drive.sh", hooks)


if __name__ == "__main__":
    unittest.main()
