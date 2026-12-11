#!/usr/bin/env python3
"""Localizable strings. Without arguments, rewrites Resources/Localization/en.lproj from the keys the code uses.
--check verifies en.lproj is current and every other .lproj has the same keys, format specifiers, and code tokens.
The keys come from a full compile with -emit-localized-strings, so a literal SwiftUI treats as text can't be missed."""
import collections, glob, json, os, plistlib, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCALIZATION = os.path.join(ROOT, "Resources", "Localization")
# Plural keys written with String(localized:) rather than the plural() helper: key -> (which argument is counted, one, other).
EXTRA_PLURALS = {}


def extra(key, one, other=None, counted=1):
    EXTRA_PLURALS[key] = (counted, one, other or key)


extra("about %lld minutes", "about %lld minute")
extra("about %lld hours", "about %lld hour")
extra("Run Finished: %lld Repositories Need You", "Run Finished: %lld Repository Needs You")
extra("of %lld commits become yours", "of %lld commit becomes yours")
extra("None of your %lld descriptions and comments in %@ has an AI co-author line or footer.",
      "None of your %1$lld description or comment in %2$@ has an AI co-author line or footer.",
      "None of your %1$lld descriptions and comments in %2$@ has an AI co-author line or footer.")
extra("%lld commits on %@ will count toward your contribution graph.",
      "%1$lld commit on %2$@ will count toward your contribution graph.",
      "%1$lld commits on %2$@ will count toward your contribution graph.")
extra("%@ isn't a verified address on your GitHub account, so %lld commits on %@ won't show on your contribution graph. Add it in GitHub's email settings.",
      "%1$@ isn't a verified address on your GitHub account, so %2$lld commit on %3$@ won't show on your contribution graph. Add it in GitHub's email settings.",
      "%1$@ isn't a verified address on your GitHub account, so %2$lld commits on %3$@ won't show on your contribution graph. Add it in GitHub's email settings.", counted=2)
extra("%lld commits on %@ will be yours. They count toward your contribution graph if %@ is a verified address on your GitHub account.",
      "%1$lld commit on %2$@ will be yours. It counts toward your contribution graph if %3$@ is a verified address on your GitHub account.",
      "%1$lld commits on %2$@ will be yours. They count toward your contribution graph if %3$@ is a verified address on your GitHub account.")
extra("%lld%% of %lld commits had an AI tool as author, co-author, or footer",
      "%1$lld%% of %2$lld commit had an AI tool as author, co-author, or footer",
      "%1$lld%% of %2$lld commits had an AI tool as author, co-author, or footer", counted=2)
# Info.plist text is localized by file name, not through Localizable.strings.
PLIST_TABLES = ("InfoPlist.strings", "ServicesMenu.strings")
SPECIFIER = re.compile(r"%(?:(\d+)\$)?(%|@|lld|llu|ld|lu|lf|d|u|f)")
# What a translation must carry over unchanged (or, for Markdown, in the same number).
TOKENS = [re.compile(p, re.M) for p in (
    r"\*\*", r"`[^`]*`", r"^## ", r"\|", r"\n\n", r"\*\*\*REMOVED\*\*\*",
    r"(?<![\w-])--[a-z][a-z-]*", r"~/[\w./-]*\w", r"\.mailmap\b", r"\.DS_Store\b", r"\bnode_modules\b",
    r"\bgit (?:config|fsck|log|stash|rebase|worktree|merge|update-ref|filter-repo|shortlog)\b", r"\bgh auth login\b",
    r"\bxcode-select\b", r"\brepozest\b", r"\buser\.signingkey\b", r"\bcore\.hooksPath\b", r"\bgithub_pat_|\bghp_",
    r"scripts/build\.sh", r"<[^<>\n]+@[^<>\n]+>", r"[\w.+-]+@example\.com",
)]


def specifiers(s):
    """{argument position: type}; unnumbered ones count up in order."""
    found, next_position = {}, 1
    for position, kind in SPECIFIER.findall(s):
        if kind == "%":
            continue
        found[int(position) if position else next_position] = kind
        next_position += 1
    return found


def tokens(s):
    return collections.Counter((p.pattern, m) for p in TOKENS for m in p.findall(s))


