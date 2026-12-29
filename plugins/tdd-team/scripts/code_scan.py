#!/usr/bin/env python3
"""code_scan.py: reads Swift, Dart and TypeScript/JavaScript source for `complexity` and `test-audit`.

A tokenizer and a block tracker, not a compiler: it needs no build and no extra tool, and takes seconds on a whole
project. What it cannot follow it says (ScanError), so a file is never passed over in silence.

Cyclomatic complexity of a function = 1 + one for each if, guard, for, while, case (default is free), catch, ternary,
&& and ||. A switch that only looks a value up (every case one short statement, no decision inside) counts once however
many cases it has: splitting it would make it no simpler. A named function inside another counts on its own; an unnamed closure counts in the function around it.
"""
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
from xml.etree import ElementTree

EXT = {"swift": "swift", "dart": "dart"}
EXT.update({e: "ts" for e in ("ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs")})
IDENT = re.compile(r"[^\W\d]\w*|\$\w*|@\w+", re.UNICODE)
NUMBER = re.compile(r"\d[\w.]*")
OPS = ("...", "..<", "===", "!==", "=>", "->", "??", "?.", "&&", "||", "==", "!=", "<=", ">=")
CONTROL = {"if", "for", "while", "switch", "catch", "guard", "do", "else", "try", "repeat", "return", "defer", "finally", "await", "with"}
TYPES = {
    "swift": {"class", "struct", "enum", "protocol", "extension", "actor"},
    "dart": {"class", "mixin", "extension", "enum"},
    "ts": {"class", "interface", "enum", "namespace", "module"},
}
ALL_TYPES = TYPES["swift"] | TYPES["dart"] | TYPES["ts"]
SWIFT_DECL = TYPES["swift"] | {"func", "init", "deinit", "subscript", "var", "let"}


class ScanError(Exception):
    pass


def lang_of(path):
    return EXT.get(path.rsplit(".", 1)[-1].lower())


class Tok:
    __slots__ = ("kind", "text", "line", "gap", "bol", "at")

    def __init__(self, kind, text, line, gap, bol):
        self.kind, self.text, self.line, self.gap, self.bol = kind, text, line, gap, bol


