#!/usr/bin/env python3
"""bin/dropbox (#36): Dropbox for the relay: list, read, download, store a new file, in the operator's folders only. A stub
stands for the real rclone and answers from a small tree, whatever the case of the path, as Dropbox does. Every refusal must
leave no copy behind."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELAY = Path(__file__).resolve().parent.parent
STUB = f"""#!{sys.executable}
import hashlib, json, os, sys
d = os.path.dirname(os.path.abspath(__file__))
a = sys.argv[1:]
with open(d + "/calls", "a") as f: f.write(json.dumps({{"args": a, "env": dict(os.environ)}}) + "\\n")
if os.path.exists(d + "/error"): sys.exit(open(d + "/error").read())
tree = json.load(open(d + "/tree.json"))
def walk(folder, prefix=""):
    for e in tree[folder]:
        if e.get("Paper") and "--dropbox-show-all-exports" not in a: e = dict(e, Name=e["Name"][:-6] + ".html")
        yield dict(e, Path=prefix + e["Name"])
        if e["IsDir"] and "-R" in a: yield from walk(folder + "/" + e["Name"].lower(), prefix + e["Name"] + "/")
if a[0] == "lsjson":
    folder = a[-1][4:].lower()
    if folder not in tree:
        sys.stderr.write("error in ListJSON: directory not found")
        sys.exit(3)
    print(json.dumps(list(walk(folder))))
elif a[0] == "cat": sys.stdout.write("content")
elif a[0] == "copyto":
    src, dst = a[-2:]
    if dst.startswith("dbx:"):
        if not os.path.exists(d + "/lost"):
            data = open(src, "rb").read() + (b"!" if os.path.exists(d + "/corrupt") else b"")
            blocks = [hashlib.sha256(data[i:i + 4194304]).digest() for i in range(0, len(data), 4194304)]
            folder, _, name = dst[4:].rpartition("/")
            parts = folder.split("/")
            for i in range(1, len(parts)):  # Dropbox creates the missing parents of an upload
                here, up = "/".join(parts[:i + 1]).lower(), "/".join(parts[:i]).lower()
                if here not in tree:
                    tree[here] = []
                    tree[up].append({{"Name": parts[i], "IsDir": True, "Size": -1, "ID": "id:d", "ModTime": ""}})
            if os.path.exists(d + "/half"):
                json.dump(tree, open(d + "/tree.json", "w"))
                sys.exit("upload failed: connection reset")
            tree[folder.lower()].append({{"Name": name, "IsDir": False, "Size": len(data), "ID": "id:new", "ModTime": "",
                "Hashes": {{"dropbox": hashlib.sha256(b"".join(blocks)).hexdigest()}}}})
            json.dump(tree, open(d + "/tree.json", "w"))
    else: open(dst, "w").write("content")
