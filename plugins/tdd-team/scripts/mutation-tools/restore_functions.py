"""Give functions of muter's mutated copy their own code back. device-run calls it when the copy does not compile.

    restore_functions.py COPY ORIGINAL PLANNED LINE...

Swift often reports an error in a SwiftUI body on the function or on the stack around it, so no single mutant can be
blamed. Then the function around each LINE of COPY goes back to what ORIGINAL has, and with it, at no loss, every other
function of the file that holds none of the PLANNED mutants (their numbers, joined by commas): those would not be tested.
Prints one line for each mutant that is gone: its number, a tab, the function.
Exit 0 when something changed, 1 when nothing could be put back; COPY is then as it was.
"""
import os
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), ".."))
import code_scan as cs  # noqa: E402

MUTANT = re.compile(r"activeMutant == (\d+)")


class Part:
    """A function that is in no other one: its lines, and what else stands on the first and the last of them."""
    def __init__(self, sc, fn):
        self.name, self.first, self.last = fn.name, fn.line, fn.end
        self.key = (fn.owner.name if fn.owner else "", fn.name)
        self.beside = ([t.text for t in sc.toks[:fn.start] if t.line == fn.line], [t.text for t in sc.toks[fn.stop + 1:] if t.line == fn.end])


def parts(text):
    sc = cs.Scanner(text, "swift")
    sc.scan()
    found, stop = [], -1
    for fn in sorted(sc.fns, key=lambda f: f.start):
        if fn.start > stop:
            stop = fn.stop
            found.append(Part(sc, fn))
    return found


def pairs(copy, original):
    """Each function of the copy with the one it was made from; only names that both have equally often."""
    of = {}
    for side, found in enumerate((copy, original)):
        for p in found:
            of.setdefault(p.key, ([], []))[side].append(p)
    for mine, theirs in of.values():
        if len(mine) == len(theirs):
            for a, b in zip(mine, theirs):
                if a.beside == b.beside:
                    yield a, b


def main(copy, original, planned, *at):
    new, old = cs.read(copy), cs.read(original)
    planned, at = set(planned.split(",")), [int(n) for n in at]
    lines, before = new.split("\n"), old.split("\n")
    gone = []
    for a, b in sorted(pairs(parts(new), parts(old)), key=lambda p: -p[0].first):   # from the end: the lines above stay where they are
        ids = MUTANT.findall("\n".join(lines[a.first - 1:a.last]))
        if ids and (not planned & set(ids) or any(a.first <= n <= a.last for n in at)):
            lines[a.first - 1:a.last] = before[b.first - 1:b.last]
            gone += [(i, a.name) for i in dict.fromkeys(ids)]
    if not gone:
        return 1
    with open(copy, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    for i, name in gone:
        print("%s\t%s" % (i, name))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (cs.ScanError, OSError, ValueError, StopIteration) as e:
        print("restore_functions: %s" % e, file=sys.stderr)
        sys.exit(1)
