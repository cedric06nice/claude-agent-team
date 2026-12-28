#!/usr/bin/env python3
"""project_map.py SETTINGS [FOLDER]: the map behind `project-map`, on top of code_scan.py.

Without FOLDER: one entry per module, with its size, the modules it uses, how many use it, and the types and functions
other code relies on most. With FOLDER: its files, each with what it declares.
A module is a folder. Large folders are split into their subfolders, so a small project gets a coarse map and a large one
a map that still fits; "modules" in paths.json (globs of folders) fixes them by hand.
Swift code uses a module when it names a type declared there, TypeScript and Dart when it imports a file from there.
"""
import fnmatch
import json
import os
import re
import sys

sys.dont_write_bytecode = True   # nothing is written into the installed plugin
import code_scan as cs  # noqa: E402
from code_audit import Audit  # noqa: E402

LIMIT = 9000      # characters: a hook may hand an agent 10,000
MODULES = 40      # more than this and nobody reads it
SMALL = 6         # a folder with no more files than this is not split
HIDDEN = {"private", "fileprivate"}
ENDS = ("", ".ts", ".tsx", ".mts", ".js", ".jsx", ".mjs", "/index.ts", "/index.tsx", "/index.js")


def seen_outside(head):
    return not HIDDEN & {t.text for t in head}


def after_value(t):
    """A member is asked of a value: `view.glow()`, but not `case .move`, where the name is one of the system's."""
    return t.text in (")", "}", "]") or (t.kind in ("id", "name") and t.text not in cs.CONTROL | {"case", "in", "is", "as", "where"})


