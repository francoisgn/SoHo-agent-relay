#!/usr/bin/env python3
"""Called by guard-bash.sh when a command may run bin/drive or bin/dropbox: reads the command as the shell would, and decides
on the subcommand. A call whose subcommand is exactly ls, cat or get says nothing, any other one asks, one that cannot be read
is refused. Input: the command. Output: one line per call, `ask<TAB>tool<TAB>the call, quotes decoded` or `deny<TAB>tool<TAB>`.

It follows quotes ($'…' included), continuations, comments, redirections, substitutions, heredocs, compound commands, words
that run another command (env, timeout, xargs, find -exec, an interpreter…) and strings given to a shell. It is not a shell:
a script file, a name kept in a variable without the tool's name in the text, or a copy of the tool are not seen (README)."""

import re
import shlex
import sys
from fnmatch import fnmatchcase

TOOLS = ("drive", "dropbox")
READS = ("ls", "cat", "get")
KEYWORDS = {"if", "then", "elif", "else", "do", "while", "until", "!", "{", "}", "time", "coproc", "fi", "done", "esac"}
# Commands that run none of their words: the tool's name there is a file name or prose.
INERT = set("""for select case function [ [[ : true false echo printf cd pushd ls cat tac grep egrep fgrep rg sed awk head tail wc
sort uniq cut tr diff cmp file stat du df tree mkdir rmdir touch rm cp mv ln install chmod chown tar zip unzip gzip zstd rsync scp
git gh jq less more test export unset local declare readonly typeset basename dirname realpath readlink which type hash man
whatis whereis tee curl wget kill pkill pgrep pidof ps date sleep read return exit shellcheck""".split())
OTHER_LANGUAGES = re.compile(r"^(python[0-9.]*|node|perl|ruby|php|sqlite3|psql|jsonnet)$")
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "e": "\x1b", "E": "\x1b"}
ESCAPE = re.compile(r"\\(?:x([0-9A-Fa-f]{1,2})|u([0-9A-Fa-f]{1,4})|U([0-9A-Fa-f]{1,8})|([0-7]{1,3})|c(.)|(.))", re.S)


def ansi(text):
    """The text of $'…'."""

    def one(m):
        if code := m[1] or m[2] or m[3]:
            return chr(min(int(code, 16), 0x10FFFF))
        if m[4]:
            return chr(int(m[4], 8) & 0xFF)
        return chr(ord(m[5]) & 0x1F) if m[5] else ESCAPES.get(m[6], m[6])

    return ESCAPE.sub(one, text)


class Word:
    def __init__(self):
        self.text, self.unread, self.glob, self.quoted = "", False, False, False

    @property
    def clear(self):
        braces = self.glob and re.search(r"\{.*(,|\.\.).*\}", self.text, re.S)
        return not self.unread and not braces and not (self.glob and re.search(r"[*?\[]", self.text))


class Command:
    """fed: its heredocs and here-strings. Its output goes to `next` in a pipe, to `outer` in a substitution; into: to >(…)."""

    def __init__(self, outer=None):
        self.words, self.fed, self.next, self.outer, self.into = [], [], None, outer, False

    @property
    def called(self):
        """Its words without keywords and assignments."""
        n = 0
        while n < len(self.words) and (self.words[n].text in KEYWORDS and not self.words[n].quoted
                                       or re.match(r"[A-Za-z_][A-Za-z0-9_]*\+?=", self.words[n].text)):  # fmt: skip
            n += 1
        return self.words[n:]

    @property
    def runs(self):
        """Whether it may run its words or its input. No word: a group, a loop, or a variable kept for later."""
        words = [w.text for w in self.called]
        name = words[0].split("/")[-1] if words else ""
        if name == "find":
            return any(re.match(r"-(exec|ok)", w) for w in words)
        return name not in INERT and words[:2] not in (["command", "-v"], ["command", "-V"])

    @property
    def executed(self):
        """Whether its output ends up run by another command."""
        return any(c and (c.runs or c.executed) for c in (self.next, self.outer)) or self.into


