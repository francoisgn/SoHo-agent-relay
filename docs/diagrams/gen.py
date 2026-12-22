#!/usr/bin/env python3
"""Build the three relay diagrams as .excalidraw files (light + dark).

Usage: python3 gen.py OUTDIR
Writes overview, functional (an action's path) and architecture (what the
relay is made of), each as NAME.excalidraw and
NAME-dark.excalidraw. Layout as code: fixed coordinates, fixed seeds, so a
second run gives the same files.
"""

import json
import random
import sys

LIGHT = {"bg": "#ffffff", "ink": "#1e1e1e", "muted": "#6b737c", "claude": "#d97757", "stop": "#c92a2a"}
DARK = {"bg": "#0d1117", "ink": "#d0d7de", "muted": "#8b949e", "claude": "#d97757", "stop": "#ff8787"}
# light fill -> dark fill (same hue, low luminance)
FILLS = {
    "blue": ("#a5d8ff", "#1b3a57"),
    "green": ("#b2f2bb", "#1d4428"),
    "teal": ("#c3fae8", "#143f37"),
    "red": ("#ffc9c9", "#562525"),
    "violet": ("#d0bfff", "#35275c"),
    "yellow": ("#ffec99", "#4a3f12"),
    "claude": ("#f9d9cb", "#5c2f1f"),
    "gray": ("#e9ecef", "#262c33"),
    "none": ("transparent", "transparent"),
}
EXCALIFONT = 5
CHAR_W = 0.5  # average glyph width / font size, enough to size free text


class Scene:
    def __init__(self, dark):
        self.dark = dark
        self.pal = DARK if dark else LIGHT
        self.els = []
        self.n = 0
        self.rnd = random.Random(42)

    def _base(self, kind, x, y, w, h, **kw):
        self.n += 1
        el = {
            "id": f"{kind[:2]}{self.n}",
            "type": kind,
            "x": x,
            "y": y,
            "width": w,
            "height": h,
            "angle": 0,
            "strokeColor": self.pal["ink"],
            "backgroundColor": "transparent",
            "fillStyle": "solid",
            "strokeWidth": 2,
            "strokeStyle": "solid",
            "roughness": 1,
            "opacity": 100,
            "groupIds": [],
            "frameId": None,
            "roundness": None,
            "seed": self.rnd.randint(1, 2**31 - 1),
            "version": 1,
            "versionNonce": self.rnd.randint(1, 2**31 - 1),
            "isDeleted": False,
            "boundElements": [],
            "updated": 1,
            "link": None,
            "locked": False,
        }
        el.update(kw)
        self.els.append(el)
        return el

    def text(self, x, y, s, size=20, align="left", w=None, color=None, container=None, valign="top"):
        lines = s.split("\n")
        h = len(lines) * size * 1.25
        if w is None:
            w = max(len(line) for line in lines) * size * CHAR_W
        return self._base(
            "text",
            x,
            y,
            w,
            h,
            text=s,
            originalText=s,
            fontSize=size,
            fontFamily=EXCALIFONT,
            textAlign=align,
            verticalAlign=valign,
            containerId=container,
            lineHeight=1.25,
            autoResize=True,
            strokeColor=self.pal.get(color, color) or self.pal["ink"],
        )

    def note(self, x, y, s, size=18, color="muted"):
        return self.text(x, y, s, size=size, color=color)

    def box(self, x, y, w, h, label="", fill="gray", size=20, dashed=False, ellipse=False, stroke=None, width=2):
        el = self._base(
            "ellipse" if ellipse else "rectangle",
            x,
            y,
            w,
            h,
            backgroundColor=FILLS[fill][1 if self.dark else 0],
            strokeStyle="dashed" if dashed else "solid",
            strokeWidth=width,
            strokeColor=self.pal.get(stroke, stroke) or self.pal["ink"],
            roundness=None if ellipse else {"type": 3},
        )
        if label:
            th = (label.count("\n") + 1) * size * 1.25
            t = self.text(
                x + 6, y + (h - th) / 2, label, size=size, align="center", w=w - 12, container=el["id"], valign="middle"
            )
            el["boundElements"].append({"type": "text", "id": t["id"]})
        return el

    def frame(self, x, y, w, h, title, size=22, stroke="muted", width=2):
        el = self.box(x, y, w, h, fill="none", dashed=True, stroke=stroke, width=width)
        self.text(x + 14, y + 10, title, size=size, color=stroke)
        return el

    def arrow(self, pts, both=False, dashed=False, start=None, end=None, color=None):
        x0, y0 = pts[0]
        rel = [[px - x0, py - y0] for px, py in pts]
        xs = [p[0] for p in rel]
        ys = [p[1] for p in rel]
        el = self._base(
            "arrow",
            x0,
            y0,
            max(xs) - min(xs),
            max(ys) - min(ys),
            points=rel,
            lastCommittedPoint=None,
            startArrowhead="arrow" if both else None,
            endArrowhead="arrow",
            elbowed=False,
            strokeStyle="dashed" if dashed else "solid",
            strokeColor=self.pal.get(color, color) or self.pal["ink"],
            roundness={"type": 2} if len(pts) == 2 else None,
            startBinding=None,
            endBinding=None,
        )
        for key, tgt in (("startBinding", start), ("endBinding", end)):
            if tgt is not None:
                el[key] = {"elementId": tgt["id"], "focus": 0, "gap": 4}
                tgt["boundElements"].append({"type": "arrow", "id": el["id"]})
        return el

    def doc(self):
        return {
            "type": "excalidraw",
            "version": 2,
            "source": "https://excalidraw.com",
            "elements": self.els,
            "appState": {"viewBackgroundColor": self.pal["bg"], "gridSize": None},
            "files": {},
        }


