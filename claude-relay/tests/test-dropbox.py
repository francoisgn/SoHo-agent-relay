#!/usr/bin/env python3
"""bin/dropbox (#36): Dropbox for the relay: list, read, download, store a new file, in the operator's folders only. The
wrapper runs in this process, for speed, and a function stands for rclone: it answers from a small tree, whatever the case of
the path, as Dropbox does, and really opens the local files it is given. `Process` runs the real script. Every refusal must
leave no copy behind."""

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path

RELAY = Path(__file__).resolve().parent.parent


def dropbox_hash(data):
    blocks = [hashlib.sha256(data[i : i + 4194304]).digest() for i in range(0, len(data), 4194304)]
    return hashlib.sha256(b"".join(blocks)).hexdigest()


class Rclone:
    """Stands for subprocess.run on the real rclone. `before` runs when a copy starts; `error` makes every call fail; `fail`
    maps a command to an error text or an exception."""

    def __init__(self, tree):
        self.tree, self.calls, self.sent = json.loads(json.dumps(tree)), [], []
        self.error, self.fail, self.before = None, {}, None
        self.lost = self.corrupt = self.half = False

    def __call__(self, cmd, stdin, stdout, stderr, timeout, env):
        a = cmd[1:]
        self.calls.append({"args": a, "env": env, "timeout": timeout})
        out, err, code = b"", "", 0
        if a[0] in ("copyto", "cat") and self.before:
            self.before()
        fail = self.error or self.fail.get(a[0])
        if isinstance(fail, Exception):
            raise fail
        if fail and a[0] != "cat":
            err, code = fail, 1
        elif a[0] == "lsjson":
            folder = a[-1][4:].lower()
            if folder in self.tree:
                out = json.dumps(list(self.walk(a, folder))).encode()
            else:
                err, code = "error in ListJSON: directory not found", 3
        elif a[0] == "cat":
            out = b"content"
            if fail:
                out, err, code = b"cont", fail, 1
        elif a[0] == "copyto" and a[-1].startswith("dbx:"):
            err = self.upload(Path(a[-2]).read_bytes(), a[-1][4:])
            code = 1 if err else 0
        elif a[0] == "copyto":
            Path(a[-1]).write_bytes(b"content")
        else:
            raise AssertionError("unexpected call: " + " ".join(a))
        if stdout is None:
            sys.stdout.write(out.decode())
        elif stdout != subprocess.PIPE:
            os.write(stdout, out)
        return subprocess.CompletedProcess(cmd, code, out, err.encode())

    def walk(self, a, folder, prefix=""):
        for e in self.tree[folder]:
            if e.get("Paper") and "--dropbox-show-all-exports" not in a:
                e = dict(e, Name=e["Name"][:-6] + ".html")
            yield dict(e, Path=prefix + e["Name"])
            if e["IsDir"] and "-R" in a:
                yield from self.walk(a, folder + "/" + e["Name"].lower(), prefix + e["Name"] + "/")

    def upload(self, data, dest):
        self.sent.append(data)
        if self.lost:
            return ""
        data += b"!" if self.corrupt else b""
        folder, _, name = dest.rpartition("/")
        parts = folder.split("/")
        for i in range(1, len(parts)):  # Dropbox creates the missing parents of an upload
            here, up = "/".join(parts[: i + 1]).lower(), "/".join(parts[:i]).lower()
            if here not in self.tree:
                self.tree[here] = []
                self.tree[up].append({"Name": parts[i], "IsDir": True, "Size": -1, "ID": "id:d", "ModTime": ""})
        if self.half:
            return "upload failed: connection reset"
        self.tree[folder.lower()].append({"Name": name, "IsDir": False, "Size": len(data), "ID": "id:new", "ModTime": "",
                                          "Hashes": {"dropbox": dropbox_hash(data)}})  # fmt: skip
        return ""


def folder(name):
    return {"Name": name, "IsDir": True, "Size": -1, "ID": "id:" + name, "ModTime": "2026-12-29T10:00:00.000Z"}


def file(name, size=7, **more):
    return {"Name": name, "IsDir": False, "Size": size, "ID": "id:" + name, "ModTime": "2026-12-29T10:00:00.000Z",
            "Hashes": {"dropbox": dropbox_hash(b"content")}} | more  # fmt: skip