class Lexer:
    """Tokens without comments; a string is one token, followed by the code of its interpolations."""

    def __init__(self, src, lang):
        self.s, self.lang, self.toks = src, lang, []
        self.i, self.line = 0, 1

    def add(self, kind, text, gap, bol, line=None):
        self.toks.append(Tok(kind, text, line or self.line, gap, bol))

    def skip_to(self, j):
        self.line += self.s.count("\n", self.i, j)
        self.i = j

    def run(self, closer=None):
        """To the end, or to the bracket that closes an interpolation."""
        s, n, depth, gap, bol = self.s, len(self.s), 0, True, closer is None   # what an interpolation holds starts no line
        while self.i < n:
            c, i = s[self.i], self.i
            if c.isspace():
                bol = bol or c == "\n"
                gap = True
                self.skip_to(i + 1)
                continue
            if s.startswith("//", i) or (i == 0 and s.startswith("#!")):
                j = s.find("\n", i)
                self.skip_to(n if j < 0 else j)
                gap = True
                continue
            if s.startswith("/*", i):
                self.block_comment()
                gap = True
                continue
            if closer:
                if c == closer and depth == 0:
                    return
                if c in "({[":
                    depth += 1
                elif c in ")}]":
                    depth -= 1
            if not self.string(gap, bol) and not self.regex(gap, bol):
                self.plain(gap, bol)
            gap = bol = False
        if closer:
            raise ScanError("line %d: a string is not closed" % self.line)

    def block_comment(self):
        s, j, depth = self.s, self.i + 2, 1
        while depth:
            end = s.find("*/", j)
            if end < 0:
                raise ScanError("line %d: a comment is not closed" % self.line)
            start = s.find("/*", j) if self.lang != "ts" else -1   # Swift and Dart nest them
            if 0 <= start < end:
                depth, j = depth + 1, start + 2
            else:
                depth, j = depth - 1, end + 2
        self.skip_to(j)

    def string(self, gap, bol):
        s, i, lang = self.s, self.i, self.lang
        m = None
        if lang == "swift":
            m = re.compile(r'(#*)("""|")').match(s, i)
            hashes, quote = (m.group(1), m.group(2)) if m else ("", "")
            escape, opener, closer = "\\" + hashes, "\\" + hashes + "(", ")"
        elif lang == "dart":
            m = re.compile(r"(r?)('''|\"\"\"|'|\")").match(s, i)
            hashes, quote = "", m.group(2) if m else ""
            escape, opener, closer = ("\\", "${", "}") if m and not m.group(1) else (None, None, None)
        else:
            m = re.compile(r"()(['\"`])").match(s, i)
            hashes, quote = "", m.group(2) if m else ""
            escape, opener, closer = "\\", "${" if quote == "`" else None, "}"
        if not m:
            return False
        many = len(quote) == 3 or quote == "`"
        end, start_line, at = quote + hashes, self.line, len(self.toks)
        self.skip_to(m.end())
        text = []
        while True:
            if self.i >= len(s) or (not many and s[self.i] == "\n"):
                if lang == "ts" and quote != "`":   # an apostrophe in the text of a JSX element
                    del self.toks[at:]
                    self.i, self.line = i + 1, start_line
                    self.add("op", quote, gap, bol)
                    return True
                raise ScanError("line %d: a string is not closed" % start_line)
            if s.startswith(end, self.i):
                self.skip_to(self.i + len(end))
                break
            if opener and s.startswith(opener, self.i):
                self.skip_to(self.i + len(opener))
                self.run(closer)
                self.skip_to(self.i + 1)
            elif lang == "dart" and escape and (m := re.compile(r"\$([A-Za-z_]\w*)").match(s, self.i)):
                self.add("id", m.group(1), True, False)   # '$name' uses it as '${name}' does
                self.skip_to(m.end())
            elif escape and s.startswith(escape, self.i):
                self.skip_to(min(self.i + len(escape) + 1, len(s)))
            else:
                text.append(s[self.i])
                self.skip_to(self.i + 1)
        self.toks.insert(at, Tok("str", "".join(text), start_line, gap, bol))
        return True

    def regex(self, gap, bol):
        if self.s[self.i] != "/" or self.lang == "dart":
            return False
        p = self.toks[-1] if self.toks else None
        if p and (p.kind in ("num", "str") or p.text in (")", "]", "}", "<") or (p.kind == "id" and p.text not in CONTROL and p.text != "case")):
            return False
        m = re.compile(r"/(?![*/ ])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\[\n])+/[a-z]*").match(self.s, self.i)
        if not m:
            return False
        self.add("str", m.group(0), gap, bol)
        self.i = m.end()
        return True

    def plain(self, gap, bol):
        s, i = self.s, self.i
        if s[i] == "`" and self.lang == "swift":
            j = s.find("`", i + 1)
            if j > 0:
                self.add("name", s[i + 1:j], gap, bol)
                self.i = j + 1
                return
        for kind, rx in (("id", IDENT), ("num", NUMBER)):
            m = rx.match(s, i)
            if m:
                self.add(kind, m.group(0), gap, bol)
                self.i = m.end()
                return
        op = next((o for o in OPS if s.startswith(o, i)), s[i])
        self.add("op", op, gap, bol)
        self.i = i + len(op)


def tokens(src, lang):
    lx = Lexer(src, lang)
    lx.run()
    return lx.toks


class Fn:
    def __init__(self, name, line, start):
        self.name, self.line, self.start = name, line, start
        self.end, self.stop = line, start  # its last line and token
        self.score, self.body = 1, ""
        self.head, self.free = [], False   # its declaration, and whether it is outside every type
        self.owner, self.place = None, ""  # the type it is in, and the kind of block