else: sys.exit("unexpected call: " + " ".join(a))
"""


def folder(name):
    return {"Name": name, "IsDir": True, "Size": -1, "ID": "id:" + name, "ModTime": "2026-12-29T10:00:00.000Z"}


def file(name, size=7, **more):
    return {"Name": name, "IsDir": False, "Size": size, "ID": "id:" + name, "ModTime": "2026-12-29T10:00:00.000Z"} | more


TREE = {
    "documents": [folder("Inbox"), folder("Private"), folder("Inbox2")],
    "documents/inbox": [folder("2026"), file("A.pdf"), file("Note.paper", -1, Paper=True)],
    "documents/inbox/2026": [file("b.pdf"), file("big.txt", 5_000_000)],
    "documents/inbox2": [file("secret.txt")],
    "documents/private": [file("secret.txt")],
    "temp": [],
}


class Dropbox(unittest.TestCase):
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
        src = (RELAY / "bin/dropbox").read_text()
        for line, value in (("REAL = ", self.d / "rclone"), ("SECRET = ", self.d / "secret"), ("WORKSPACE = ", self.ws)):
            old = next(x for x in src.splitlines() if x.startswith(line))
            src = src.replace(old, f'{line}"{value}"', 1)
        (self.d / "dropbox").write_text(src)
        (self.ws / "new.pdf").write_text("new file")

    def secret(self, **changes):
        token = json.dumps({"access_token": "at" + "z" * 12, "refresh_token": self.rt, "expiry": "2000-01-01T00:00:00Z"})
        s = {"type": "dropbox", "client_id": "appkey", "client_secret": self.cs, "token": token,
             "allowed_folders": ["/Documents/Inbox", "/Temp"]} | changes  # fmt: skip
        (self.d / "secret").write_text(json.dumps({k: v for k, v in s.items() if v is not None}))

    def run_dropbox(self, *args, **env):
        return subprocess.run([sys.executable, "-I", str(self.d / "dropbox"), *args], capture_output=True, text=True,
                              cwd=self.ws, env=os.environ | env)  # fmt: skip

    def calls(self):
        f = self.d / "calls"
        return [json.loads(x) for x in f.read_text().splitlines()] if f.exists() else []

    def uploads(self):
        return [c["args"][-1] for c in self.calls() if c["args"][0] == "copyto"]

    def ok(self, *args, **env):
        p = self.run_dropbox(*args, **env)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout

    def refused(self, *args, why="", code=1):
        p = self.run_dropbox(*args)
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        self.assertIn(why, p.stderr)
        self.assertEqual([c for c in self.calls() if c["args"][0] == "copyto"], [])
        return p.stderr

    def test_list(self):
        self.assertEqual(self.ok("ls").split(), ["/Documents/Inbox", "/Temp"])
        self.assertEqual(self.ok("ls", "/"), self.ok("ls"))
        self.assertEqual(self.calls(), [])
        out = self.ok("ls", "/Documents/Inbox")
        self.assertIn("A.pdf", out)
        self.assertNotIn("b.pdf", out)
        self.assertIn("2026/b.pdf", self.ok("ls", "-R", "Documents/Inbox/"))
        self.assertEqual(self.ok("ls", "/Temp"), "")

    def test_list_hides_control_characters(self):
        (self.d / "tree.json").write_text(json.dumps({"temp": [file("x\n\x1b[2Jy")]}))
        out = self.ok("ls", "/Temp")
        self.assertEqual(len(out.splitlines()), 1)
        self.assertNotIn("\x1b", out)

    def test_outside_the_allowed_folders(self):
        for path in ("/Documents", "/Documents/Private", "/Documents/Inbox2", "/Documents/Inbox/../Private", "/Documents/Inbox/./2026",
                     "..", "/Documents/Inbox/．．/Private", "/Documents/Inbox/.. /Private", "/Documents/Inbox/a\nb"):  # fmt: skip
            with self.subTest(path):
                self.refused("ls", path)
                self.refused("cat", path + "/secret.txt")
                self.refused("get", path + "/secret.txt", ".")
                self.refused("put", "new.pdf", path + "/new.pdf")
        self.refused("cat", "/Documents/Inbox", why="file path")
        self.refused("put", "new.pdf", "/Temp", why="file path")
        self.assertEqual(self.calls(), [])

    def test_the_operators_spelling_of_an_allowed_folder_is_the_one_sent(self):
        self.ok("ls", "/DOCUMENTS/inbox/2026")
        self.assertEqual(self.calls()[-1]["args"][-1], "dbx:Documents/Inbox/2026")
        self.secret(allowed_folders=["/Pièces/"])
        (self.d / "tree.json").write_text(json.dumps({"pièces": []}))
        self.ok("ls", "PiÈces")
        self.ok("ls", "pièces")

    def test_no_access_without_allowed_folders(self):
        for folders in (None, [], "", "/Temp", [""], ["/"], ["/Temp", "/"], ["/Temp/.."], ["/Temp", 3], {"/Temp": 1}):
            with self.subTest(folders):
                self.secret(allowed_folders=folders)
                self.refused("ls", why="allowed_folders")
                self.refused("ls", "/Temp", why="allowed_folders")
        self.assertEqual(self.calls(), [])

    def test_cat(self):
        self.assertEqual(self.ok("cat", "/documents/inbox/2026/B.PDF"), "content")
        self.assertEqual(self.calls()[-1]["args"][-1], "dbx:Documents/Inbox/2026/b.pdf")
        self.refused("cat", "/Documents/Inbox/2026/big.txt", why="dropbox get")
        self.refused("cat", "/Documents/Inbox/Note.html", why="dropbox get")
        self.refused("cat", "/Documents/Inbox/2026", why="not found")
        self.refused("cat", "/Documents/Inbox/2027/b.pdf", why="not found")

    def test_get(self):
        self.ok("get", "/Documents/Inbox/2026/b.pdf", str(self.ws))
        self.assertEqual((self.ws / "b.pdf").read_text(), "content")
        self.ok("get", "/Documents/Inbox/a.pdf", "other.pdf")
        self.assertTrue((self.ws / "other.pdf").exists())
        self.ok("get", "/Documents/Inbox/Note.html", ".")
        copies = [c["args"] for c in self.calls() if c["args"][0] == "copyto"]
        self.assertTrue(copies and all("--ignore-existing" in a for a in copies))

    def test_get_refused(self):
        (self.ws / "out").symlink_to(self.d)
        for dest, why in (("new.pdf", "exists"), (str(self.d / "x.pdf"), "outside"), ("out/x.pdf", "outside"), ("no/x.pdf", "no folder"),
                          ("../x.pdf", "outside")):  # fmt: skip
            with self.subTest(dest):
                self.refused("get", "/Documents/Inbox/a.pdf", dest, why=why)
        self.refused("get", "/Documents/Inbox/2026", ".", why="not found")

    def test_put(self):
        out = self.ok("put", "new.pdf", "/documents/Inbox/2026/Invoice.pdf")
        self.assertIn("/Documents/Inbox/2026/Invoice.pdf", out)
        self.assertIn("id:new", out)
        copy = next(c for c in self.calls() if c["args"][0] == "copyto")
        self.assertEqual(copy["args"][-2:], [str(self.ws / "new.pdf"), "dbx:Documents/Inbox/2026/Invoice.pdf"])
        self.assertIn("--ignore-existing", copy["args"])

    def test_put_checks_the_content_of_a_file_of_several_blocks(self):
        (self.ws / "large.bin").write_bytes(b"0123456789abcdef" * 600_000)
        self.ok("put", "large.bin", "/Temp/large.bin")
        (self.ws / "empty.txt").touch()
        self.ok("put", "empty.txt", "/Temp/empty.txt")

    def test_put_refused(self):
        (self.ws / "empty").mkdir()
        (self.ws / "link.pdf").symlink_to(self.d / "secret")
        for src, dest, why in (
            ("new.pdf", "/Documents/Inbox/A.pdf", "already"), ("new.pdf", "/Documents/Inbox/a.PDF", "already"),
            ("new.pdf", "/Documents/Inbox/2026", "already"), ("new.pdf", "/Documents/Inbox/note.PAPER", "already"),
            ("new.pdf", "/Documents/Inbox/a.PDF/x.pdf", "is a file"), ("new.pdf", "/Documents/Inbox/2026 /x.pdf", "space"),
            ("new.pdf", "/Documents/Inbox/new/ 2026/x.pdf", "space"),
            (str(self.d / "secret"), "/Temp/x", "outside"), ("../secret", "/Temp/x", "outside"), ("link.pdf", "/Temp/x", "outside"),
            ("empty", "/Temp/x", "not a file"), ("absent", "/Temp/x", "not a file"), ("new.pdf", "/Temp/", "file path"),
            ("new.pdf", "/Temp/x/", "file path"),
        ):  # fmt: skip
            with self.subTest(f"{src} {dest}"):
                self.refused("put", src, dest, why=why)

    def test_put_creates_the_missing_folders_and_names_them(self):
        out = self.ok("put", "new.pdf", "/documents/inbox/2026/Invoices/March/x.pdf")
        self.assertEqual(self.uploads(), ["dbx:Documents/Inbox/2026/Invoices/March/x.pdf"])
        self.assertIn("created 2 folders: /Documents/Inbox/2026/Invoices, /Documents/Inbox/2026/Invoices/March\n", out)
        self.assertNotIn("created", self.ok("put", "new.pdf", "/Documents/Inbox/2026/INVOICES/march/y.pdf"))
        self.assertEqual(self.uploads()[-1], "dbx:Documents/Inbox/2026/Invoices/March/y.pdf")
        self.assertIn("created 1 folder: /Temp/a\n", self.ok("put", "new.pdf", "/Temp/a/x.pdf"))

    def test_put_uses_the_existing_folder_whatever_its_case_or_accents(self):
        tree = {"temp": [folder("Pie\u0300ces")], "temp/pie\u0300ces": []}
        (self.d / "tree.json").write_text(json.dumps(tree))
        self.assertNotIn("created", self.ok("put", "new.pdf", "/temp/PI\u00c8CES/x.pdf"))
        self.assertEqual(self.uploads(), ["dbx:Temp/Pie\u0300ces/x.pdf"])

    def test_put_never_creates_an_allowed_folder(self):
        for folders, dest in ((["/Tmep"], "/Tmep/x.pdf"), (["/Tmep"], "/Tmep/a/x.pdf"), (["/Temp", "/Temp/Sub"], "/Temp/sub/a/x.pdf")):
            with self.subTest(dest):
                self.secret(allowed_folders=folders)
                self.refused("put", "new.pdf", dest, why="allowed_folders")

    def test_put_that_fails_says_what_may_remain(self):
        (self.d / "half").touch()
        p = self.run_dropbox("put", "new.pdf", "/Temp/a/b/x.pdf")
        self.assertEqual((p.returncode, p.stdout), (1, ""))
        self.assertIn("connection reset", p.stderr)
        self.assertIn("may have been created: /Temp/a, /Temp/a/b", p.stderr)
        p = self.run_dropbox("put", "new.pdf", "/Temp/x.pdf")
        self.assertNotIn("created", p.stderr)

    def test_put_not_confirmed_by_dropbox(self):
        for state in ("lost", "corrupt"):
            with self.subTest(state):
                (self.d / state).touch()
                p = self.run_dropbox("put", "new.pdf", f"/Temp/{state}/x.pdf")
                self.assertEqual((p.returncode, p.stdout), (1, ""))
                self.assertIn(f"may have been created: /Temp/{state}", p.stderr)
                self.assertIn("check", p.stderr)
                (self.d / state).unlink()

    def test_other_commands_refused(self):
        for args in (["sync", "a", "b"], ["move", "a", "b"], ["copy", "a", "b"], ["delete", "a"], ["deletefile", "a"], ["purge", "a"],
                     ["rmdir", "a"], ["rmdirs", "a"], ["mkdir", "a"], ["link", "a"], ["config"], ["backend", "x"], ["rcat", "a"], [],
                     ["put", "new.pdf"], ["put", "new.pdf", "/Temp/x", "--immutable"], ["put", "-f", "new.pdf", "/Temp/x"],
                     ["ls", "--config", "x"], ["ls", "--dropbox-shared-folders"], ["get", "a"], ["cat", "--dump=headers", "a"],
                     ["ls", "a", "b"], ["ls", "-R"], ["ls", "-R", "/"]):  # fmt: skip
            with self.subTest(args):
                self.refused(*args, why="usage", code=2)
        self.assertEqual(self.calls(), [])

    def test_every_call_is_contained(self):
        self.ok("ls", "/Temp", RCLONE_DROPBOX_SHARED_FOLDERS="true", RCLONE_CONFIG="/x", RCLONE_LOG_FILE="/x", GH_TOKEN="t")
        self.ok("cat", "/Documents/Inbox/a.pdf")
        self.ok("put", "new.pdf", "/Temp/x.pdf")
        for c in self.calls():
            self.assertEqual(c["args"][c["args"].index("--config") + 1], "")
            self.assertEqual(c["args"][c["args"].index("--retries") + 1], "1")
            self.assertFalse(any(self.cs in x or self.rt in x for x in c["args"]))
            self.assertEqual({k for k in c["env"] if not k.startswith("RCLONE_CONFIG_DBX_")} - {"PATH", "HOME", "LC_CTYPE"}, set())
            self.assertEqual({k for k in c["env"] if k.startswith("RCLONE_CONFIG_DBX_")},
                             {f"RCLONE_CONFIG_DBX_{k}" for k in ("TYPE", "CLIENT_ID", "CLIENT_SECRET", "TOKEN")})  # fmt: skip

    def test_secret(self):
        for change, why in (({"type": "drive"}, "type"), ({"token": None}, "token"), ({"client_id": ""}, "client_id"),
                            ({"token": '{"access_token": "short-lived"}'}, "refresh_token"), ({"token": "old"}, "refresh_token")):  # fmt: skip
            with self.subTest(change):
                self.secret(**change)
                self.refused("ls", "/Temp", why=why)
        (self.d / "secret").write_text("{bad " + self.cs)
        self.assertNotIn(self.cs, self.refused("ls", why="operator"))
        (self.d / "secret").unlink()
        self.refused("ls", why="operator")
        self.assertEqual(self.calls(), [])

    def test_errors_are_clear_masked_and_not_retried(self):
        for error in ("couldn't fetch token: invalid_grant: maybe token expired?", "expired_access_token/", "invalid_access_token/..",
                      "missing_scope/.."):  # fmt: skip
            with self.subTest(error):
                (self.d / "error").write_text(f"{error} {self.cs} {self.rt}")
                before = len(self.calls())
                err = self.refused("ls", "/Temp", why="operator", code=4)
                self.assertEqual(len(self.calls()), before + 1)
                self.assertNotIn(self.cs, err)
                self.assertNotIn(self.rt, err)
        self.assertIn("permission", err)
        (self.d / "error").write_text(f"dial tcp: connection refused {self.cs}")
        self.assertNotIn(self.cs, self.refused("ls", "/Temp", why="connection refused"))


class Repository(unittest.TestCase):
    """The secret is neither exported nor logged, and the settings and the connector follow the same rules."""

    def test_relay_loop_does_not_export_the_secret(self):
        line = next(x for x in (RELAY / "bin/relay-loop").read_text().splitlines() if "oauth_token | gh_token" in x)
        self.assertIn("| dropbox_remote |", line)

    def test_log_masks_the_secret(self):
        with tempfile.TemporaryDirectory() as t:
            cs, rt, at = "dcs" + "1" * 9, "drt" + "2" * 9, "dat" + "3" * 9
            token = json.dumps({"refresh_token": rt, "access_token": at})
            Path(t, "dropbox_remote").write_text(json.dumps({"client_secret": cs, "token": token}))
            event = {"hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": {}, "tool_response": f"a {cs} b {rt} c {at}"}
            subprocess.run(["bash", str(RELAY / "policy/hooks/log-action.sh")], input=json.dumps(event), text=True, check=True,
                           env=os.environ | {"RELAY_SECRETS_DIR": t, "RELAY_LOG_DIR": t, "HOME": t})  # fmt: skip
            log = Path(t, "actions.jsonl").read_text()
            self.assertIn("a ***", log)
            for v in (cs, rt, at):
                self.assertNotIn(v, log)

    READS = ("search", "list_folder", "fetch", "get_file_metadata", "file_preview", "check_job_status", "who_am_i",
             "paper_read_document", "paper_list_recent_docs", "paper_get_doc_history")  # fmt: skip
    ASKED = ("create_file", "put_file", "get_files", "list_shared_links", "get_shared_link_metadata", "list_file_requests",
             "get_file_request")  # fmt: skip
    REFUSED = ("delete", "move", "copy", "create_shared_link", "create_file_request", "create_folder", "download_link")

    def connector(self, tool, raw=None, **tool_input):
        event = raw or json.dumps({"tool_name": tool, "tool_input": tool_input})
        out = subprocess.run(["bash", str(RELAY / "policy/hooks/guard-dropbox.sh")], input=event, capture_output=True, text=True).stdout
        return json.loads(out)["hookSpecificOutput"]["permissionDecision"] if out else "allow"

    def test_connector(self):
        p = "mcp__claude_ai_Dropbox__"
        for name in self.READS:  # free on the whole account (operator's decision, 2026-12-30)
            self.assertEqual(self.connector(p + name), "allow", name)
        for name in self.ASKED:  # a new file, or an answer that holds links anyone can open
            self.assertEqual(self.connector(p + name), "ask", name)
        self.assertEqual(self.connector(p + "put_file", file_id="id:abc", expected_rev="1"), "deny")  # replaces a file
        for name in (*self.REFUSED, "paper_edit_content", "sign_send_signature_request_reminders", "a_new_tool"):
            self.assertEqual(self.connector(p + name), "deny", name)
        self.assertEqual(self.connector("mcp__my-dropbox__delete"), "deny")
        self.assertEqual(self.connector("mcp__claude_ai_Slack__delete"), "allow")
        self.assertEqual(self.connector("Bash"), "allow")
        self.assertEqual(self.connector("", raw='{"tool_name": Dropbox'), "deny")

    def reason(self, command):
        event = json.dumps({"tool_input": {"command": command}})
        out = subprocess.run(["bash", str(RELAY / "policy/hooks/guard-bash.sh")], input=event, capture_output=True, text=True).stdout
        return json.loads(out)["hookSpecificOutput"]["permissionDecisionReason"]

    def test_the_confirmation_shows_the_whole_path(self):
        path = "/Documents/Inbox/" + "a long folder name; with & signs/" * 12 + "x.pdf"
        for command in (f'cd /workspace && dropbox put a.pdf "{path}"', f'dropbox put a.pdf \\\n  "{path}"',
                        f'dropbox 2>/dev/null put a.pdf "{path}"', f"dropbox 'put' a.pdf '{path}'"):  # fmt: skip
            with self.subTest(command[:40]):
                self.assertIn(path, self.reason(command))
        self.assertIn("missing folder is created", self.reason("dropbox put a.pdf /Temp/a.pdf"))
        two = self.reason("dropbox put a.pdf /Temp/a.pdf\ndropbox put b.pdf /Temp/b.pdf")
        self.assertIn("/Temp/a.pdf", two)
        self.assertIn("/Temp/b.pdf", two)
        for hidden in ('drop""box put b.pdf /Temp/b.pdf', "drop\\box 2>/dev/null put b.pdf /Temp/b.pdf"):
            with self.subTest(hidden):
                self.assertIn("/Temp/b.pdf", self.reason("dropbox put a.pdf /Temp/a.pdf\n" + hidden))
        both = self.reason("drive put a.pdf Invoices; dropbox put a.pdf /Temp/a.pdf")
        self.assertIn("Google Drive", both)
        self.assertIn("/Temp/a.pdf", both)

    def test_managed_settings(self):
        s = json.loads((RELAY / "policy/managed-settings.json").read_text())
        p = "mcp__claude_ai_Dropbox__"
        for name in self.REFUSED:
            self.assertIn(p + name, s["permissions"]["deny"])
        for name in self.READS:
            self.assertIn(p + name, s["permissions"]["allow"])
        for name in self.ASKED:
            self.assertIn(p + name, s["permissions"]["ask"])
        listed = [x for rules in s["permissions"].values() if isinstance(rules, list) for x in rules if x.startswith(p)]
        self.assertEqual(len(listed), len(self.READS + self.ASKED + self.REFUSED))
        self.assertIn("Bash(dropbox put *)", s["permissions"]["ask"])
        for c in ("ls", "cat", "get"):
            self.assertIn(f"Bash(dropbox {c} *)", s["permissions"]["allow"])
        hooks = [h["command"] for g in s["hooks"]["PreToolUse"] if g["matcher"] == "mcp__.*" for h in g["hooks"]]
        self.assertIn("/etc/claude-code/hooks/guard-dropbox.sh", hooks)


if __name__ == "__main__":
    unittest.main()
