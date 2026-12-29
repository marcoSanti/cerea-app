#!/usr/bin/env python3
"""Keeps Mac/Localizable.xcstrings in step with the L("…") calls under Mac/.

Every user-facing string of the Mac app goes through L(), so the catalog lists them all and a
translation (Italian next) only has to fill it in. Translations already there are kept.
Run it after changing a string; --check fails when the catalog is out of date.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOG = ROOT / "Mac" / "Localizable.xcstrings"
CALL = re.compile(r'(?<![A-Za-z0-9_])L\("')


def literals(source):
    """The string literals passed to L(), with each interpolation as its format specifier."""
    for match in CALL.finditer(source):
        i, out = match.end(), []
        while source[i] != '"':
            if source.startswith("\\(", i):
                depth, j = 1, i + 2
                while depth:
                    depth += {"(": 1, ")": -1}.get(source[j], 0)
                    j += 1
                expression = source[i + 2:j - 1]
                number = re.search(r"(\.count$|index$|index \+ 1$|^on$|seconds$|^\$0$|failedPairs$|version\.number$|^count$|^versions$|\.dropped$|shownLimit$|state\.pages?$|state\.matches$|^(at|state\.match) \+ 1$)", expression)
                out.append("%lld" if number else "%@")
                i = j
            elif source[i] == "\\":
                out.append({"n": "\n", "t": "\t"}.get(source[i + 1], source[i + 1]))
                i += 2
            else:
                out.append("%%" if source[i] == "%" else source[i])
                i += 1
        yield "".join(out)


def main():
    keys = set()
    for path in sorted((ROOT / "Mac").rglob("*.swift")):
        keys.update(literals(path.read_text()))
    old = json.loads(CATALOG.read_text())["strings"] if CATALOG.exists() else {}
    catalog = {"sourceLanguage": "en", "strings": {k: old.get(k, {}) for k in sorted(keys)}, "version": "1.0"}
    text = json.dumps(catalog, indent=2, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not CATALOG.exists() or CATALOG.read_text() != text:
            sys.exit("Mac/Localizable.xcstrings is out of date: run scripts/strings.py")
    else:
        CATALOG.write_text(text)
        print(f"{len(keys)} strings")


if __name__ == "__main__":
    main()