TREE = {
    "documents": [folder("Inbox"), folder("Private"), folder("Inbox2")],
    "documents/inbox": [folder("2026"), file("A.pdf"), file("Note.paper", -1, Paper=True)],
    "documents/inbox/2026": [file("b.pdf"), file("big.txt", 5_000_000)],
    "documents/inbox2": [file("secret.txt")],
    "documents/private": [file("secret.txt")],
    "temp": [],
}


def load(d, workspace):
    """The wrapper as a module, on test paths."""
    loader = importlib.machinery.SourceFileLoader("dropbox_wrapper", str(RELAY / "bin/dropbox"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    sys.dont_write_bytecode = True
    loader.exec_module(module)
    module.REAL, module.SECRET, module.WORKSPACE = str(d / "rclone"), str(d / "secret"), str(workspace)
    return module


@unittest.skipUnless(sys.platform == "linux", "the wrapper runs in the container and needs /proc: CI runs this")
class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name).resolve()
        self.ws = self.d / "ws"
        self.ws.mkdir()
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.ws)
        self.cs, self.rt = "cs" + "x" * 12, "rt" + "y" * 12
        self.secret()
        (self.ws / "new.pdf").write_text("new file")

    def secret(self, **changes):
        token = json.dumps({"access_token": "at" + "z" * 12, "refresh_token": self.rt, "expiry": "2000-01-01T00:00:00Z"})
        s = {"type": "dropbox", "client_id": "appkey", "client_secret": self.cs, "token": token,
             "allowed_folders": ["/Documents/Inbox", "/Temp"]} | changes  # fmt: skip
        (self.d / "secret").write_text(json.dumps({k: v for k, v in s.items() if v is not None}))