def architecture(dark):
    """Who talks to whom: phone, Anthropic, the container on the NAS, what it reaches."""
    s = Scene(dark)
    s.text(40, 20, "Who talks to whom", size=30)

    s.frame(40, 80, 330, 220, "You (phone)")
    app = s.box(60, 130, 290, 64, "Claude app", fill="blue")
    tg = s.box(60, 216, 290, 64, "Telegram (option)", fill="gray", dashed=True)
    s.frame(550, 80, 350, 134, "Anthropic")
    ses = s.box(570, 130, 310, 64, "claude.ai session", fill="violet")

    s.note(960, 86, "solid: wired\ndashed: optional or planned")
    s.note(960, 150, "limits sit outside the model:\ncontainer, policy, hooks", color="claude")

    s.frame(40, 340, 860, 560, "NAS (Docker host)")
    cont = s.frame(60, 392, 820, 418, "claude-relay container", stroke="claude", width=4)
    s.box(80, 444, 330, 84, "Claude Code (pinned)\nin tmux, kept alive", fill="claude")
    s.box(80, 546, 330, 84, "tools: gh, git, ssh, curl,\nunifi, relay-acme", fill="gray")
    s.box(440, 444, 420, 84, "managed policy (read-only)\nauto mode + deny / ask / allow", fill="yellow")
    s.box(440, 546, 420, 84, "hooks: guard-bash, guard-git\nlog-action → actions.jsonl", fill="red")
    s.note(80, 644, "its own volumes, nothing else from the host:")
    volumes = ("home\nlogin, memory", "workspace\nread-write", "logs\naudit trail", "secrets\nread-only")
    for i, lab in enumerate(volumes):
        s.box(80 + i * 198, 674, 186, 70, lab, fill="teal", size=18)
    s.note(80, 762, "non-root · cap_drop ALL · no-new-privileges · read-only rootfs · memory cap")
    s.box(60, 828, 520, 54, "not mounted: Docker socket, host data shares", fill="none", dashed=True, stroke="stop")
    s.text(600, 842, "no privileged mode", size=18, color="stop")

    s.arrow([(350, 162), (570, 162)], both=True, start=app, end=ses)
    s.text(386, 124, "Remote Control", size=20)
    s.arrow([(350, 248), (460, 248), (460, 392)], both=True, dashed=True, start=tg, end=cont)
    s.text(474, 262, "Channels\nplugin", size=18)
    s.arrow([(725, 194), (725, 392)], both=True, start=ses, end=cont)
    s.text(740, 250, "outbound connection,\nno published port", size=20)

    s.frame(960, 340, 330, 560, "Reached with\nits own credentials")
    targets = (
        ("NAS host over SSH\nas docker-host", False),
        ("UniFi Network API\nbin/unifi, writes ask first", False),
        ("GitHub with gh\nbranches + PRs only", False),
        ("NAS certificate\nrelay-acme: ACME → DSM", False),
        ("planned: DSM API,\nHue bridge", True),
    )
    for i, (lab, planned) in enumerate(targets):
        y = 426 + i * 94
        t = s.box(980, y, 290, 76, lab, fill="gray" if planned else "green", size=18, dashed=planned)
        if not planned:
            s.arrow([(880, y + 38), (980, y + 38)], start=cont, end=t)
    return s.doc()