class Type:
    def __init__(self, head, owner):
        k = next((i for i, t in enumerate(head) if t.kind == "id" and t.text in ALL_TYPES and not (i and head[i - 1].text == "import")), 0)   # not "import class Foundation.X"
        self.extends = head[k].text == "extension" and head[k + 1:k + 2] and head[k + 1].text != "type"
        rest = [t for t in head[k + 1:] if t.kind in ("id", "name") and t.text not in ALL_TYPES and t.text != "type"]
        self.name = rest[0].text if rest else ""
        self.line, self.head, self.owner = head[k].line, list(head), owner
        self.at = -1          # the token that opens it
        self.conforms = any(t.text in (":", "extends", "implements", "with", "on") for t in head[k:])


class Frame:
    """One open bracket. `head` is what its current statement holds so far, at this level only."""

    def __init__(self, kind, bracket, fn):
        self.kind, self.bracket, self.fn, self.type = kind, bracket, fn, None
        self.head, self.own, self.arrow = [], None, None
        self.cases = None      # a switch: how many cases it has added
        self.lookup = True     # and whether each only gives a value
        self.said = 0          # statements in the current case; -1 while its pattern is read


class Scanner:
    def __init__(self, src, lang):
        self.lang, self.toks, self.fns = lang, tokens(src, lang), []
        self.types = []
        self.stack = [Frame("top", "", None)]

    # --- what a "{" opens ---------------------------------------------------
    def name_before_call(self, head, last):
        """The name in front of a parameter list: `name (`, also `name<T> (`; the last one, or the first."""
        found = None
        for k, t in enumerate(head):
            if t.text != "(" or not k:
                continue
            j = k - 1
            if head[j].text == ">":
                depth = 0
                while j >= 0:
                    depth += {">": 1, "<": -1}.get(head[j].text, 0)
                    j -= 1
                    if depth == 0:
                        break
            if j < 0 or head[j].kind not in ("id", "name") or head[j].text in CONTROL or head[j].text.startswith("@"):
                continue
            found = (head[j], j)
            if not last:
                break
        return found

    def assigned_name(self, head):
        for k, t in enumerate(head):
            if t.text in ("=", ":") and k and head[k - 1].kind in ("id", "name"):
                return head[k - 1].text
        return "(closure)"

    def opens(self, frame):
        """(kind, name, first token) for a "{" after frame.head; kind is type, function, block or literal."""
        head = frame.head
        prev = head[-1] if head else None
        return getattr(self, "opens_" + self.lang)(frame, head, prev)

    def opens_swift(self, frame, head, prev):
        decl = None
        for k, t in enumerate(head):
            if t.kind == "id" and t.text in SWIFT_DECL and not (k and head[k - 1].text == "."):
                decl = k
        word = head[decl].text if decl is not None else ""
        if word in TYPES["swift"]:
            return "type", None, None
        if word == "func" or (word in ("init", "deinit", "subscript") and not frame.fn):
            named = word != "func" or decl + 1 >= len(head)
            return "function", word if named else head[decl + 1].text, head[decl]
        if frame.fn:
            return "block", None, None
        if word in ("var", "let") and decl + 1 < len(head):
            return "function", head[decl + 1].text, head[decl]
        return "function", "(closure)", prev

    def opens_dart(self, frame, head, prev):
        if any(t.text in TYPES["dart"] and t.kind == "id" for t in head[:4]) and not (prev and prev.text in ("=", ")")):
            return "type", None, None
        if not prev or prev.text in ("(", ",", "=", ":", "?", "[", "=>", "return", "const") or frame.bracket == "(" and prev.text != ")":
            return ("block" if frame.fn else "literal"), None, None
        call = self.name_before_call(head, last=False)
        if frame.fn:   # a local function: `type name(…) {`
            if call and frame.bracket == "{" and call[1] and head[call[1] - 1].kind == "id" and head[call[1] - 1].text not in CONTROL \
                    and prev.text in (")", "async", "*") and head[0].text not in CONTROL:
                return "function", call[0].text, head[0]
            return "block", None, None
        getter = next((k for k, t in enumerate(head) if t.text == "get" and k + 1 < len(head)), None)
        if getter is not None and not call:
            return "function", head[getter + 1].text, head[getter]
        if prev.text in (")", "async", "*") or call:
            name = call[0].text if call else self.assigned_name(head)
            return "function", name, head[0]
        return "literal", None, None

    def opens_ts(self, frame, head, prev):
        if not prev:
            return ("block" if frame.fn else "literal"), None, None
        texts = [t.text for t in head]
        if "function" in texts and "=>" not in texts:
            k = texts.index("function")
            k2 = k + 1 + (texts[k + 1:k + 2] == ["*"])
            named = k2 < len(head) and head[k2].kind == "id"
            if not named and frame.fn and frame.bracket != "{":
                return "block", None, None
            return "function", head[k2].text if named else self.assigned_name(head), head[0]
        if prev.text == "=>":
            name = self.assigned_name(head)
            if frame.fn and (name == "(closure)" or frame.bracket == "("):
                return "block", None, None
            return "function", name, head[0]
        if prev.text in ("=", ":", ",", "(", "[", "?", "&", "|", "<", "return", "default", "import", "export", "type"):
            return ("block" if frame.fn and frame.kind != "type" else "literal"), None, None
        if any(t.text in TYPES["ts"] and t.kind == "id" and not (k and head[k - 1].text == ".") for k, t in enumerate(head[:5])):
            return "type", None, None
        call = self.name_before_call(head, last=True)
        method = call and texts[0] not in CONTROL and "=" not in texts[call[1]:]
        if method and (frame.kind in ("type", "literal") or not frame.fn):
            return "function", call[0].text, head[0]
        return ("block" if frame.fn else "literal"), None, None

    # --- decisions ------------------------------------------------------------
    def decides(self, k, frame):
        t = self.toks[k]
        p = self.toks[k - 1] if k else None
        n = self.toks[k + 1] if k + 1 < len(self.toks) else None
        before, after = p.text if p else "", n.text if n else ""
        if t.kind == "op":
            if t.text in ("&&", "||"):
                return True
            if t.text == "?":   # a ternary has a space in front of it; an optional has none
                return t.gap and after not in (":", ",", ")", ">", "=", ".", "")
            if t.text == "=>":  # a case of a Dart switch expression
                return frame.kind == "switch" and before != "_"
            return False
        if t.kind != "id" or before in (".", "?.", "#"):
            return False
        if t.text in ("if", "guard", "for", "while", "catch"):
            if after in (":", ",", ")", "=") or (t.text == "guard" and self.lang != "swift"):
                return False
            return not (self.lang == "swift" and before in ("(", ","))   # a label: move(for: x)
        if t.text == "case":   # `if case` is one decision, not two
            return after != ":" and before not in ("if", "guard", "while", "for", ",", "&&", "||")
        return False

    # --- the walk ---------------------------------------------------------------
    def start_fn(self, name, first, k):
        fn = Fn(name, first.line if first else self.toks[k].line, k)
        self.fns.append(fn)
        return fn

    def finish(self, fn, k):
        fn.stop = min(k, len(self.toks) - 1)
        fn.end = self.toks[fn.stop].line
        fn.body = hashlib.sha1(" ".join(t.text for t in self.toks[fn.start:k + 1]).encode("utf-8", "replace")).hexdigest()

    def end_arrow(self, frame, k):
        if frame.arrow:
            self.finish(frame.arrow, k)
            frame.arrow, frame.fn = None, None

    def open(self, k):
        t, top = self.toks[k], self.stack[-1]
        kind, own, switch = "paren", None, False
        if t.text == "{":
            kind, name, first = self.opens(top)
            if kind == "function":
                own = self.start_fn(name, first, k)
                own.head, own.free = list(top.head), top.kind == "top"
                own.owner, own.place = top.type, top.kind
            elif top.fn and any(h.text == "switch" and h.kind == "id" for h in top.head):
                switch = True
                after = self.toks[k + 1].text if k + 1 < len(self.toks) else ""
                kind = "switch" if self.lang == "dart" and after not in ("case", "default", "}") else kind
        fr = Frame(kind, t.text, own or (None if kind == "type" else top.fn))
        fr.own, fr.type = own, top.type
        if kind == "type":
            fr.type = Type(top.head, top.type)
            fr.type.at = k
            self.types.append(fr.type)
        if switch:
            fr.cases = 0
        elif t.text == "{" and top.cases is not None and kind != "literal":
            top.lookup = False
        if t.text != "{":
            top.head.append(t)
        self.stack.append(fr)

    def close(self, k):
        t = self.toks[k]
        fr = self.stack.pop()
        if not self.stack or {"(": ")", "[": "]", "{": "}"}.get(fr.bracket) != t.text:
            raise ScanError("line %d: %s closes nothing" % (t.line, t.text))
        self.end_arrow(fr, k)
        if fr.own:
            self.finish(fr.own, k)
        if fr.cases and fr.lookup:
            fr.fn.score -= fr.cases - 1
        top = self.stack[-1]
        if t.text != "}" or fr.kind in ("literal", "switch") or top.bracket in ("(", "["):
            top.head.append(t)
        elif self.lang == "ts" and fr.kind == "block" and top.head and top.head[-1].text in ("=", ":", "<", "|", "&"):
            top.head.append(t)   # an object type or literal inside a statement
        else:
            top.head = []

    def count_in_switch(self, t, top):
        if top.cases is not None and t.text in ("case", "=>"):
            top.cases += 1
            top.said = -1 if t.text == "case" else 0
            return
        for fr in self.stack:
            fr.lookup = False

    def follow_case(self, t, top):
        if t.text == "default":
            top.said = -1
        elif top.said < 0:
            top.said = 0 if t.text == ":" else -1
        elif top.kind != "switch" and t.text not in ("break", ";", "}"):
            if top.said == 0 or (t.bol and (t.kind != "op" or t.text == "{")) or self.toks[t.at - 1].text == ";":
                top.said += 1
            top.lookup = top.lookup and top.said < 2

    def starts_statement(self, k):
        """TypeScript without semicolons: a new line starts a statement when neither side carries on the last one."""
        t = self.toks[k]
        p = self.toks[k - 1] if k else None
        return bool(t.bol and p and (t.kind != "op" or t.text == "}") and t.text not in ("extends", "implements", "else", "while", "catch", "finally", "as", "satisfies")
                    and (p.kind in ("num", "str", "name") or p.text in (")", "]", "}") or (p.kind == "id" and p.text not in CONTROL)))

    def scan(self):
        for k, t in enumerate(self.toks):
            t.at, top = k, self.stack[-1]
            ends = self.lang == "ts" and top.bracket in ("", "{") and self.starts_statement(k)
            if top.arrow and (ends or t.text in (";", ",")):
                self.end_arrow(top, k)
            if ends:
                top.head = []
            if top.fn and self.decides(k, top):
                top.fn.score += 1
                self.count_in_switch(t, top)
            elif top.cases is not None:
                self.follow_case(t, top)
            if t.kind == "op" and t.text in ("(", "[", "{"):
                self.open(k)
            elif t.kind == "op" and t.text in (")", "]", "}"):
                self.close(k)
            elif t.text == ";" or (t.text == "," and top.kind in ("paren", "literal")):
                top.head = []
            else:
                if t.text == "=>" and not top.fn and self.lang != "swift" and self.toks[k + 1:k + 2] and self.toks[k + 1].text != "{":
                    call = self.name_before_call(top.head, last=False) if self.lang == "dart" else None
                    name = call[0].text if call else self.assigned_name(top.head)
                    getter = [h.text for h in top.head]
                    if name == "(closure)" and "get" in getter[:-1]:
                        name = getter[getter.index("get") + 1]
                    top.arrow = top.fn = self.start_fn(name, top.head[0] if top.head else t, k)
                    top.fn.head, top.fn.free, top.fn.owner, top.fn.place = top.head, top.kind == "top", top.type, top.kind
                    top.head = []
                else:
                    top.head.append(t)
        if len(self.stack) != 1:
            raise ScanError("%s is not closed" % self.stack[-1].bracket)
        self.end_arrow(self.stack[0], len(self.toks) - 1)
        return self.fns


