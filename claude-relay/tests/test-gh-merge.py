#!/usr/bin/env python3
"""bin/relay-gh-merge (#60): the only merge the relay can make. A stub stands for the real gh: it answers the pull
request's state and files, and records a merge. Every refusal must leave no merge behind."""

import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELAY = Path(__file__).resolve().parent.parent
SHA = "a" * 40
STUB = f"""#!{sys.executable}
import json, os, sys
d = os.path.dirname(os.path.abspath(__file__))
a = sys.argv[1:]
with open(d + "/calls", "a") as f: f.write(json.dumps(a) + "\\n")
with open(d + "/env", "w") as f: json.dump({{k: v for k, v in os.environ.items() if k.startswith("GH_")}}, f)
if "graphql" in a:
    later = d + "/later.json"
    name = "later.json" if os.path.exists(later) and os.path.exists(d + "/seen") else "pr.json"
    open(d + "/seen", "w").close()
elif "PUT" in a:
    print('{{"merged": true, "sha": "' + "b" * 40 + '"}}'); sys.exit(0)
elif "/files" in " ".join(a) and "--paginate" in a: name = "files.json"
else: sys.exit("unexpected call: " + " ".join(a))
if not os.path.exists(d + "/" + name): sys.exit("HTTP 502")
sys.stdout.write(open(d + "/" + name).read())
"""


def run(name, conclusion="SUCCESS", required=False, status="COMPLETED"):
    return {"__typename": "CheckRun", "name": name, "status": status, "conclusion": conclusion, "isRequired": required}


def ctx(name, state="SUCCESS", required=False):
    return {"__typename": "StatusContext", "context": name, "state": state, "isRequired": required}