def flow(dark):
    """The path of one action through the guardrails."""
    s = Scene(dark)
    s.text(40, 20, "claude-relay: how one action reaches the host", size=30)
    c1, c2, c3, c4, w = 40, 370, 700, 1040, 270

    phone = s.box(c1, 100, w, 100, "Phone\nrequest in the Claude app", fill="blue", ellipse=True, size=18)
    cc = s.box(c2, 100, w, 100, "Claude Code\nproposes a tool call", fill="claude")
    hooks = s.box(c3, 100, w, 100, "PreToolUse hooks (Bash)\nguard-bash · guard-git", fill="red")
    stop = s.box(c4, 100, 250, 100, "Refused\nnothing runs", fill="red", stroke="stop", width=4)
    rules = s.box(c3, 300, w, 100, "Managed settings\ndeny › ask › allow", fill="yellow")
    ask = s.box(c2, 300, w, 100, "Approval prompt\non the phone", fill="blue")
    auto = s.box(c3, 500, w, 100, "Auto mode\nClaude Code's classifier", fill="violet")
    run = s.box(c2, 500, w, 100, "The tool runs\nin the container", fill="green")
    log = s.box(c1, 500, w, 100, "PostToolUse hook\nlog-action", fill="red")
    jsonl = s.box(c1, 680, w, 80, "logs/actions.jsonl\nsecrets masked", fill="teal")

    s.arrow([(c1 + w, 150), (c2, 150)], start=phone, end=cc)
    s.arrow([(c2 + w, 150), (c3, 150)], start=cc, end=hooks)
    s.arrow([(c3 + w, 150), (c4, 150)], start=hooks, end=stop, color="stop")
    s.text(c3 + w + 6, 108, "refuse", size=18, color="stop")
    s.arrow([(835, 200), (835, 300)], start=hooks, end=rules)
    s.text(848, 236, "pass", size=18)
    s.arrow([(c3 + w, 350), (1120, 350), (1120, 200)], start=rules, end=stop, color="stop")
    s.text(1000, 314, "deny", size=18, color="stop")
    s.arrow([(c3, 350), (c2 + w, 350)], start=rules, end=ask)
    s.text(c2 + w + 12, 314, "ask", size=18)
    s.arrow([(c2, 350), (175, 350), (175, 200)], both=True, start=ask, end=phone)
    s.text(190, 314, "yes / no", size=18)
    s.arrow([(835, 400), (835, 500)], start=rules, end=auto)
    s.text(848, 436, "no rule matches", size=18)
    s.arrow([(c3 + w, 550), (1220, 550), (1220, 200)], start=auto, end=stop, color="stop")
    s.text(1000, 514, "blocked", size=18, color="stop")
    s.arrow([(505, 400), (505, 500)], start=ask, end=run)
    s.text(518, 436, "yes", size=18)
    s.arrow([(c3 + 20, 400), (c2 + w - 20, 500)], start=rules, end=run)
    s.text(c2 + w + 52, 452, "allow", size=18)
    s.arrow([(c3, 550), (c2 + w, 550)], start=auto, end=run)
    s.text(c2 + w + 20, 518, "ok", size=18)
    s.arrow([(c2, 550), (c1 + w, 550)], start=run, end=log)
    s.arrow([(175, 600), (175, 680)], start=log, end=jsonl)

    s.note(
        c2,
        668,
        "Every stop is outside the model: rules and hooks are mounted\nread-only, and the audit log stays on the host.",
    )
    s.note(c2, 724, "A hook can be fooled: the container is the real perimeter.", color="claude")
    return s.doc()