class Dropbox(Base):
    def setUp(self):
        super().setUp()
        self.rclone = Rclone(TREE)
        self.m = load(self.d, self.ws)
        self.m.subprocess = types.SimpleNamespace(**{k: getattr(subprocess, k) for k in ("PIPE", "DEVNULL", "SubprocessError", "TimeoutExpired")})
        self.m.subprocess.run = self.rclone
        self.m.time = types.SimpleNamespace(sleep=lambda s: None)

    def run_dropbox(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = self.m.run(list(args))
        return subprocess.CompletedProcess(args, code, out.getvalue(), err.getvalue())

    def calls(self):
        return self.rclone.calls

    def uploads(self):
        return [c["args"][-1] for c in self.calls() if c["args"][0] == "copyto"]

    def files(self):
        return sorted(p.name for p in self.ws.iterdir())

    def ok(self, *args):
        p = self.run_dropbox(*args)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout

    def refused(self, *args, why="", code=1):
        before = self.files()
        p = self.run_dropbox(*args)
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        self.assertIn(why, p.stderr)
        self.assertEqual(self.uploads(), [])
        self.assertEqual(self.files(), before)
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
        self.rclone.tree = {"temp": [file("x\n\x1b[2Jy")]}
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
        self.rclone.tree = {"pièces": []}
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
        self.assertEqual(self.files(), ["Note.html", "b.pdf", "new.pdf", "other.pdf"])

    def test_get_refused(self):
        (self.ws / "out").symlink_to(self.d)
        for dest, why in (("new.pdf", "exists"), (str(self.d / "x.pdf"), "outside"), ("out/x.pdf", "outside"), ("no/x.pdf", "no folder"),
                          ("../x.pdf", "outside")):  # fmt: skip
            with self.subTest(dest):
                self.refused("get", "/Documents/Inbox/a.pdf", dest, why=why)
        self.refused("get", "/Documents/Inbox/2026", ".", why="not found")
        (self.ws / "nowhere").symlink_to(self.d / "x.pdf")
        self.refused("get", "/Documents/Inbox/a.pdf", "nowhere", why="exists")
        self.assertFalse((self.d / "x.pdf").exists())

    def swap(self):
        """What happens when a copy starts: the folder `sub` has become a link to a folder outside the workspace."""
        (self.ws / "sub").mkdir()
        (self.ws / "sub/f.txt").write_text("approved")
        (self.d / "outside").mkdir()
        (self.d / "outside/f.txt").write_text("not for you")

        def swap():
            (self.ws / "sub").rename(self.ws / "moved")
            (self.ws / "sub").symlink_to(self.d / "outside")

        self.rclone.before = swap

    def test_get_in_a_folder_swapped_during_the_download(self):
        self.swap()
        self.ok("get", "/Documents/Inbox/a.pdf", "sub/a.pdf")
        self.assertEqual(os.listdir(self.d / "outside"), ["f.txt"])
        self.assertEqual((self.ws / "moved/a.pdf").read_text(), "content")

    def test_put_from_a_folder_swapped_before_the_upload(self):
        self.swap()
        self.ok("put", "sub/f.txt", "/Temp/f.txt")
        self.assertEqual(self.rclone.sent, [b"approved"])

    def test_get_leaves_nothing_that_looks_complete(self):
        late = subprocess.TimeoutExpired("rclone", 3600)
        for fail, why in (("connection reset", "connection reset"), (late, "did not finish")):
            with self.subTest(why):
                self.rclone.fail = {"cat": fail}
                self.refused("get", "/Documents/Inbox/a.pdf", "a.pdf", why=why)
        self.rclone.fail = {}
        for change in ({"Size": 8}, {"Hashes": {"dropbox": "0"}}, {"Hashes": None}):
            with self.subTest(change):
                self.rclone.tree["temp"] = [file("x.pdf", **change)] if "Size" not in change else [file("x.pdf", 8)]
                self.refused("get", "/Temp/x.pdf", "x.pdf", why="not the file")

    def test_get_does_not_replace_a_file_that_appeared(self):
        self.rclone.before = lambda: (self.ws / "a.pdf").write_text("mine")
        p = self.run_dropbox("get", "/Documents/Inbox/a.pdf", "a.pdf")
        self.assertEqual(p.returncode, 1)
        self.assertIn("appeared", p.stderr)
        self.assertEqual((self.ws / "a.pdf").read_text(), "mine")
        self.assertEqual(self.files(), ["a.pdf", "new.pdf"])

    def test_put(self):
        out = self.ok("put", "new.pdf", "/documents/Inbox/2026/Invoice.pdf")
        self.assertIn("/Documents/Inbox/2026/Invoice.pdf", out)
        self.assertIn("id:new", out)
        copy = next(c for c in self.calls() if c["args"][0] == "copyto")
        self.assertRegex(copy["args"][-2], rf"^/proc/{os.getpid()}/fd/[0-9]+$")
        self.assertEqual(copy["args"][-1], "dbx:Documents/Inbox/2026/Invoice.pdf")
        self.assertEqual(self.rclone.sent, [b"new file"])
        self.assertIn("--ignore-existing", copy["args"])

    def test_put_checks_the_content_of_a_file_of_several_blocks(self):
        (self.ws / "large.bin").write_bytes(b"0123456789abcdef" * 600_000)
        self.ok("put", "large.bin", "/Temp/large.bin")
        (self.ws / "empty.txt").touch()
        self.ok("put", "empty.txt", "/Temp/empty.txt")

    def test_put_refused(self):
        (self.ws / "empty").mkdir()
        (self.ws / "link.pdf").symlink_to(self.d / "secret")
        os.mkfifo(self.ws / "pipe")
        for src, dest, why in (
            ("new.pdf", "/Documents/Inbox/A.pdf", "already"), ("new.pdf", "/Documents/Inbox/a.PDF", "already"),
            ("new.pdf", "/Documents/Inbox/2026", "already"), ("new.pdf", "/Documents/Inbox/note.PAPER", "already"),
            ("new.pdf", "/Documents/Inbox/a.PDF/x.pdf", "is a file"), ("new.pdf", "/Documents/Inbox/2026 /x.pdf", "space"),
            ("new.pdf", "/Documents/Inbox/new/ 2026/x.pdf", "space"),
            (str(self.d / "secret"), "/Temp/x", "outside"), ("../secret", "/Temp/x", "outside"), ("link.pdf", "/Temp/x", "outside"),
            ("pipe", "/Temp/x", "not a file"), ("new.pdf", "/Temp/x.pdf ", "space"), ("new.pdf", "/Temp/ x.pdf", "space"),
            ("new.pdf", "/Temp/x.pdf.", "dot"), ("new.pdf", "/Temp/a\\b.pdf", "special"), ("new.pdf", "/Temp/a\uff0fb.pdf", "special"),
            ("new.pdf", "/Temp/new./x.pdf", "dot"), ("empty", "/Temp/x", "not a file"), ("absent", "/Temp/x", "not a file"), ("new.pdf", "/Temp/", "file path"),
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
        self.rclone.tree = {"temp": [folder("Pie\u0300ces")], "temp/pie\u0300ces": []}
        self.assertNotIn("created", self.ok("put", "new.pdf", "/temp/PI\u00c8CES/x.pdf"))
        self.assertEqual(self.uploads(), ["dbx:Temp/Pie\u0300ces/x.pdf"])

    def test_put_never_creates_an_allowed_folder(self):
        for folders, dest in ((["/Tmep"], "/Tmep/x.pdf"), (["/Tmep"], "/Tmep/a/x.pdf"), (["/Temp", "/Temp/Sub"], "/Temp/sub/a/x.pdf")):
            with self.subTest(dest):
                self.secret(allowed_folders=folders)
                self.refused("put", "new.pdf", dest, why="allowed_folders")

    def test_put_that_fails_says_what_may_remain(self):
        self.rclone.half = True
        p = self.run_dropbox("put", "new.pdf", "/Temp/a/b/x.pdf")
        self.assertEqual((p.returncode, p.stdout), (1, ""))
        self.assertIn("connection reset", p.stderr)
        self.assertIn("may have been created: /Temp/a, /Temp/a/b", p.stderr)
        p = self.run_dropbox("put", "new.pdf", "/Temp/x.pdf")
        self.assertNotIn("created", p.stderr)
        self.rclone.fail = {"copyto": subprocess.TimeoutExpired("rclone", 3600)}
        p = self.run_dropbox("put", "new.pdf", "/Temp/c/x.pdf")
        self.assertEqual((p.returncode, p.stdout), (1, ""))
        self.assertIn("did not finish", p.stderr)
        self.assertIn("may have been created: /Temp/c", p.stderr)

    def test_put_that_cannot_be_checked_says_it_was_sent(self):
        for n, fail in enumerate(("HTTP 500", "expired_access_token/", subprocess.TimeoutExpired("rclone", 300))):
            with self.subTest(str(fail)):
                self.rclone.fail = {}
                self.rclone.before = lambda: self.rclone.fail.update(lsjson=fail)
                p = self.run_dropbox("put", "new.pdf", f"/Temp/{n}/x.pdf")
                self.assertEqual((p.returncode, p.stdout), (1, ""))
                self.assertIn("sent, but", p.stderr)
                self.assertIn(f"check /Temp/{n}/x.pdf before any new try", p.stderr)
                self.assertIn(f"may have been created: /Temp/{n}", p.stderr)

    def test_put_not_confirmed_by_dropbox(self):
        for state in ("lost", "corrupt"):
            with self.subTest(state):
                setattr(self.rclone, state, True)
                p = self.run_dropbox("put", "new.pdf", f"/Temp/{state}/x.pdf")
                self.assertEqual((p.returncode, p.stdout), (1, ""))
                self.assertIn(f"may have been created: /Temp/{state}", p.stderr)
                self.assertIn("check", p.stderr)
                setattr(self.rclone, state, False)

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
        self.ok("ls", "/Temp")
        self.ok("cat", "/Documents/Inbox/a.pdf")
        self.ok("get", "/Documents/Inbox/a.pdf", ".")
        self.ok("put", "new.pdf", "/Temp/x.pdf")
        for c in self.calls():
            self.assertEqual(c["args"][c["args"].index("--config") + 1], "")
            self.assertEqual(c["args"][c["args"].index("--retries") + 1], "1")
            self.assertFalse(any(self.cs in x or self.rt in x for x in c["args"]))
            self.assertGreater(c["timeout"], 0)
            self.assertFalse(any(str(self.ws) in x for x in c["args"]))  # no local path that rclone would open later
            self.assertEqual(set(c["env"]), {"PATH", "HOME", *(f"RCLONE_CONFIG_DBX_{k}" for k in ("TYPE", "CLIENT_ID", "CLIENT_SECRET", "TOKEN"))})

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
                self.rclone.error = f"{error} {self.cs} {self.rt}"
                before = len(self.calls())
                err = self.refused("ls", "/Temp", why="operator", code=4)
                self.assertEqual(len(self.calls()), before + 1)
                self.assertNotIn(self.cs, err)
                self.assertNotIn(self.rt, err)
        self.assertIn("permission", err)
        self.rclone.error = f"dial tcp: connection refused {self.cs}"
        self.assertNotIn(self.cs, self.refused("ls", "/Temp", why="connection refused"))

    def test_the_example_secret_hides_no_word_of_an_error(self):
        example = (RELAY / "local/secrets.map.example").read_text()
        access = re.search(r'dropbox_remote.*access_token:"([^"]+)"', example)[1]
        self.assertNotRegex(access, "^[a-z]+$")  # log-action masks it everywhere
        for value in (access, "expired", "at"):
            with self.subTest(value):
                self.secret(token=json.dumps({"access_token": value, "refresh_token": self.rt}))
                self.rclone.error = "expired_access_token/"
                self.refused("ls", "/Temp", why="operator", code=4)
        self.rclone.error = "HTTP 500 at path"
        self.refused("ls", "/Temp", why="HTTP 500 at path")


class Process(Base):
    """The script itself, with a real process in place of rclone."""

    STUB = f"""#!{sys.executable}
import json, os, sys
d, a = os.path.dirname(os.path.abspath(__file__)), sys.argv[1:]
with open(d + "/env", "a") as f: f.write(" ".join(os.environ) + "\\n")
if a[0] == "lsjson": print(open(d + "/list.json").read())
elif a[0] == "cat": sys.stdout.write("content")
else:
    with open(d + "/sent", "w") as f: f.write(open(a[-2]).read())
"""

    def setUp(self):
        super().setUp()
        (self.d / "rclone").write_text(self.STUB)
        (self.d / "rclone").chmod(0o755)
        try:
            subprocess.run([self.d / "rclone", "cat"], capture_output=True, check=True)
        except PermissionError:
            self.skipTest("the temporary folder forbids execution: set TMPDIR to another one")
        src = (RELAY / "bin/dropbox").read_text()
        for line, value in (("REAL = ", self.d / "rclone"), ("SECRET = ", self.d / "secret"), ("WORKSPACE = ", self.ws)):
            old = next(x for x in src.splitlines() if x.startswith(line))
            src = src.replace(old, f'{line}"{value}"', 1)
        (self.d / "dropbox").write_text(src)

    def script(self, *args, found=()):
        (self.d / "list.json").write_text(json.dumps(found))
        return subprocess.run([sys.executable, "-I", str(self.d / "dropbox"), *args], capture_output=True, text=True, cwd=self.ws,
                              env=os.environ | {"RCLONE_CONFIG": "/x", "RCLONE_DROPBOX_SHARED_FOLDERS": "true", "GH_TOKEN": "t"})  # fmt: skip

    def test_script(self):
        a = [file("a.pdf")]
        p = self.script("cat", "/Temp/a.pdf", found=a)
        self.assertEqual((p.returncode, p.stdout), (0, "content"), p.stderr)
        p = self.script("get", "/Temp/a.pdf", "b.pdf", found=a)
        self.assertEqual((p.returncode, (self.ws / "b.pdf").read_text()), (0, "content"), p.stderr)
        p = self.script("put", "new.pdf", "/Temp/x.pdf")  # the fixed listing never shows it
        self.assertEqual((p.returncode, (self.d / "sent").read_text()), (1, "new file"), p.stderr)
        self.assertEqual(self.script("delete", "/Temp/a.pdf").returncode, 2)
        for names in (self.d / "env").read_text().splitlines()[1:]:  # the first is setUp's own call
            self.assertEqual({k for k in names.split() if not k.startswith("RCLONE_CONFIG_DBX_")} - {"PATH", "HOME", "LC_CTYPE"}, set())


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
        decoded = self.reason("dropbox $'\\x70ut' a.pdf \"/Temp/two words.pdf\"")
        self.assertIn("dropbox put a.pdf '/Temp/two words.pdf'", decoded)
        two = self.reason("dropbox put a.pdf /Temp/a.pdf\ndropbox $'put' b.pdf /Temp/b.pdf")
        self.assertIn("/Temp/a.pdf", two)
        self.assertIn("/Temp/b.pdf", two)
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