class Reader:
    """Collects the simple commands of a text, those of its substitutions included."""

    def __init__(self, text, commands, outer=None):
        self.s, self.i, self.commands, self.pending, self.outer, self.command = text, 0, commands, [], outer, None

    def read(self, end=None):
        s, command, word, into, depth = self.s, Command(self.outer), None, None, 0  # into: a redirection waiting for its word

        def close_word():
            nonlocal word, into
            if word is not None:
                if into == "<<<":
                    command.fed.append(word.text)
                elif into and into.startswith("<<"):
                    self.pending.append((command, word.text, into == "<<-", word.quoted))
                elif not into:
                    command.words.append(word)
                into = None
            word = None

        def close_command(piped=False):
            nonlocal command
            close_word()
            if command.words or command.fed or any(c is command for c, *_ in self.pending):
                self.commands.append(command)
            command.next = Command(self.outer) if piped else None
            self.command = command = command.next or Command(self.outer)

        self.command = command
        while self.i < len(s):
            c, two = s[self.i], s[self.i : self.i + 2]
            if two == "\\\n":
                self.i += 2
            elif c in " \t\r":
                close_word()
                self.i += 1
            elif c == "#" and word is None:
                while self.i < len(s) and s[self.i] != "\n":
                    self.i += 1
            elif c == end and depth == 0:
                break
            elif c in "<>" or two == "&>":
                if two in ("<(", ">("):
                    word = word or Word()
                    command.into |= c == ">"
                    self.nested(word)
                    continue
                if word is not None and word.text.isdigit():
                    word = None  # a descriptor: 2>
                close_word()
                into = re.compile(r"<<<|<<-|<<|&>>|&>|<>|>>|>\||[<>]&|[<>]").match(s, self.i)[0]
                self.i += len(into)
            elif c in "\n;&|()":
                self.i += 1
                depth += (c == "(") - (c == ")" and depth > 0)
                close_command(piped=c == "|" and two != "||")
                if c == "\n":
                    self.heredocs()
            else:
                word = word or Word()
                self.piece(word)
        close_command()
        self.heredocs()

    def piece(self, word):
        """One element of a word: a character, a quoted part, an expansion."""
        s, c = self.s, self.s[self.i]
        if c == "\\":
            word.text += s[self.i + 1 : self.i + 2]
            word.quoted = True
            self.i += 2
        elif c == "'" or s.startswith("$'", self.i):
            start = self.i + (1 if c == "'" else 2)
            stop = start
            while stop < len(s) and s[stop] != "'":
                stop += 2 if c == "$" and s[stop] == "\\" else 1
            word.unread |= stop >= len(s)  # never closed
            word.text += s[start:stop] if c == "'" else ansi(s[start:stop])
            word.quoted = True
            self.i = stop + 1
        elif c == '"' or s.startswith('$"', self.i):
            self.i += 1 if c == '"' else 2
            word.quoted = True
            while self.i < len(s) and s[self.i] != '"':
                if s[self.i] == "\\":
                    after = s[self.i + 1 : self.i + 2]
                    word.text += "" if after == "\n" else after if after in '$`"\\' else "\\" + after
                    self.i += 2
                elif s[self.i] in "$`":
                    self.expansion(word)
                else:
                    word.text += s[self.i]
                    self.i += 1
            word.unread |= self.i >= len(s)
            self.i += 1
        elif c in "$`":
            self.expansion(word)
        else:
            word.glob |= c in "*?[{"
            word.text += c
            self.i += 1

    def expansion(self, word):
        s, start = self.s, self.i
        if s[start] == "`":
            stop = start + 1
            while stop < len(s) and s[stop] != "`":
                stop += 2 if s[stop] == "\\" else 1
            Reader(re.sub(r"\\([$`\\])", r"\1", s[start + 1 : stop]), self.commands, self.command).read()
            self.i = stop + 1
        elif s.startswith("$(", start):
            self.nested(word)
        elif s.startswith("${", start):
            self.i += 2
            inside = Word()
            while self.i < len(s) and s[self.i] != "}":
                self.piece(inside)
            self.i += 1
        elif re.compile(r"\$[A-Za-z0-9_@*#?!$-]").match(s, start):
            self.i += 2
            while s[start + 1].isalpha() or s[start + 1] == "_":
                if self.i >= len(s) or not (s[self.i].isalnum() or s[self.i] == "_"):
                    break
                self.i += 1
        else:  # a plain dollar
            word.text += "$"
            self.i += 1
            return
        word.unread = True
        word.text += s[start : self.i]

    def nested(self, word):
        """$(…), <(…) or >(…): the commands inside are read too."""
        inside = Reader(self.s, self.commands, self.command)
        inside.i = self.i + 2
        inside.read(end=")")
        self.i = inside.i + 1
        word.unread = True

    def heredocs(self):
        for command, end, dash, quoted in self.pending:
            body = []
            while self.i < len(self.s):
                stop = self.s.find("\n", self.i)
                stop = len(self.s) if stop < 0 else stop
                line = self.s[self.i : stop]
                self.i = stop + 1
                if (line.lstrip("\t") if dash else line) == end:
                    break
                body.append(line)
            text = "\n".join(body)
            command.fed.append(text)
            if not quoted:  # its substitutions run, whoever reads it
                inside, holder = Reader(text, self.commands, command), Word()
                while inside.i < len(text):
                    if text[inside.i] in "$`":
                        inside.expansion(holder)
                    else:
                        inside.i += 2 if text[inside.i] == "\\" else 1
        self.pending = []