class Merge(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)
        (self.d / "real-gh").write_text(STUB)
        (self.d / "real-gh").chmod(0o755)
        src = (RELAY / "bin/relay-gh-merge").read_text()
        for line, value in (("REAL = ", self.d / "real-gh"), ("RULES = ", RELAY / "policy/merge-rules")):
            old = next(x for x in src.splitlines() if x.startswith(line))
            src = src.replace(old, f'{line}"{value}"')
        (self.d / "merge").write_text(src)
        self.checks([run("pre-commit", required=True), run("secrets", required=True)])

    def checks(self, contexts, **pr):
        self.pr = {
            "state": "OPEN", "isDraft": False, "isCrossRepository": False, "author": {"login": "me"},
            "baseRefName": "main", "headRefOid": SHA, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN",
            "reviewDecision": None, "latestOpinionatedReviews": {"totalCount": 1, "nodes": [{"state": "APPROVED"}]},
            "changedFiles": 1, "reviewThreads": {"totalCount": 1, "nodes": [{"isResolved": True}]},
            "commits": {"nodes": [{"commit": {"oid": SHA, "statusCheckRollup": {
                "contexts": {"totalCount": len(contexts), "nodes": contexts}}}}]},
        }  # fmt: skip
        self.pr.update(pr)
        self.data = {"viewer": {"login": "me"}, "repository": {"defaultBranchRef": {"name": "main"}, "pullRequest": self.pr}}
        self.files(["README.md"])

    def files(self, names, previous=None):
        rows = [{"filename": n} for n in names]
        if previous:
            rows[0]["previous_filename"] = previous
        self.pr["changedFiles"] = len(rows)
        (self.d / "files.json").write_text(json.dumps([rows]))

    def merge(self, *args):
        (self.d / "calls").unlink(missing_ok=True)
        (self.d / "seen").unlink(missing_ok=True)
        (self.d / "pr.json").write_text(json.dumps({"data": self.data}))
        args = args or ("3", "-R", "me/repo", "--match-head-commit", SHA)
        p = subprocess.run([sys.executable, "-I", str(self.d / "merge"), *args], capture_output=True, text=True)
        calls = (self.d / "calls").read_text().splitlines() if (self.d / "calls").exists() else []
        self.put = [json.loads(c) for c in calls if '"PUT"' in c]
        return p

    def refused(self, why, *args):
        p = self.merge(*args)
        self.assertNotEqual(p.returncode, 0, p.stdout)
        self.assertEqual(self.put, [], "a refusal must not merge")
        self.assertIn(why, p.stderr)
        self.assertNotIn("Traceback", p.stderr)

    def test_clean_pr_is_merged_at_the_checked_head(self):
        p = self.merge()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.put, [["api", "-X", "PUT", "repos/me/repo/pulls/3/merge", "-f", f"sha={SHA}",
                                     "-f", "merge_method=squash"]])  # fmt: skip
        self.assertEqual(self.merge("3", "--merge", "--repo", "me/repo", "--match-head-commit", SHA).returncode, 0)
        self.assertIn("merge_method=merge", self.put[0])

    def test_only_one_form(self):
        ok = ["3", "-R", "me/repo", "--match-head-commit", SHA]
        for extra in ("--admin", "--auto", "--disable-auto", "--delete-branch", "-d", "--rebase", "-s", "4", "--squash=false"):
            with self.subTest(extra=extra):
                self.refused("usage", *ok, extra)
        for bad in (["3", "-R", "me/repo"], ["-R", "me/repo", "--match-head-commit", SHA], ok[:4] + [SHA[:7]],
                    ["my-branch", *ok[1:]], ["3", "-R", "me/repo/../x", *ok[3:]], ["3", "-R", "ghe.example/me/repo", *ok[3:]],
                    ["3", "-R", "me/..", *ok[3:]], [*ok, "-R", "me/other"], [*ok, "--squash", "--merge"]):  # fmt: skip
            with self.subTest(bad=bad):
                self.refused("usage", *bad)

    def test_state_of_the_pull_request(self):
        for key, value in (
            ("state", "MERGED"), ("state", "CLOSED"), ("isDraft", True), ("isCrossRepository", True), ("author", None),
            ("author", {"login": "dependabot"}), ("baseRefName", "beta"), ("headRefOid", "c" * 40),
            ("mergeable", "CONFLICTING"), ("mergeable", "UNKNOWN"), ("reviewDecision", "CHANGES_REQUESTED"),
            ("reviewDecision", "REVIEW_REQUIRED"), *(("mergeStateStatus", s) for s in
             ("BEHIND", "BLOCKED", "DIRTY", "DRAFT", "HAS_HOOKS", "UNKNOWN", "UNSTABLE", None)),
        ):  # fmt: skip
            with self.subTest(key=key, value=value):
                saved = copy.deepcopy(self.pr[key])
                self.pr[key] = value
                self.refused("refused")
                self.pr[key] = saved

    def test_a_requested_change_blocks_even_when_no_review_is_required(self):
        self.pr["latestOpinionatedReviews"] = {"totalCount": 1, "nodes": [{"state": "CHANGES_REQUESTED"}]}
        self.refused("review")
        self.pr["latestOpinionatedReviews"] = {"totalCount": 101, "nodes": [{"state": "APPROVED"}] * 100}
        self.refused("review")

    def test_read_again_just_before_the_merge(self):
        later = copy.deepcopy(self.data)
        for key, value in (("baseRefName", "beta"), ("isDraft", True), ("changedFiles", 2),
                           ("reviewThreads", {"totalCount": 1, "nodes": [{"isResolved": False}]})):  # fmt: skip
            with self.subTest(key=key):
                changed = copy.deepcopy(later)
                changed["repository"]["pullRequest"][key] = value
                (self.d / "later.json").write_text(json.dumps({"data": changed}))
                self.refused("refused")

    def test_environment_given_to_gh(self):
        os.environ |= {"GH_TOKEN": "t", "GH_HOST": "ghe.example", "GH_FORCE_TTY": "1", "GH_CONFIG_DIR": "/tmp/x"}
        try:
            self.assertEqual(self.merge().returncode, 0)
        finally:
            for k in ("GH_TOKEN", "GH_HOST", "GH_FORCE_TTY", "GH_CONFIG_DIR"):
                del os.environ[k]
        env = json.loads((self.d / "env").read_text())
        self.assertEqual(env, {"GH_TOKEN": "t", "GH_CONFIG_DIR": "/usr/local/lib/gh-config"})

    def test_conversations(self):
        self.pr["reviewThreads"] = {"totalCount": 2, "nodes": [{"isResolved": True}, {"isResolved": False}]}
        self.refused("conversation")
        self.pr["reviewThreads"] = {"totalCount": 101, "nodes": [{"isResolved": True}] * 100}
        self.refused("conversation")

    def test_checks(self):
        good = [run("pre-commit", required=True), run("secrets", required=True)]
        for bad in (run("x", "FAILURE"), run("x", "CANCELLED"), run("x", "TIMED_OUT"), run("x", "ACTION_REQUIRED"),
                    run("x", None, status="IN_PROGRESS"), run("x", None, status="QUEUED"), run("x", "STALE"),
                    ctx("merge-gate", "PENDING"), ctx("merge-gate", "FAILURE"), ctx("merge-gate", "EXPECTED"),
                    {"__typename": "Other", "context": "x", "state": "SUCCESS", "isRequired": False}):  # fmt: skip
            with self.subTest(bad=bad):
                self.checks([*good, bad])
                self.refused("check")
        self.checks([*good, run("x", "NEUTRAL"), run("y", "SKIPPED"), ctx("merge-gate")])
        self.assertEqual(self.merge().returncode, 0)
        self.checks([run("pre-commit", "SKIPPED", required=True)])
        self.refused("check")
        self.pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["totalCount"] = 101
        self.refused("check")
        self.checks(good)
        self.pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["totalCount"] = 3
        self.refused("too many checks")
        self.checks(good)
        self.pr["commits"]["nodes"][0]["commit"]["oid"] = "d" * 40
        self.refused("head")

    def test_repository_without_required_checks(self):
        self.checks([run("pre-commit"), run("secrets")])
        self.assertEqual(self.merge().returncode, 0)
        for some in ([], [run("CodeQL")], [run("pre-commit")], [run("pre-commit"), run("secrets", "SKIPPED")],
                     [run("pre-commit"), run("pre-commit", "SKIPPED"), run("secrets")],
                     [ctx("pre-commit"), ctx("secrets")]):  # fmt: skip
            with self.subTest(some=some):
                self.checks(some)
                self.refused("check")
        self.checks([])
        self.pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"] = None
        self.refused("check")

    def test_guardrails_and_agent_instructions(self):
        for name in ("claude-relay/policy/CLAUDE.md", "claude-relay/bin/gh", "claude-relay/Dockerfile", "Claude-Relay/x",
                     ".github/workflows/ci.yml", ".github/dependabot.yml", "CLAUDE.md", "sub/AGENTS.md", ".claude/settings.json",
                     "claude/hooks/x.sh", ".harness/config.json", ".pre-commit-config.yaml", ".gitleaks.toml",
                     "plugins/x/skills/y/SKILL.md", "plugins/x/hooks/hooks.json", ".mcp.json", "cron/bin/butler-cron", ".gitmodules",
                     "scripts/local-check.sh", "install.sh", ".claude", ".githooks/pre-push", ".claude-plugin/marketplace.json",
                     "docs/DECISIONS.md", "docs/ESSENTIALS.md", "procedures/x.md", "plugins/harness/agents/reviewer.md",
                     "templates/AGENTS.md.block", "agents/registry.yaml", "src/inbox_butler/guard.py"):  # fmt: skip
            with self.subTest(name=name):
                self.files([name])
                self.refused("another agent")
        self.files(["docs/old.md"], previous="claude-relay/policy/hooks/guard-bash.sh")
        self.refused("another agent")
        for name in ("docs/cron.md", "knowledge/claude.md.txt", "src/hook.py", "gmail/filters.json"):
            with self.subTest(name=name):
                self.files([name])
                self.assertEqual(self.merge().returncode, 0)

    def test_repositories_that_run_or_steer_other_machines_and_agents(self):
        for repo in ("me/dotfiles", "me/Dotfiles", "me/claude-skills", "me/belayline-agentic-harness"):
            with self.subTest(repo=repo):
                self.refused("another agent", "3", "-R", repo, "--match-head-commit", SHA)

    def test_submodule_moved(self):
        rows = [{"filename": "vendor/x", "patch": "@@ -1 +1 @@\n-Subproject commit aaa\n+Subproject commit bbb"}]
        (self.d / "files.json").write_text(json.dumps([rows]))
        self.refused("submodule")

    def test_file_list_incomplete(self):
        self.pr["changedFiles"] = 2
        self.refused("file")

    def test_github_unreachable_or_odd(self):
        self.merge()
        (self.d / "files.json").unlink()
        self.refused("refused")
        self.files(["README.md"])
        self.data["repository"] = None
        self.refused("refused")

    def test_github_does_not_merge(self):
        stub = self.d / "real-gh"
        stub.write_text(stub.read_text().replace('"merged": true', '"merged": false'))
        p = self.merge()
        self.assertEqual(p.returncode, 1)
        self.assertIn("not merged", p.stderr)

    def test_rules_missing(self):
        s = (self.d / "merge").read_text().replace(str(RELAY / "policy/merge-rules"), str(self.d / "none"))
        (self.d / "merge").write_text(s)
        self.refused("rules")
        (self.d / "none").write_text("# empty\n")
        self.refused("rules")


if __name__ == "__main__":
    os.environ.pop("PYTHONPATH", None)
    unittest.main()