def compiled_keys():
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "strings")
        os.mkdir(out)
        build = subprocess.run(
            ["swift", "build", "--package-path", ROOT, "--scratch-path", os.path.join(tmp, "build"),
             "-Xswiftc", "-emit-localized-strings", "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", out],
            capture_output=True, text=True)
        if build.returncode:
            sys.exit(build.stdout + build.stderr)
        keys = set()
        for path in glob.glob(os.path.join(out, "*.stringsdata")):
            with open(path, encoding="utf-8") as f:
                for entries in json.load(f).get("tables", {}).values():
                    keys.update(e["key"] for e in entries)
        return keys


def plural_pairs():
    """Every (one, many) given to plural(), as the key it looks up -> its English forms."""
    argument = r"(?:[^()\"]|\((?:[^()]|\([^()]*\))*\))*?"
    call = re.compile(r"\bplural\(" + argument + r",\s*\"([^\"\\]*)\",\s*\"([^\"\\]*)\"")
    plurals = {}
    for path in glob.glob(os.path.join(ROOT, "Sources", "*", "*.swift")):
        with open(path, encoding="utf-8") as f:
            for one, many in call.findall(f.read()):
                key, forms = f"%lld {many}", (f"%lld {one}", f"%lld {many}")
                if plurals.setdefault(key, forms) != forms:
                    sys.exit(f"Two singular forms for the plural key {key!r}: {plurals[key][0]!r} and {forms[0]!r}")
    plurals = {key: (1, one, other) for key, (one, other) in plurals.items()}
    return {**plurals, **EXTRA_PLURALS}


def plist_tables():
    """The English InfoPlist and ServicesMenu strings, from Info.plist."""
    with open(os.path.join(ROOT, "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    return {"InfoPlist.strings": {k: v for k, v in info.items() if k.endswith("UsageDescription")},
            "ServicesMenu.strings": {s["NSMenuItem"]["default"]: s["NSMenuItem"]["default"] for s in info.get("NSServices", [])}}


def quoted(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def write_english(keys, plurals, tables):
    folder = os.path.join(LOCALIZATION, "en.lproj")
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "Localizable.strings"), "w", encoding="utf-8") as f:
        f.write("/* Generated by scripts/strings.py: the key is the English text. */\n")
        f.writelines(f"{quoted(k)} = {quoted(k)};\n" for k in sorted(keys))
    for name, table in tables.items():
        with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
            f.write("/* Generated by scripts/strings.py from Info.plist. */\n")
            f.writelines(f"{quoted(k)} = {quoted(v)};\n" for k, v in table.items())
    entries = {key: {"NSStringLocalizedFormatKey": "%#@count@" if counted == 1 else f"%{counted}$#@count@",
                     "count": {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
                               "one": one, "other": other}}
               for key, (counted, one, other) in plurals.items()}
    with open(os.path.join(folder, "Localizable.stringsdict"), "wb") as f:
        plistlib.dump(entries, f)


def parse(path):
    """plutil reads the old-style .strings format."""
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", path], capture_output=True, text=True)
    if out.returncode:
        raise ValueError(out.stdout + out.stderr)
    return json.loads(out.stdout)


def read(folder):
    """(strings, stringsdict) of one .lproj."""
    with open(os.path.join(folder, "Localizable.stringsdict"), "rb") as f:
        return parse(os.path.join(folder, "Localizable.strings")), plistlib.load(f)


def check_language(folder, keys, plurals, tables):
    name = os.path.basename(folder)
    try:
        strings, plural_entries = read(folder)
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        return [f"{name}: unreadable: {error}"]
    problems = []
    for label, have, want in (("Localizable.strings", set(strings), keys), ("Localizable.stringsdict", set(plural_entries), set(plurals))):
        problems += [f"{name}/{label}: missing {k!r}" for k in sorted(want - have)]
        problems += [f"{name}/{label}: unknown {k!r}" for k in sorted(have - want)]
    for table, english in tables.items():
        try:
            have = set(parse(os.path.join(folder, table)))
        except (OSError, ValueError) as error:
            problems.append(f"{name}: unreadable: {error}")
            continue
        problems += [f"{name}/{table}: missing {k!r}" for k in sorted(set(english) - have)]
        problems += [f"{name}/{table}: unknown {k!r}" for k in sorted(have - set(english))]
    for key in sorted(keys & set(strings)):
        value = strings[key]
        if specifiers(value) != specifiers(key):
            problems.append(f"{name}: format specifiers differ in {key!r}: {value!r}")
        if tokens(value) != tokens(key):
            problems.append(f"{name}: Markdown or command text differs in {key!r}: {value!r}")
    for key in sorted(set(plurals) & set(plural_entries)):
        entry = plural_entries[key]
        variables = [v for v in entry.values() if isinstance(v, dict)]
        forms = {k: v for variable in variables for k, v in variable.items() if k in ("zero", "one", "two", "few", "many", "other")}
        if "other" not in forms or not re.search(r"%(\d+\$)?#@", entry.get("NSStringLocalizedFormatKey", "")):
            problems.append(f"{name}: plural {key!r} needs NSStringLocalizedFormatKey and an 'other' form")
        for form, value in forms.items():
            # A form may leave the number out ("one file"), but may not add or retype an argument.
            allowed, got = specifiers(key), specifiers(value)
            if any(allowed.get(i) != kind for i, kind in got.items()) or (form == "other" and got != allowed):
                problems.append(f"{name}: format specifiers differ in plural {key!r} ({form}): {value!r}")
    return problems