def tool(word, first):
    """The tool a word names: by any path as a command, by its name or a bin/ path elsewhere."""
    parts = word.text.split("/")
    if word.clear and parts[-1] in TOOLS and (first or len(parts) == 1 or parts[-2] in ("bin", ".")):
        return parts[-1]
    return None


def judge(name, rest, via, found):
    if not rest:
        if via in ("xargs", "parallel"):
            found.append(("deny", name, ""))
    elif not rest[0].clear:
        found.append(("deny", name, ""))
    elif rest[0].text not in READS:
        hidden = any(w.unread or "{}" in w.text for w in rest) or via in ("xargs", "parallel")
        # Dropbox creates missing folders: the operator must see the whole path (guard-bash)
        found.append(("deny" if hidden and name == "dropbox" else "ask", name, " ".join([name, *(shlex.quote(w.text) for w in rest)])))


def decide(text, found, depth=0):
    if depth > 5:
        return
    commands = []
    Reader(text, commands).read()
    mentioned = [t for t in TOOLS if re.search(rf"(^|[^A-Za-z0-9_-]){t}([^A-Za-z0-9_-]|$)", re.sub(r"[\"'\\]", "", text))]
    for command in commands:
        words = command.called
        name = words[0].text.split("/")[-1] if words else ""
        if words and tool(words[0], True):
            judge(name, words[1:], "", found)
            continue
        if words and not words[0].clear:
            inside = [t for t in TOOLS if t in words[0].text]
            if words[0].glob:  # {tool,put,…} or a pattern that matches the tool
                inside = inside or [t for t in TOOLS if fnmatchcase(t, name)]
            if inside and words[0].glob:
                found.append(("deny", inside[0], ""))
            elif mentioned and len(words) > 1 and (words[1].text == "put" or words[1].unread):
                found.append(("ask", mentioned[0], " ".join(w.text for w in words)))
        if name == "alias":
            for w in words[1:]:
                if w.text.split("=")[-1].split("/")[-1].split(" ")[0] in TOOLS:
                    found.append(("ask", w.text.split("=")[-1].split("/")[-1].split(" ")[0], "alias " + w.text))
            continue
        if command.runs:
            for n, w in enumerate(words[1:], 2):
                if named := tool(w, False):
                    judge(named, words[n:], name, found)
                    break
                if re.search(r"\s", w.text) and not OTHER_LANGUAGES.match(name):
                    decide(w.text, found, depth + 1)
        if command.executed or (command.runs and not OTHER_LANGUAGES.match(name)):
            for text_read in command.fed:
                decide(text_read, found, depth + 1)
        if command.executed and name in ("echo", "printf"):
            decide(" ".join(w.text for w in words[1:]), found, depth + 1)


def main():
    text = sys.stdin.read()
    found = []
    decide(text, found)
    for verdict, name, call in dict.fromkeys(found):
        print(verdict, name, "".join(c if c.isprintable() else "?" for c in call), sep="\t")


if __name__ == "__main__":
    main()
