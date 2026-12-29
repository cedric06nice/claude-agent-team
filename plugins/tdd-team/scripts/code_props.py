"""code_props.py: the stored properties and global variables of a file, and what each mention of a name does with it.

For `code-audit dead-code`, on top of code_scan.py. By name, not by type: a name read anywhere counts as read, and whatever
this cannot follow counts as a read too, so a property may be missed but is not blamed for nothing. A mention is no read when it
gives the property a value (`x = 1`, `self.x = x`, `Row(x: 1)`), or means a parameter or local variable of the same name.
"""
OPEN, CLOSE = {"(", "[", "{"}, {")", "]", "}"}
LOCAL = {"swift": {"let", "var"}, "ts": {"let", "var", "const"}, "dart": {"var", "final", "const", "late"}}
MODIFIERS = {"public", "private", "protected", "internal", "static", "readonly", "declare", "abstract", "override", "accessor", "export"}
NOT_A_TYPE = {"return", "await", "yield", "throw", "new", "case", "in", "is", "as", "else", "import", "export", "part", "library", "typedef", "assert", "get", "set",
              "operator", "external", "factory", "class", "mixin", "enum", "extension"}


class Prop:
    def __init__(self, name, tok, owner, marks, exported):
        self.name, self.line, self.at, self.owner, self.marks, self.exported = name, tok.line, tok.at, owner, marks, exported
        self.watched = False   # it has a willSet or didSet