def functions(src, lang):
    return Scanner(src, lang).scan()


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


# --- the project's files ------------------------------------------------------------
def git(*args):
    r = subprocess.run(("git",) + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def matcher(globs):
    """The globs of paths.json: * also matches across /, as in the other scripts."""
    rx = [re.compile(fnmatch.translate(g)) for g in globs or [] if isinstance(g, str)]
    return lambda path: any(r.match(path) for r in rx)


def project_files(cfg, key, only=""):
    """Tracked and new files under `src` (not `test`) or `test`, in a language this can read."""
    src, test = matcher(cfg.get("src")), matcher(cfg.get("test"))
    names = (git("ls-files", "-z", "--cached", "--others", "--exclude-standard") or "").split("\0")
    only = only[2:] if only.startswith("./") else only
    only = only.rstrip("/")
    for f in sorted(set(names)):
        if not f or not lang_of(f) or f.endswith((".d.ts", ".g.dart", ".freezed.dart")) or not os.path.isfile(f):
            continue
        if only and only != "." and f != only and not f.startswith(only + "/"):
            continue
        if (test(f) if key == "test" else src(f) and not test(f)):
            yield f


def changed_since(rev):
    """{file: its name at REV, or None when new}, uncommitted and untracked files included."""
    out = (git("diff", "-z", "--name-status", "-M", rev, "--") or "").split("\0")
    was, i = {}, 0
    while i + 1 < len(out):
        moved = out[i][:1] in ("R", "C")
        was[out[i + 2 if moved else i + 1]] = None if out[i] == "A" else out[i + 1]
        i += 3 if moved else 2
    for f in (git("ls-files", "-z", "--others", "--exclude-standard") or "").split("\0"):
        was.setdefault(f, None)
    return was


def complexity(limit, cfg, mode, arg):
    over, old, count, broken = [], [], 0, False
    was = changed_since(arg) if mode == "--since" else {}
    for f in project_files(cfg, "src", arg if mode == "--all" else ""):
        if mode == "--since" and f not in was:
            continue
        try:
            fns = functions(read(f), lang_of(f))
        except ScanError as e:
            print("complexity: not measured: %s, %s" % (f, e), file=sys.stderr)
            broken = True
            continue
        before = {}
        if was.get(f):
            try:
                for fn in functions(git("show", "%s:%s" % (arg, was[f])) or "", lang_of(f)):
                    before.setdefault(fn.name, []).append(fn)
            except ScanError:
                pass   # nothing to compare with: every function counts as new
        for fn in fns:
            count += 1
            if fn.score <= limit:
                continue
            same = before.get(fn.name, [])
            if any(b.body == fn.body for b in same):
                continue
            (old if any(b.score >= fn.score for b in same) else over).append((-fn.score, f, fn.line, fn.name))
    for word, found in (("OVER", over), ("OLD", old)):
        for score, f, line, name in sorted(found):
            print("%s %s:%d %s %d" % (word, f, line, name, -score))
    if broken:
        print("COMPLEXITY: not measured (see the errors above)")
        return 1
    if over:
        print("COMPLEXITY: failed (%d of %d functions over %d)" % (len(over), count, limit))
        return 3
    print("COMPLEXITY: passed (%d functions, limit %d)" % (count, limit))
    return 0


# --- the project's tests ------------------------------------------------------------
UI_MARK = {"swift": {"XCUIApplication"}, "dart": {"IntegrationTestWidgetsFlutterBinding"},
           "ts": {"@playwright/test", "playwright", "cypress", "puppeteer", "webdriverio"}}
CHECKS = re.compile(r"assert|expect|require|verify|fail|confirm|issue|should|matches|measure", re.I)
WAITS = {"swift": {"sleep", "usleep"}, "dart": {"sleep", "delayed"}, "ts": {"setTimeout", "sleep", "waitForTimeout"}}
CALLS = {"dart": {"test", "testWidgets", "testGoldens", "blocTest", "patrolTest"}, "ts": {"test", "it"}}
VAGUE = re.compile(r"^(test|tests|it|works?|example|foo|bar|basic|simple|misc|todo|new|ok|case|\d|\W|_)+$", re.I)


class Test:
    def __init__(self, path, name, line, toks, kind, skipped, free):
        self.path, self.name, self.line, self.kind, self.skipped, self.free = path, name, line, kind, skipped, free
        self.toks, self.ui = toks, False
        self.at = "%s:%d %s" % (path, line, name)

    def shape(self, exact):
        return " ".join(t.text if exact or t.kind not in ("str", "num") else "#" for t in self.toks)


def swift_tests(path, sc):
    xctest = any(t.text == "XCTestCase" for t in sc.toks)
    for fn in sc.fns:
        marks = [t for t in fn.head if t.text == "@Test"]
        if not marks and not (xctest and fn.name.startswith("test")):
            continue
        end = next((t.at for t in sc.toks[fn.start:] if t.line > fn.end), len(sc.toks))
        name, skipped = fn.name, False
        if marks:
            told = sc.toks[marks[-1].at + 1:fn.start]
            if len(told) > 1 and told[0].text == "(" and told[1].kind == "str":
                name = told[1].text
            skipped = any(t.text == "disabled" for t in told)
        body = sc.toks[fn.start:end]
        yield Test(path, name, fn.line, body, "swift-testing" if marks else "xctest", skipped or any(t.text == "XCTSkip" for t in body), bool(marks) and fn.free)


def called_tests(path, toks, lang):
    for k, t in enumerate(toks):
        if t.kind != "id" or t.text not in CALLS[lang] or (k and toks[k - 1].text in (".", "function", "?.")):
            continue
        j, mods = k + 1, []
        while j + 1 < len(toks) and toks[j].text == ".":
            mods.append(toks[j + 1].text)
            j += 2
        if j + 1 >= len(toks) or toks[j].text != "(" or toks[j + 1].kind != "str":
            continue
        depth, end = 0, j
        while end < len(toks):
            depth += {"(": 1, "[": 1, "{": 1, ")": -1, "]": -1, "}": -1}.get(toks[end].text, 0) if toks[end].kind == "op" else 0
            end += 1
            if depth == 0:
                break
        body = toks[j + 2:end]
        skipped = "skip" in mods or "todo" in mods or any(b.text == "skip" and body[i + 1:i + 2] and body[i + 1].text == ":" for i, b in enumerate(body))
        yield Test(path, toks[j + 1].text, t.line, body, lang, skipped, False)


def has_reason(lines, line):
    """A comment right above the test that says why it has to be a UI test."""
    for text in reversed(lines[max(0, line - 6):line - 1]):
        text = text.strip()
        if text.startswith(("//", "/*", "*")):
            if re.search(r"\bUI test\b", text, re.I):
                return True
        elif not text.startswith("@"):
            return False
    return False


def test_audit(cfg, only):
    found, tests, files, broken = {}, [], 0, 0

    def say(word, text):
        found.setdefault(word, []).append(text)

    for f in project_files(cfg, "test", only):
        src, lang = read(f), lang_of(f)
        try:
            sc = Scanner(src, lang)
            if lang == "swift":
                sc.scan()
                here = list(swift_tests(f, sc))
            else:
                here = list(called_tests(f, sc.toks, lang))
        except ScanError as e:
            say("UNREAD", "%s, %s" % (f, e))
            broken += 1
            continue
        if not here:
            continue
        files += 1
        lines = src.split("\n")
        ui = any(t.text in UI_MARK[lang] for t in sc.toks)
        old = [t for t in here if t.kind == "xctest" and not any(b.text == "measure" for b in t.toks)]
        if ui:
            bare = [t for t in here if not has_reason(lines, t.line)]
            say("UI", "%s (%d tests, %d without a reason)" % (f, len(here), len(bare)))
        if old:
            say("XCTEST", "%s (%d tests)" % (f, len(old)))
        for t in here:
            t.ui = ui
            waits = [b for i, b in enumerate(t.toks) if b.text in WAITS[lang] and t.toks[i + 1:i + 2] and t.toks[i + 1].text == "("]
            if waits:
                say("WAIT", "%s:%d %s" % (f, waits[0].line, t.name))
            if t.free:
                say("FREE", t.at)
            if t.skipped:
                say("SKIPPED", t.at)
            if VAGUE.match(t.name):
                say("NAME", t.at)
            if not any(b.kind == "id" and CHECKS.search(b.text) for b in t.toks):
                say("NOCHECK", t.at)
        tests += here
    seen = set()
    for word, exact, least in (("SAME", True, 2), ("ALIKE", False, 3)):
        groups = {}
        for t in tests:
            if len(t.toks) >= 12 and not (word == "ALIKE" and t in seen):
                groups.setdefault(t.shape(exact), []).append(t)
        for g in groups.values():
            if len(g) >= least:
                seen.update(g[1:] if exact else g)
                say(word, " = ".join(t.at for t in g[:4]) + (" and %d more" % (len(g) - 4) if len(g) > 4 else ""))
    for word in ("UNREAD", "UI", "XCTEST", "SAME", "ALIKE", "NOCHECK", "SKIPPED", "WAIT", "FREE", "NAME"):
        for text in found.get(word, []):
            print("%s %s" % (word, text))
    print("TESTS: %d in %d files, %d of them UI tests, %d XCTest" % (
        len(tests), files, sum(t.ui for t in tests), sum(t.kind == "xctest" for t in tests)))
    print("AUDIT: " + (", ".join("%s %d" % (w, len(v)) for w, v in found.items()) or "nothing found"))
    return 1 if broken else 0


def test_times(path):
    """The slowest tests of a finished run: an Xcode result bundle, a JUnit file (bun), or Flutter's JSON report."""
    times = []
    if path.rstrip("/").endswith(".xcresult"):
        r = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path, "--compact"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        if r.returncode:
            raise ScanError(r.stderr.decode("utf-8", "replace").strip().split("\n")[0])

        def walk(node):
            if node.get("nodeType") == "Test Case":
                times.append((float(node.get("durationInSeconds") or 0), node.get("nodeIdentifier") or node.get("name", "?")))
                return
            for child in node.get("children") or []:
                walk(child)
        for node in json.loads(r.stdout.decode("utf-8", "replace")).get("testNodes") or []:
            walk(node)
    elif path.endswith(".xml"):
        for case in ElementTree.parse(path).iter("testcase"):
            times.append((float(case.get("time") or 0), "%s: %s" % (case.get("file") or case.get("classname") or "?", case.get("name"))))
    else:
        begun = {}
        for line in read(path).split("\n"):
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if not isinstance(e, dict):
                continue
            if e.get("type") == "testStart":
                begun[e["test"]["id"]] = (e["time"], e["test"]["name"])
            elif e.get("type") == "testDone" and not e.get("hidden") and e.get("testID") in begun:
                at, name = begun[e["testID"]]
                times.append(((e["time"] - at) / 1000.0, name))
    if not times:
        raise ScanError("no test times in it")
    total = sum(t for t, _ in times)
    for t, name in sorted(times, key=lambda x: -x[0])[:15]:
        print("SLOW %.2fs %s" % (t, name))
    print("TIMES: %d tests, %.1fs in all, the 15 slowest take %d%%" % (
        len(times), total, round(100 * sum(sorted((t for t, _ in times), reverse=True)[:15]) / total) if total else 0))
    return 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["complexity"] and len(sys.argv) == 6:
        sys.exit(complexity(int(sys.argv[2]), json.loads(sys.argv[3]), sys.argv[4], sys.argv[5]))
    if sys.argv[1:2] == ["tests"] and len(sys.argv) == 4:
        sys.exit(test_audit(json.loads(sys.argv[2]), sys.argv[3]))
    if sys.argv[1:2] == ["times"] and len(sys.argv) == 3:
        try:
            sys.exit(test_times(sys.argv[2]))
        except (ScanError, OSError, ValueError, ElementTree.ParseError) as e:
            sys.exit("test-audit: cannot read %s: %s" % (sys.argv[2], e))
    for name in sys.argv[1:]:   # code_scan.py FILE... : every function, for a look by hand
        for fn in functions(read(name), lang_of(name)):
            print("%d\t%s:%d-%d\t%s" % (fn.score, name, fn.line, fn.end, fn.name))