class Map:
    def __init__(self, cfg):
        self.audit = Audit(cfg, "")
        self.audit.package = None
        if os.path.isfile("pubspec.yaml"):
            m = re.search(r"^name:\s*(\w+)", cs.read("pubspec.yaml"), re.M)
            self.audit.package = m.group(1) if m else None
        self.audit.load()
        self.files = self.audit.files
        self.lines = {f: cs.read(f).count("\n") for f in self.files}
        self.names = {f: self.declared(f, sc) for f, sc in self.files.items()}
        self.home, self.uses = {}, {}      # file -> the files whose code it uses
        self.wanted = {}                   # (file, name) -> how many other files use it
        self.link()

    # --- what a file declares, and what it uses ------------------------------------
    @staticmethod
    def declared(f, sc):
        def seen(head):
            told = {t.text for t in head}
            return not HIDDEN & told and (sc.lang != "ts" or "export" in told)
        found = []
        for ty in sc.types:
            if ty.name and not ty.extends and ty.owner is None and seen(ty.head):
                found.append((ty.line, ty.name))
        for fn in sc.fns:
            if fn.free and re.match(r"^[^\W\d]\w*$", fn.name) and not fn.name.startswith("_") and seen(fn.head):
                found.append((fn.line, fn.name + "()"))
        if sc.lang == "ts":
            known = {n.rstrip("()") for _, n in found}
            for m in re.finditer(r"^export\s+(?:declare\s+)?(?:type|const)\s+(\w+)", cs.read(f), re.M):
                if m.group(1) not in known:
                    found.append((0, m.group(1)))
        return list(dict.fromkeys(n for _, n in sorted(found)))

    def link(self):
        twice, members = set(), {}   # by language: Swift never means a name that TypeScript declares
        for f, names in self.names.items():
            lang = self.files[f].lang
            for n in names:
                n = lang, n.rstrip("()")
                twice.update([n] if self.home.get(n, f) != f else [])
                self.home[n] = f
        for f, sc in self.files.items():   # what a file adds to a type from elsewhere: .glassSurface() on View
            for fn in sc.fns if sc.lang == "swift" else ():
                if fn.owner is not None and re.match(r"^[^\W\d]\w*$", fn.name):
                    ty = fn.owner
                    added = ty.extends and ("swift", ty.name) not in self.home and seen_outside(fn.head) and seen_outside(ty.head)
                    members.setdefault(fn.name, set()).add(f if added else "")
        members = {n: next(iter(at)) for n, at in members.items() if len(at) == 1 and "" not in at}
        for f, sc in self.files.items():
            used = self.uses.setdefault(f, set())
            own = {ty.name for ty in sc.types if not ty.extends}   # a nested type hides one of the same name elsewhere
            if sc.lang != "swift":
                for _, to, inside in self.audit.imports(f, sc):
                    base = re.sub(r"\.(m?js|jsx)$", "", to)
                    hit = next((b + e for b in (to, base) for e in ENDS if b + e in self.files), None) if inside else None
                    if hit and hit != f:
                        used.add(hit)
            # a name that two files declare says nothing about which of them is meant
            for k, t in enumerate(sc.toks):
                if t.kind not in ("id", "name"):
                    continue
                if sc.lang == "swift" and k > 1 and sc.toks[k - 1].text == "." and members.get(t.text, f) != f \
                        and after_value(sc.toks[k - 2]):
                    used.add(members[t.text])
                name = sc.lang, t.text
                home = self.home.get(name) if name not in twice and t.text not in own else None
                if not home or home == f or (k and sc.toks[k - 1].text == ".") or (sc.lang != "swift" and home not in used):
                    continue
                used.add(home)
                self.wanted.setdefault((home, t.text), set()).add(f)

    # --- modules --------------------------------------------------------------------
    def modules(self, globs):
        """{folder: its files}, every file in one of them."""
        groups = {}
        if globs:
            for f in self.files:
                parts = f.split("/")[:-1]
                fits = ["/".join(parts[:i]) for i in range(1, len(parts) + 1)
                        if any(fnmatch.fnmatchcase("/".join(parts[:i]), g.rstrip("/")) and g.rstrip("/").count("/") == i - 1 for g in globs)]
                groups.setdefault(fits[-1] if fits else os.path.dirname(f) or ".", []).append(f)
            return groups
        groups = self.split("", list(self.files))
        while len(groups) < MODULES:
            for folder in sorted(groups, key=lambda d: (-len(groups[d]), d)):
                parts = self.split(folder, groups[folder]) if len(groups[folder]) > SMALL else {}
                if len(parts) > 1 and len(groups) + len(parts) - 1 <= MODULES:
                    del groups[folder]
                    groups.update(parts)
                    break
            else:
                break
        return {os.path.commonpath([os.path.dirname(f) or "." for f in files]): files for files in groups.values()}

    @staticmethod
    def split(folder, files):
        """Its subfolders, and the folder itself for the files directly in it. A single subfolder is gone through."""
        while True:
            at, parts = len(folder) + 1 if folder else 0, {}
            for f in files:
                rest = f[at:]
                name = (folder + "/" if folder else "") + rest.split("/")[0] if "/" in rest else folder or "."
                parts.setdefault(name, []).append(f)
            only = next(iter(parts), "")
            if len(parts) != 1 or only in (folder, "."):
                return parts
            folder = only

    # --- output -----------------------------------------------------------------------
    def overview(self, globs):
        groups = self.modules(globs)
        where = {f: m for m, files in groups.items() for f in files}
        uses = {m: sorted({where[t] for f in files for t in self.uses[f]} - {m}) for m, files in groups.items()}
        used_by = {m: sum(m in u for u in uses.values()) for m in groups}
        rows, called = [], self.short(groups)
        for m in sorted(groups):
            files = groups[m]
            head = "%s: %d file%s, %d lines, used by %d" % (m, len(files), "s"[len(files) == 1:], sum(self.lines[f] for f in files), used_by[m])
            if uses[m]:
                head += "; uses " + ", ".join(called[u] for u in uses[m][:20]) + (" and %d more" % (len(uses[m]) - 20) if len(uses[m]) > 20 else "")
            names = sorted({n: -len(self.wanted.get((f, n.rstrip("()")), ())) for f in files for n in self.names[f]}.items(), key=lambda x: (x[1], x[0]))
            # what no other file uses can wait for `project-map FOLDER`; a module nothing uses still shows a few names
            wanted = [n for n, users in names if users] or [n for n, _ in names[:3]]
            rows.append([head, wanted, 0, len(names)])
        head = "%d source files in %d modules. A module it uses goes by the end of its path. Below each the names other files use most, and how many more it has." % (len(self.files), len(groups))
        left = LIMIT - len(head) - sum(len(r[0]) + 14 for r in rows)
        more = True
        while more and left > 0:   # one name each in turn, so that every module shows something
            more = False
            for r in rows:
                if r[2] < min(len(r[1]), 30) and len(r[1][r[2]]) + 2 <= left:
                    left -= len(r[1][r[2]]) + 2
                    r[2] += 1
                    more = True
        print(head)
        size = len(head)
        for i, (line, names, shown, count) in enumerate(rows):
            if names:
                rest = count - shown
                line += "\n  " + ", ".join(names[:shown]) + ("%s+%d" % (" " if shown else "", rest) if rest else "")
            if size + len(line) > LIMIT:
                print("(%d more modules: see the folder list of the project)" % (len(rows) - i))
                break
            size += len(line) + 1
            print(line)

    @staticmethod
    def short(modules):
        """{module: the shortest end of its path that no other module's path ends with}"""
        ends = {}
        for m in modules:
            parts = m.split("/")
            for i in range(len(parts)):
                ends.setdefault("/".join(parts[i:]), []).append(m)
        return {m: min((e for e, of in ends.items() if of == [m]), key=len, default=m) for m in modules}

    def folder(self, path):
        path = path[2:] if path.startswith("./") else path
        path = path.rstrip("/")
        inside = [f for f in self.files if f == path or f.startswith(path + "/")]
        if not inside:
            print("project-map: no source file under %s" % path, file=sys.stderr)
            return 1
        for f in inside:
            users = {u for (home, _), us in self.wanted.items() if home == f for u in us} | {u for u, to in self.uses.items() if f in to}
            # an extension of the project's own type declares no name to look for: say nothing, not "used by 0"
            print("%s: %d lines" % (f, self.lines[f]) + (", used by %d files" % len(users) if users or self.names[f] else ""))
            for ty in self.files[f].types:
                fns = [fn.name for fn in self.files[f].fns if fn.owner is ty and fn.name != "(closure)"]
                print("  %d %s%s%s" % (ty.line, "extension of " if ty.extends else "", ty.name, ": " + ", ".join(dict.fromkeys(fns)) if fns else ""))
            free = ["%d %s()" % (fn.line, fn.name) for fn in self.files[f].fns if fn.free and fn.name != "(closure)"]
            if free:
                print("  " + ", ".join(free))
        return 0


def main():
    cfg = json.loads(sys.argv[1])
    m = Map(cfg)
    for text in m.audit.found.get("UNREAD", []):
        print("project-map: not on the map: %s" % text, file=sys.stderr)
    if not m.files:
        print("project-map: no source file under \"src\" of .claude/paths.json", file=sys.stderr)
        return 1
    if len(sys.argv) > 2 and sys.argv[2]:
        return m.folder(sys.argv[2])
    m.overview([g for g in cfg.get("modules") or [] if isinstance(g, str)])
    return 0


if __name__ == "__main__":
    sys.exit(main())