class Names:
    def __init__(self, sc):
        self.sc, self.toks, self.lang = sc, sc.toks, sc.lang
        self.inside, self.end, stack = [], {}, [-1]
        for i, t in enumerate(self.toks):
            if t.kind == "op" and t.text in CLOSE and len(stack) > 1:
                self.end[stack.pop()] = i
            self.inside.append(stack[-1])
            if t.kind == "op" and t.text in OPEN:
                stack.append(i)
        self.bodies = {fn.start for fn in sc.fns}
        self.owners = {ty.at: ty for ty in sc.types}
        self.shadows = {}

    def text(self, i):
        return self.toks[i].text if 0 <= i < len(self.toks) else ""

    def in_function(self, i):
        i = self.inside[i]
        while i >= 0:
            if i in self.bodies:
                return True
            i = self.inside[i]
        return False

    def after(self, i, stop):
        """The first token behind I, in the same bracket, for which STOP holds; the end of the bracket without one."""
        level, last = self.inside[i], self.end.get(self.inside[i], len(self.toks))
        j = i + 1
        while j < last:
            if self.inside[j] == level and stop(j):
                return j
            j += 1
        return last

    # --- declarations -------------------------------------------------------------
    def props(self):
        for i, t in enumerate(self.toks):
            if t.kind != "id" or self.text(i - 1) == ".":
                continue
            level = self.inside[i]
            owner = self.owners.get(level)
            if (level >= 0 and not owner) or self.in_function(i):
                continue
            found = getattr(self, "prop_" + self.lang)(i, owner)
            if found and not found.name.startswith("_") or found and self.lang == "dart" and found.name.strip("_"):
                yield found

    def head(self, i):
        """The words in front of token I that belong to its declaration."""
        words, j = [], i - 1
        while j >= 0 and self.text(j) not in ("}", "{", ";", "=") and len(words) < 30 and (self.inside[j] != self.inside[i] or self.toks[j + 1].text in LOCAL["swift"]
                                                                                       or not self.toks[j + 1].bol or self.toks[j + 1].bol and self.starts(j)):
            words.append(self.text(j))
            j -= 1
        return words

    def starts(self, j):
        """Whether the line that ends with token J is one of attributes or modifiers, which go with the next one."""
        k = j
        while k > 0 and not (self.toks[k].bol and self.inside[k] == self.inside[j]):
            k -= 1
        return self.text(k).startswith("@") or self.text(k) in ("nonisolated", "private", "public", "static")

    def prop_swift(self, i, owner):
        if self.text(i) not in ("let", "var") or i + 1 >= len(self.toks) or self.toks[i + 1].kind not in ("id", "name"):
            return None
        if owner and any(t.text == "protocol" for t in owner.head):
            return None
        stop = self.after(i, lambda j: self.toks[j].bol and self.text(j) not in (".", "?", ":", "=", "{") or self.text(j) in (";", "=", "{"))
        if self.text(stop) == "{" and stop in self.end and self.text(stop + 1) not in ("didSet", "willSet"):
            return None   # a computed one is a function
        found = Prop(self.text(i + 1), self.toks[i + 1], owner, [w for w in self.head(i) if w.startswith("@") or w == "override"], False)
        brace = self.after(i, lambda j: self.toks[j].bol and self.text(j) not in (".", "?", ":", "=", "{") or self.text(j) in (";", "{"))
        found.watched = self.text(brace) == "{" and self.text(brace + 1) in ("didSet", "willSet")
        return found

    def prop_dart(self, i, owner):
        t = self.toks[i]
        if self.text(i - 1) not in ("", ";", "}", "{", ")") or i and self.text(i - 1) == ")" and not t.bol or t.text in NOT_A_TYPE:
            return None
        stop = self.after(i, lambda j: self.text(j) in (";", "=", "=>", "{"))
        words = [j for j in range(i, stop) if self.inside[j] == self.inside[i]]
        texts = [self.text(j) for j in words]
        if self.text(stop) not in (";", "=") or len(words) < 2 or self.toks[words[-1]].kind != "id" or "," in texts or "operator" in texts \
                or ("(" in texts and "Function" not in texts and not texts[0].startswith("@")):
            return None
        return Prop(texts[-1], self.toks[words[-1]], owner, [w for w in texts if w.startswith("@")], False)

    def prop_ts(self, i, owner):
        t = self.toks[i]
        if not owner:
            if t.text in LOCAL["ts"] and i + 1 < len(self.toks) and self.toks[i + 1].kind == "id" and self.text(i + 1) != "enum":
                return Prop(self.text(i + 1), self.toks[i + 1], None, [], self.text(i - 1) == "export")
            return None
        if not any(h.text == "class" for h in owner.head) or t.text in MODIFIERS or not (t.bol or self.text(i - 1) in ("{", ";", "}") or self.text(i - 1) in MODIFIERS):
            return None
        return Prop(t.text, t, owner, [], False) if self.text(i + 1) in (":", "=", ";", "?", "!") else None

    # --- mentions -------------------------------------------------------------------
    def mention(self, i, name):
        """'read', 'set', or None when token I is a declaration or another thing of the same name."""
        t, prev, nxt = self.toks[i].text, self.text(i - 1), self.text(i + 1)
        if t != name:   # $name is a binding, _name the wrapper itself
            return "set" if t[0] == "_" and nxt == "=" else "read"
        member = prev in (".", "?.")
        if prev in ("func", "function", "struct", "class", "enum", "actor", "protocol", "typealias", "interface", "type"):
            return None
        if not member and prev in LOCAL[self.lang] and not self.shorthand(i):
            return None
        if nxt == "=":
            return "set"
        if self.lang == "swift" and nxt in ("+", "-", "*", "/", "%", "??") and self.text(i + 2) == "=" and not self.toks[i + 2].gap:
            return "set"
        level = self.text(self.inside[i]) if self.inside[i] >= 0 else ""
        if nxt == ":" and not member and prev != "?":
            if level == "(" and (prev in ("(", ",") or self.toks[i - 1].kind in ("id", "name") and prev != "case"):
                return "set"
            if self.lang == "ts" and level == "{" and prev in ("{", ",", ";"):
                return "set"
        if self.lang == "dart" and member and self.text(i - 2) == "this" and not self.in_function(i) and nxt in (",", ")", "}"):
            return "set"   # Cart(this.total)
        if member:
            return "read"
        return None if any(a <= i < b for a, b in self.hidden(name)) else "read"

    def shorthand(self, i):
        """`if let name {` reads the property of that name."""
        return self.lang == "swift" and self.text(i + 1) in ("{", ",", "else") and self.toks[i - 1].text in ("let", "var") \
            and (self.inside[i] < 0 or self.text(self.inside[i]) == "{") and self.condition(i - 1) in ("if", "guard", "while")

    def condition(self, i):
        """The word that starts the statement token I is in, when that is if, guard, while, for or case."""
        level, j = self.inside[i], i
        while j >= 0 and self.inside[j] == level:
            if self.text(j) in ("if", "guard", "while", "for", "case") and self.text(j - 1) not in (".", "if", "guard", "while", "for"):
                return self.text(j)
            if self.text(j) in (";", "}") and j != i or self.toks[j].bol and self.text(j - 1) not in (",", "&&", "||", "if", "guard", "while"):
                return None
            j -= 1
            while j >= 0 and self.inside[j] != level and j > level:
                j -= 1
        return None

    def hidden(self, name):
        """The stretches of code in which the bare name means a parameter or a local variable."""
        if name not in self.shadows:
            self.shadows[name] = [s for s in self.find_hidden(name) if s]
        return self.shadows[name]

    def find_hidden(self, name):
        for fn in self.sc.fns:
            first = min([t.at for t in fn.head] or [fn.start])
            for j in range(first, fn.start):
                if self.text(j) == name and self.parameter(j):
                    yield fn.start, fn.stop + 1
        for i, t in enumerate(self.toks):
            if t.text == "{" and self.lang == "swift" and i in self.end and name in self.closure(i):
                yield i, self.end[i]
            if t.text == name and self.in_function(i) and self.text(i - 1) not in (".", "?."):
                yield self.local(i)

    def parameter(self, j):
        if self.inside[j] < 0 or self.text(j - 1) in (".", ":", "="):
            return False
        nxt = self.text(j + 1)
        if self.lang == "swift":
            return nxt == ":" and self.text(self.inside[j]) == "("
        return nxt in (",", ")", ":", "=", "?", "}") and self.text(self.inside[j]) in ("(", "{", "[")

    def closure(self, i):
        """The parameters of the Swift closure that opens at I."""
        names, j = set(), i + 1
        while j < len(self.toks) and j < i + 40:
            t = self.toks[j]
            if t.text == "in" and self.inside[j] == i:
                return names
            if t.text in ("let", "var", "for", "if", "guard", "while", "switch", "return", "{", "=", ";", "}") or t.kind in ("str", "num"):
                return set()
            if t.text == "[" and j in self.end:   # what it captures is read
                j = self.end[j]
            elif t.kind in ("id", "name") and self.text(j - 1) not in (":", ".", "->"):
                names.add(t.text)
            j += 1
        return set()

    def local(self, i):
        """Where the local variable declared at I holds, or None when nothing is declared there."""
        prev, level = self.text(i - 1), self.inside[i]
        block = lambda k: next(((j, self.end[j]) for j in [self.after(k, lambda j: self.text(j) == "{")] if j in self.end), None)
        if self.lang == "swift" and prev == "for" and self.text(i + 1) == "in":
            return block(i)
        typed = self.lang == "dart" and i and self.toks[i - 1].kind == "id" and prev not in NOT_A_TYPE and self.text(i + 1) in ("=", ";")
        if prev not in LOCAL[self.lang] and not typed or self.shorthand(i):
            return None
        if self.lang == "swift":
            at = i
            while self.inside[at] >= 0 and self.text(self.inside[at]) != "{":
                at = self.inside[at]
            word = self.condition(at if at != i else i - 1)
            if word in ("if", "while", "for"):
                return block(at)
            if word == "guard":
                other = block(at)
                return other and (other[1], self.end.get(self.inside[at], len(self.toks)))
            if word == "case":
                return i, self.after(at, lambda j: self.text(j) in ("case", "default"))
            if at != i:
                return None
        if self.lang == "dart":
            start = self.after(i, lambda j: self.text(j - 1) == ";")
        else:
            start = self.after(i, lambda j: self.toks[j].bol and self.toks[j].kind != "op" or self.text(j - 1) == ";")
        return start, self.end.get(level, len(self.toks))
