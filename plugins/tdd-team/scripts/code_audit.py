#!/usr/bin/env python3
"""code_audit.py AREA SETTINGS PATH EVIDENCE: the scans behind `code-audit`, on top of code_scan.py.

mutation      NEVER   a file with decisions that no mutation run recorded on this computer has covered
architecture  LAYER   code that uses a layer it may not use        FEATURE  one feature inside another's data or presentation
              MODULE  an import its layer may not have (a UI framework in the domain)
              NOLAYERS  no file is in a known layer: the project has to describe its own ("layers" in paths.json)
concurrency   MODE    a Swift version below 6, so the compiler does not check for data races
              UNCHECKED, UNSAFE, PRECONCURRENCY   a check switched off by hand
              SHARED  a variable every task can change             QUEUE     a dispatch queue, group or semaphore
              DETACHED  a detached task                           FOREACH   async work nothing waits for
dead-code     DEAD    nothing refers to it                        TESTONLY  only tests do
              SETONLY a stored property that gets a value nothing reads
              NAMED   no code refers to it, but a text holds the word: a setting, a selector, or just prose
              MAYBE   nothing refers to it, but a framework, a protocol or a macro might
              NOTCHECKED  what this scan does not look at
UNREAD: a file it could not follow, in every area.
"""
import json
import os
import re
import sys
from collections import Counter

sys.dont_write_bytecode = True   # nothing is written into the installed plugin
import code_props  # noqa: E402
import code_scan as cs  # noqa: E402

LAYERS = {
    "domain": {"may_use": ["core"], "without": ["SwiftUI", "UIKit", "AppKit", "WidgetKit", "SwiftData", "CoreData", "flutter", "react", "react-dom",
                                                "react-native", "vue", "svelte", "express", "axios", "dio", "http"]},
    "data": {"may_use": ["domain", "core"]},
    "presentation": {"may_use": ["domain", "core"]},
    "core": {"may_use": []},
}