def composition(dark):
    """What the relay is made of and where each piece comes from."""
    s = Scene(dark)
    s.text(40, 20, "claude-relay: what it is made of, and where each piece lives", size=30)

    repo = s.frame(40, 80, 390, 720, "Public repo: claude-relay/")
    dockerfile = "Dockerfile\nbase image pinned by digest,\nClaude Code pinned, tools"
    s.box(60, 132, 350, 106, dockerfile, fill="blue", size=18)
    s.box(
        60,
        254,
        350,
        130,
        "bin/  (copied into the image)\nrelay-entrypoint · relay-loop\nrelay-healthcheck\nunifi · relay-acme",
        fill="blue",
        size=18,
    )
    s.box(
        60,
        400,
        350,
        106,
        "policy/  (mounted read-only)\nmanaged-settings.json\nhooks/ · base CLAUDE.md",
        fill="yellow",
        size=18,
    )
    s.box(60, 522, 350, 84, "docker-compose.yml\nhardening, volumes, no port", fill="gray", size=18)
    s.box(
        60,
        622,
        350,
        106,
        "scripts/  (run on the Mac)\ndeploy.sh · set-secret.sh\nset-token.sh · grant-host-ssh.sh\ngrant-host-root.sh",
        fill="green",
        size=18,
    )
    s.note(60, 744, "plus *.example templates\nfor everything gitignored")

    s.frame(480, 80, 340, 720, "Operator's Mac")
    dep = s.box(500, 132, 300, 84, "scripts/deploy.sh\ntar over SSH", fill="green", size=18)
    loc = s.box(
        500,
        284,
        300,
        156,
        "gitignored: local/ and .env\nCLAUDE.md (your context)\nmanaged-settings.d/*.json\n"
        "secrets.map (names only)\n.env (machine values)",
        fill="gray",
        dashed=True,
        size=18,
    )
    sec = s.box(500, 540, 300, 84, "scripts/set-secret.sh\npiped over SSH, never printed", fill="green", size=18)
    key = s.box(500, 692, 300, 84, "macOS Keychain\ntokens, passwords", fill="violet", size=18)

    s.frame(870, 80, 420, 720, "NAS: relay data directory")
    app = s.box(890, 132, 380, 84, "app/  deployed copy\n(repo files + local/ + .env)", fill="gray", size=18)
    img = s.box(890, 264, 380, 84, "image claude-relay:local\nbuilt on the host, no registry", fill="blue", size=18)
    cont = s.box(
        890,
        396,
        380,
        110,
        "claude-relay container\nClaude Code in tmux\npolicy + local mounted read-only",
        fill="claude",
        stroke="claude",
        width=4,
        size=18,
    )
    secrets = s.box(890, 580, 182, 84, "secrets/\n600 files", fill="teal", size=18)
    work = s.box(1088, 580, 182, 84, "workspace/\nread-write", fill="teal", size=18)
    s.box(890, 688, 182, 84, "home/\nlogin, memory", fill="teal", size=18)
    s.box(1088, 688, 182, 84, "logs/\nactions.jsonl", fill="teal", size=18)
    s.note(1088, 778, "volumes, never in git", size=16)

    s.arrow([(430, 174), (500, 174)], start=repo, end=dep)
    s.arrow([(650, 284), (650, 216)], start=loc, end=dep)
    s.arrow([(800, 174), (890, 174)], start=dep, end=app)
    s.arrow([(1080, 216), (1080, 264)], start=app, end=img)
    s.text(1094, 228, "docker build", size=18)
    s.arrow([(1080, 348), (1080, 396)], start=img, end=cont)
    s.arrow([(1180, 506), (1180, 580)], both=True, start=cont, end=work)
    s.text(1194, 530, "mounts", size=18)
    s.arrow([(650, 440), (650, 540)], start=loc, end=sec)
    s.text(664, 476, "secrets.map", size=18)
    s.arrow([(650, 692), (650, 624)], start=key, end=sec)
    s.arrow([(800, 590), (890, 618)], start=sec, end=secrets)
    s.arrow([(980, 580), (980, 506)], start=secrets, end=cont)
    s.text(994, 530, "env vars", size=18)

    # Le repo privé de l'opérateur : ce qui est propre à une installation, jamais dans le repo public.
    s.frame(40, 840, 1250, 180, "Private companion repo")
    s.note(475, 852, "the operator's own, not public")
    s.note(760, 852, "names and pointers only: never a secret value", color="stop")
    linked = s.box(
        60,
        896,
        560,
        100,
        "operator context · secrets table (names only)\ninstallation-specific guard cases\n"
        "→ linked into local/ and tests/guard-cases.local",
        fill="violet",
        size=18,
    )
    cloned = s.box(
        680,
        896,
        560,
        100,
        "knowledge · inventory · procedures\nscheduled jobs run on the host\n"
        "→ cloned into workspace/, changed by PR only",
        fill="violet",
        size=18,
    )
    s.arrow([(455, 896), (455, 362), (500, 362)], start=linked, end=loc)
    s.arrow([(1220, 896), (1220, 820), (1280, 820), (1280, 622), (1270, 622)], start=cloned, end=work)
    return s.doc()


def main():
    out = sys.argv[1]
    for name, fn in (("overview", architecture), ("functional", flow), ("architecture", composition)):
        for dark, suffix in ((False, ""), (True, "-dark")):
            with open(f"{out}/{name}{suffix}.excalidraw", "w") as f:
                json.dump(fn(dark), f, indent=1)
                f.write("\n")


if __name__ == "__main__":
    main()