def self_test():
    """The checker itself: a faithful translation passes; a missing key or a broken placeholder doesn't."""
    keys = {"Move %1$@ to %2$@", "Run **Clean** with git stash", "%lld of %lld"}
    plurals = {"%lld files": (1, "%lld file", "%lld files")}
    tables = {"ServicesMenu.strings": {"Clean": "Clean"}}
    good = {"Move %1$@ to %2$@": "%2$@ <- %1$@", "Run **Clean** with git stash": "git stash: **X**", "%lld of %lld": "%lld / %lld"}
    broken = {
        "missing key": {k: v for k, v in good.items() if k != "%lld of %lld"},
        "dropped placeholder": {**good, "%lld of %lld": "%lld"},
        "retyped placeholder": {**good, "%lld of %lld": "%lld / %@"},
        "lost Markdown": {**good, "Run **Clean** with git stash": "git stash: X"},
        "translated command": {**good, "Run **Clean** with git stash": "git cache: **X**"},
    }
    with tempfile.TemporaryDirectory() as tmp:
        def problems(strings, menu={"Clean": "x"}):
            folder = os.path.join(tmp, "xx.lproj")
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "Localizable.strings"), "w", encoding="utf-8") as f:
                f.writelines(f"{quoted(k)} = {quoted(v)};\n" for k, v in strings.items())
            with open(os.path.join(folder, "Localizable.stringsdict"), "wb") as f:
                plistlib.dump({"%lld files": {"NSStringLocalizedFormatKey": "%#@c@", "c": {"one": "x", "other": "%lld x"}}}, f)
            with open(os.path.join(folder, "ServicesMenu.strings"), "w", encoding="utf-8") as f:
                f.writelines(f"{quoted(k)} = {quoted(v)};\n" for k, v in menu.items())
            return check_language(folder, keys, plurals, tables)
        assert problems(good) == [], problems(good)
        for what, strings in broken.items():
            assert problems(strings), f"the checker accepted a {what}"
        assert problems(good, menu={}), "the checker accepted a missing Services menu title"


def main():
    check = sys.argv[1:] == ["--check"]
    if sys.argv[1:] and not check:
        sys.exit("usage: scripts/strings.py [--check]")
    if check:
        self_test()
    plurals, tables, compiled = plural_pairs(), plist_tables(), compiled_keys()
    unused = set(EXTRA_PLURALS) - compiled
    if unused:
        sys.exit(f"EXTRA_PLURALS keys the code no longer uses: {sorted(unused)}")
    keys = compiled - set(plurals)
    if not check:
        write_english(keys, plurals, tables)
    problems = []
    if check:
        english = os.path.join(LOCALIZATION, "en.lproj")
        problems = check_language(english, keys, plurals, tables)
        if not problems:
            strings, entries = read(english)
            stale = [k for k, v in strings.items() if k != v]
            stale += [k for k, (_, one, other) in plurals.items() if (entries[k]["count"]["one"], entries[k]["count"]["other"]) != (one, other)]
            stale += [k for name, table in tables.items() for k, v in parse(os.path.join(english, name)).items() if table[k] != v]
            problems = [f"en.lproj is out of date for {k!r}: run scripts/strings.py" for k in stale]
        for folder in sorted(glob.glob(os.path.join(LOCALIZATION, "*.lproj"))):
            if folder != english:
                problems += check_language(folder, keys, plurals, tables)
    if problems:
        sys.exit("\n".join(problems))
    characters = sum(map(len, keys)) + sum(len(a) + len(b) for _, a, b in plurals.values()) + sum(len(v) for t in tables.values() for v in t.values())
    print(f"{'OK' if check else 'Wrote en.lproj'}: {len(keys)} strings, {len(plurals)} plurals, {characters} English characters")


if __name__ == "__main__":
    main()