class Audit:
    def __init__(self, cfg, only):
        self.cfg, self.only = cfg, only
        self.found, self.files, self.test_files, self.unused = {}, {}, set(), []

    def say(self, word, text):
        self.found.setdefault(word, []).append(text)

    def load(self, tests=False):
        """Every file is read, also outside PATH: a name may be used anywhere."""
        for key in ("src", "test") if tests else ("src",):
            for f in cs.project_files(self.cfg, key):
                try:
                    sc = cs.Scanner(cs.read(f), cs.lang_of(f))
                    sc.scan()
                except cs.ScanError as e:
                    self.say("UNREAD", "%s, %s" % (f, e))
                    continue
                self.files[f] = sc
                if key == "test":
                    self.test_files.add(f)

    def asked(self, f):
        only = self.only[2:] if self.only.startswith("./") else self.only
        only = only.rstrip("/")
        return only in ("", ".") or f == only or f.startswith(only + "/")

    def finish(self, note=""):
        for word, lines in self.found.items():
            for text in lines:
                print("%s %s" % (word, text))
        print("AUDIT: " + (", ".join("%s %d" % (w, len(v)) for w, v in self.found.items()) or "nothing found") + note)
        return 1 if "UNREAD" in self.found else 0

    # --- mutation ---------------------------------------------------------------
    def mutation(self, evidence):
        if self.cfg.get("mutation") is False:
            print("AUDIT: turned off (\"mutation\": false in .claude/paths.json)")
            return 0
        if not (self.cfg.get("commands") or {}).get("mutation"):
            print("AUDIT: no mutation tool (commands.mutation in .claude/paths.json)")
            return 0
        self.load()
        seen = set()
        for name in os.listdir(evidence) if os.path.isdir(evidence) else []:
            try:
                with open(os.path.join(evidence, name), encoding="utf-8") as fh:
                    ran = json.load(fh)["checks"]["mutation"]
                    # a run on the changed lines says nothing about the rest of the file
                    part = {f for r in ran.get("runs", []) if r.get("lines") == "changed" for f in r["files"]}
                    whole = {f for r in ran.get("runs", []) if r.get("lines") != "changed" for f in r["files"]}
                    seen.update(set(ran["files"]) - (part - whole))
            except (OSError, ValueError, KeyError, TypeError):
                continue
        rows, total = [], 0
        for f, sc in self.files.items():
            weight = sum(fn.score - 1 for fn in sc.fns)
            if not self.asked(f) or not weight or sc.lang != {"typescript": "ts", "flutter": "dart"}.get(self.cfg.get("stack"), "swift"):
                continue
            total += 1
            if f not in seen:
                rows.append((-weight, f))
        within = lambda f, key: any(f == p or f.startswith(p + "/") for p in self.cfg.get(key) or [])
        for weight, f in sorted(rows):
            how = "package" if within(f, "mutation_packages") else "mac" if within(f, "mutation_mac") else "app" if self.cfg.get("stack") == "swift" else "tests"
            self.say("NEVER", "%s (%d decisions, %s)" % (f, -weight, how))
        return self.finish(" of %d files with decisions" % total if rows else "")

    # --- architecture -------------------------------------------------------------
    def layer_of(self, path):
        for name, layer in self.layers.items():
            if layer.get("match") and layer["match"](path):
                return name
        if self.custom:
            return None
        parts = [p.lower() for p in path.split("/")[:-1]]
        start = parts.index("features") + 1 if "features" in parts else 0
        return next((p for p in parts[start:] if p in LAYERS), None) or ("core" if "core" in parts else None)

    @staticmethod
    def feature_of(path):
        parts = path.split("/")
        low = [p.lower() for p in parts]
        k = low.index("features") if "features" in low else -1
        return parts[k + 1] if 0 <= k < len(parts) - 2 else None

    def imports(self, f, sc):
        """(token, module or path in the project) for each import."""
        toks = sc.toks
        for k, t in enumerate(toks):
            if sc.lang == "swift":
                if t.text == "import" and t.kind == "id" and (t.bol or toks[k - 1].text.startswith("@")) and k + 1 < len(toks):
                    yield toks[k + 1], toks[k + 1].text, False
                continue
            if t.kind != "str" or not k or toks[k - 1].text not in ("from", "import", "export", "("):
                continue
            if toks[k - 1].text == "(" and (k < 2 or toks[k - 2].text not in ("import", "require")):
                continue
            to = t.text
            if to.startswith("."):
                yield t, os.path.normpath(os.path.join(os.path.dirname(f), to)), True
            elif to.startswith(("@/", "~/")):
                yield t, "src/" + to[2:], True
            elif to.startswith("package:"):
                name, _, rest = to[8:].partition("/")
                yield (t, "lib/" + rest, True) if name == self.package else (t, name, False)
            elif sc.lang == "dart" and not to.startswith("dart:"):
                yield t, os.path.normpath(os.path.join(os.path.dirname(f), to)), True
            else:
                yield t, "/".join(to.split("/")[:2 if to.startswith("@") else 1]), False

    def uses(self, f, sc, homes):
        """(token, what is named, the file it is in). Swift names types, the others import files."""
        if sc.lang != "swift":
            for t, to, inside in self.imports(f, sc):
                if inside:
                    yield t, os.path.basename(to), to + ("" if os.path.splitext(to)[1] else ".ts")
            return
        seen = set()
        for k, t in enumerate(sc.toks):
            home = homes.get(t.text) if t.kind == "id" else None
            if home and home != f and t.text not in seen and not (k and sc.toks[k - 1].text == "."):
                seen.add(t.text)
                yield t, t.text, home

    def architecture(self, _):
        self.load()
        self.custom = self.cfg.get("layers") or None
        self.layers = {n: dict(v, match=cs.matcher(v.get("paths"))) for n, v in self.custom.items()} if self.custom else LAYERS
        self.package = None
        if os.path.isfile("pubspec.yaml"):
            m = re.search(r"^name:\s*(\w+)", cs.read("pubspec.yaml"), re.M)
            self.package = m.group(1) if m else None
        where = {f: self.layer_of(f) for f in self.files}
        if not any(where.values()):
            self.say("NOLAYERS", "no file is in a domain, data, presentation or core folder" if not self.custom else "no file matches \"layers\" in .claude/paths.json")
            return self.finish()
        homes, twice = {}, set()
        for f, sc in self.files.items():
            for ty in sc.types:
                if not ty.extends and ty.owner is None and sc.lang == "swift":
                    twice.update([ty.name] if homes.get(ty.name, f) != f else [])
                    homes[ty.name] = f
        for name in twice:
            homes.pop(name, None)
        for f, sc in self.files.items():
            mine = where[f]
            if not mine or not self.asked(f):
                continue
            rule = self.layers[mine]
            for t, module, inside in self.imports(f, sc):
                if not inside and module in (rule.get("without") or []):
                    self.say("MODULE", "%s:%d %s imports %s" % (f, t.line, mine, module))
            for t, name, home in self.uses(f, sc, homes):
                theirs = where.get(home) or self.layer_of(home)
                if not theirs:
                    continue
                if theirs != mine and theirs not in (rule.get("may_use") or []):
                    self.say("LAYER", "%s:%d %s uses %s from %s (%s)" % (f, t.line, mine, name, theirs, home))
                elif not self.custom and theirs in ("data", "presentation"):
                    a, b = self.feature_of(f), self.feature_of(home)
                    if a and b and a != b:
                        self.say("FEATURE", "%s:%d %s uses %s from %s's %s (%s)" % (f, t.line, a, name, b, theirs, home))
        layered = Counter(v for v in where.values() if v)
        return self.finish("; layers: " + ", ".join("%s %d" % kv for kv in sorted(layered.items())) + ", outside them %d" % sum(not v for v in where.values()))

    # --- concurrency -----------------------------------------------------------------
    def swift_modes(self):
        for f in sorted(set((cs.git("ls-files", "-z") or "").split("\0"))):
            base = os.path.basename(f)
            if base in ("project.pbxproj", "project.xcproj") or base.endswith(".xcconfig"):
                low = [v for v in re.findall(r'SWIFT_VERSION"?\s*[=:]\s*"?(\d+)', cs.read(f)) if int(v) < 6]
                if low:
                    self.say("MODE", "%s sets SWIFT_VERSION below 6 in %d places" % (f, len(low)))
            elif base == "Package.swift":
                src = cs.read(f)
                m = re.search(r"swift-tools-version:\s*(\d+)", src)
                if (m and int(m.group(1)) < 6 and "StrictConcurrency" not in src) or re.search(r"swiftLanguage(Modes|Versions):\s*\[\s*\.(v4|v5)", src):
                    self.say("MODE", "%s builds in Swift 5 mode" % f)

    def concurrency(self, _):
        self.load()
        if self.cfg.get("stack") == "swift":
            self.swift_modes()
        for f, sc in self.files.items():
            if not self.asked(f):
                continue
            toks, depth = sc.toks, 0
            for k, t in enumerate(toks):
                after = [x.text for x in toks[k + 1:k + 4]] + ["", "", ""]
                before = toks[k - 1].text if k else ""
                at = "%s:%d" % (f, t.line)
                if t.kind == "op":
                    depth += {"{": 1, "(": 1, "[": 1, "}": -1, ")": -1, "]": -1}.get(t.text, 0)
                    continue
                if t.kind != "id":
                    continue
                if t.text == "forEach" and after[0] == "(" and sc.lang != "swift":
                    head = [x.text for x in toks[k + 2:k + 12]]
                    stop = next((i for i, x in enumerate(head) if x in ("{", "=>")), len(head))
                    if "async" in head[:stop + 1]:
                        self.say("FOREACH", at)
                if sc.lang == "swift":
                    self.swift_concurrency(t, toks, k, at, before, after, depth)
                elif t.bol and depth == 0 and t.text in (("let", "var") if sc.lang == "ts" else ("var", "late")) and after[0] != "final":
                    self.say("SHARED", "%s %s" % (at, after[0]))
                elif t.bol and depth == 0 and sc.lang == "ts" and t.text == "export" and after[0] in ("let", "var"):
                    self.say("SHARED", "%s %s" % (at, after[1]))
                elif sc.lang == "dart" and t.text == "static" and not {"final", "const"} & set(after):
                    rest = [x.text for x in toks[k + 1:k + 12]]
                    stop = next((i for i, x in enumerate(rest) if x in ("=", ";", "(", "=>", "{", "get")), None)
                    if stop and rest[stop] in ("=", ";"):
                        self.say("SHARED", "%s %s" % (at, rest[stop - 1]))
        return self.finish()

    def swift_concurrency(self, t, toks, k, at, before, after, depth):
        if t.text == "@unchecked":
            self.say("UNCHECKED", at)
        elif t.text == "@preconcurrency":
            self.say("PRECONCURRENCY", "%s %s" % (at, " ".join(after[:2])))
        elif t.text == "nonisolated" and after[:2] == ["(", "unsafe"]:
            self.say("UNSAFE", at)
        elif t.text == "Task" and after[:2] == [".", "detached"]:
            self.say("DETACHED", at)
        elif t.text in ("DispatchQueue", "DispatchSemaphore", "DispatchGroup", "OperationQueue") and before != ".":
            self.say("QUEUE", "%s %s" % (at, t.text))
        elif t.text == "var" and (depth == 0 or before in ("static", "class")):
            head, j = [], k - 1
            while j >= 0 and toks[j].text not in ("}", "{", ";") and len(head) < 8:
                head.append(toks[j].text)
                j -= 1
            stop = next((x.text for x in toks[k + 1:k + 40] if x.text in ("=", "{") or x.bol), "")
            if stop != "{" and not {"@MainActor", "@TaskLocal", "nonisolated", "@globalActor"} & set(head):
                self.say("SHARED", "%s %s" % (at, after[0]))

    # --- dead code ----------------------------------------------------------------------
    NEUTRAL = {"@MainActor", "@ViewBuilder", "@discardableResult", "@available", "@Observable", "@Model", "@inlinable", "@frozen", "@Sendable",
               "@immutable", "@visibleForTesting", "@protected", "@preconcurrency", "@unchecked", "@escaping", "@concurrent"}
    ROOTS = {"init", "deinit", "subscript", "constructor", "main", "body", "(closure)", "createState", "toString", "render"}
    TEXTS = (".json", ".yml", ".yaml", ".plist", ".storyboard", ".xib", ".html", ".xml", ".md", ".entitlements", ".intentdefinition", ".graphql", ".sh")

    # what these ask of a type reads none of its stored properties; any other protocol or superclass might
    QUIET = {"View", "ViewModifier", "App", "Scene", "Widget", "Sendable", "ObservableObject", "AnyObject", "CaseIterable", "Error"}
    PLAIN = {"@State", "@Binding", "@Environment", "@ObservedObject", "@StateObject", "@Bindable", "@FocusState", "@GestureState", "@Namespace", "@ObservationIgnored"}
    KEPT = {"@Model", "@objcMembers", "@Table"}   # on a type: something stores or sees its properties

    def dead_code(self, _):
        self.load(tests=True)
        src, test, declared, conforming, asks = Counter(), Counter(), Counter(), set(), {}
        for f, sc in self.files.items():
            for t in sc.toks:
                if t.kind in ("id", "name"):
                    (test if f in self.test_files else src)[t.text] += 1
            for ty in sc.types:
                if ty.conforms:
                    conforming.add(ty.name)
                    colon = next((k for k, t in enumerate(ty.head) if t.text in (":", "extends", "implements", "with", "on")), 0)
                    asks.setdefault(ty.name, set()).update(t.text for t in ty.head[colon:] if t.kind == "id" and t.text[0] != "@")
                if self.KEPT & {t.text for t in ty.head}:
                    asks.setdefault(ty.name, set()).add("@Model")
        things, names, stored = [], {f: code_props.Names(sc) for f, sc in self.files.items()}, set()
        props = [(f, p) for f in self.files if f not in self.test_files for p in names[f].props()]
        for f, p in props:
            stored.add((f, p.line, p.name))
        for f, sc in self.files.items():
            if f in self.test_files:
                continue
            for d in [x for x in sc.types if not x.extends] + sc.fns:
                if (f, d.line, d.name) in stored:
                    continue   # a stored property that holds a closure
                declared[d.name] += 1
                if self.asked(f) and re.match(r"^[^\W\d]\w*$", d.name) and d.name not in self.ROOTS:
                    things.append((f, d))
        for f, d in things:
            if src[d.name] > declared[d.name]:
                continue
            marks = {t.text for t in d.head if t.text.startswith("@")}
            told = {t.text for t in d.head}
            if "@main" in marks or "override" in told or "@override" in marks or "default" in told or getattr(d, "place", "") in ("literal", "paren"):
                continue
            owner = getattr(d, "owner", None)
            unsure = marks - self.NEUTRAL or (owner and owner.name in conforming) or (isinstance(d, cs.Type) and d.conforms and d.name.endswith(("Previews", "Provider")))
            self.dead("TESTONLY" if test[d.name] else "MAYBE" if unsure else "DEAD", f, d)
        self.dead_props([(f, p) for f, p in props if self.asked(f)], names, asks)
        self.name_texts()
        print("NOTCHECKED enum cases, parameters, local variables, whole files, and whatever shares its name with something in use")
        return self.finish()

    def dead(self, word, f, d, note=""):
        self.unused.append((word, "%s:%d %s" % (f, d.line, d.name), d.name, note))

    def dead_props(self, props, names, asks):
        wanted = {p.name for _, p in props}
        mine = {(f, p.at) for f, p in props}
        does = {}   # (name, in a test, read or set): how often
        called = {fn.name for f, sc in self.files.items() if (f not in self.test_files) for fn in sc.fns}
        holds = {p.name for f, p in props if {"->", "=>", "Function"} & {t.text for t in self.files[f].toks[p.at:p.at + 16]}}   # a closure is called too
        called -= holds
        for f, sc in self.files.items():
            for i, t in enumerate(sc.toks):
                if t.kind not in ("id", "name") or (f, i) in mine:
                    continue
                name = t.text if t.text in wanted else t.text[1:] if sc.lang == "swift" and t.text[0] in "$_" and t.text[1:] in wanted else None
                if name in called and names[f].text(i + 1) == "(":
                    continue   # the function of that name
                how = name and names[f].mention(i, name)
                if how:
                    does[name, f in self.test_files, how] = True
        for f, p in props:
            if (p.name, False, "read") in does or p.name in self.ROOTS or "override" in p.marks or "@override" in p.marks:
                continue
            is_set, read_by_test = (p.name, False, "set") in does, (p.name, True, "read") in does
            if is_set and p.watched:
                continue   # giving it a value runs its didSet
            asked = asks.get(p.owner.name, set()) - self.QUIET if p.owner else set()
            unsure = set(p.marks) - self.NEUTRAL - self.PLAIN or asked or p.exported
            word = "MAYBE" if unsure else "TESTONLY" if read_by_test else "SETONLY" if is_set else "TESTONLY" if (p.name, True, "set") in does else "DEAD"
            self.dead(word, f, p, ", set but only tests read it" if is_set and read_by_test else ", set but never read" if is_set and unsure else "")

    def name_texts(self):
        """A text cannot prove a use, and it cannot be ruled out here: the finding says where the word stands."""
        wanted, where = {name for _, _, name, _ in self.unused}, {}
        def look(text, at):
            for w in wanted.intersection(re.findall(r"\w+", text)):
                where.setdefault(w, at)
        for f, sc in self.files.items():
            if f not in self.test_files:
                for t in sc.toks:
                    if t.kind == "str":
                        look(t.text, "%s:%d" % (f, t.line))
        for f in sorted(set((cs.git("ls-files", "-z") or "").split("\0"))):
            if f.endswith(self.TEXTS) and not f.endswith(".md") and os.path.isfile(f) and os.path.getsize(f) < 1000000:
                for n, line in enumerate(cs.read(f).split("\n"), 1):
                    look(line, "%s:%d" % (f, n))
        for word, at, name, note in self.unused:
            self.say("NAMED" if word == "DEAD" and name in where else word, at + note + (", in a text: " + where[name] if name in where else ""))


if __name__ == "__main__":
    area, settings, path, record = sys.argv[1:5]
    sys.exit(getattr(Audit(json.loads(settings), path), area.replace("-", "_"))(record))
