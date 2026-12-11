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
extra("%lld other people keep their credit", "other person keeps their credit", "other people keep their credit")
extra("%lld co-author lines to remove", "co-author line to remove", "co-author lines to remove")
extra("%lld co-author, %lld footer lines to remove", "%1$lld co-author, %2$lld footer line to remove",
      "%1$lld co-author, %2$lld footer lines to remove", counted=2)
extra("%lld Co-Authored-By trailers remain from AI tools or you", "%lld Co-Authored-By trailer remains from AI tools or you")
extra('%lld "Generated with" footer lines remain', '%lld "Generated with" footer line remains')
extra("%lld copies on this Mac: %@. Add the one you mean with Add Repositories.",
      "%1$lld copy on this Mac: %2$@. Add the one you mean with Add Repositories.",
      "%1$lld copies on this Mac: %2$@. Add the one you mean with Add Repositories.")
extra("Undo puts every branch and tag back as they were before the clean on %@. It's kept for %lld days.",
      "Undo puts every branch and tag back as they were before the clean on %1$@. It's kept for %2$lld day.",
      "Undo puts every branch and tag back as they were before the clean on %1$@. It's kept for %2$lld days.", counted=2)
extra("After a clean, Undo is available here for %lld days.", "After a clean, Undo is available here for %lld day.")
extra("There's no undo point from the last %lld days.", "There's no undo point from the last %lld day.")
extra("Newest %lld per repository", "Newest %lld per repository")
for ref in ("Branch", "Tag"):
    for change in ("created", "moved"):
        extra(f"{ref} %@: {change} since the clean, %lld commits not in the undo point",
              f"{ref} %1$@: {change} since the clean, %2$lld commit not in the undo point",
              f"{ref} %1$@: {change} since the clean, %2$lld commits not in the undo point", counted=2)
extra("Run %lld Repositories?", "Run %lld Repository?")
extra("%@, %lld ready", "%1$@, %2$lld ready", "%1$@, %2$lld ready", counted=2)
extra("Showing the newest %lld.", "Showing the newest %lld.")
extra("%lld AI lines left", "%lld AI line left")
extra("%lld percent", "%lld percent")
extra("%lld percent of commits involved AI tools: %@", "%1$lld percent of commits involved AI tools: %2$@",
      "%1$lld percent of commits involved AI tools: %2$@")
extra("and %lld more", "and %lld more")
extra("…and %lld more.", "…and %lld more.")
extra("…and %lld more (see the console).", "…and %lld more (see the console).")
extra("%@ and %lld more", "%1$@ and %2$lld more", "%1$@ and %2$lld more", counted=2)
extra("The test copy differs: %@ and %lld more", "The test copy differs: %1$@ and %2$lld more",
      "The test copy differs: %1$@ and %2$lld more", counted=2)

# The languages a translation may be added for, and the plural categories CLDR gives each.
CATEGORIES = {language: set(forms.split()) for forms, languages in (
    ("other", "ja zh-Hans zh-Hant ko id vi th"),
    ("one other", "en de nl tr hi hu el da sv nb fi"),
    ("one many other", "es fr it pt-BR pt-PT"),
    ("one two other", "he"),
    ("one few other", "ro"),
    ("one few many other", "ru uk pl cs sk"),
    ("zero one two few many other", "ar"),
) for language in languages.split()}
# Info.plist text is localized by file name, not through Localizable.strings.
PLIST_TABLES = ("InfoPlist.strings", "ServicesMenu.strings")
SPECIFIER = re.compile(r"%(?:(\d+)\$)?(%|@|lld|llu|ld|lu|lf|d|u|f)")
# What a translation must carry over unchanged (or, for Markdown, in the same number).
TOKENS = [re.compile(p, re.M) for p in (
    r"\*\*", r"`[^`]*`", r"^## ", r"\|", r"\n\n", r"\*\*\*REMOVED\*\*\*",
    r"(?<![\w-])--[a-z][a-z-]*", r"~/[\w./-]*\w", r"\.mailmap\b", r"\.DS_Store\b", r"\bnode_modules\b",
    r"\bgit (?:config|fsck|log|stash|rebase|worktree|merge|update-ref|filter-repo|shortlog|reset|fetch|apply)\b", r"\borigin/", r"\bgh auth login\b",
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


def stray_percent(s):
    """A % that is neither %% nor a specifier the app formats with (%s, %.2f, %n, a lone "100 %"): a crash or garbage."""
    return "%" in SPECIFIER.sub("", s)


def check_plural(language, key, english, entry):
    """Problems with one stringsdict entry. `english` is (counted argument, one, other)."""
    counted, _, english_other = english
    format_key = entry.get("NSStringLocalizedFormatKey", "")
    variables = {name: value for name, value in entry.items() if isinstance(value, dict)}
    problems, referenced, position = [], {}, 0
    for number, name, kind in re.findall(r"%(?:(\d+)\$)?(?:#@(\w+)@|(%|@|lld|llu|ld|lu|lf|d|u|f))", format_key):
        if kind == "%":
            continue
        position += 1
        if name:
            referenced[int(number) if number else position] = name
    if referenced.get(counted) not in variables:
        problems.append(f"NSStringLocalizedFormatKey needs a variable at argument {counted}: {format_key!r}")
    problems += [f"NSStringLocalizedFormatKey names a missing variable {name!r}" for name in referenced.values() if name not in variables]
    outside = re.sub(r"%(\d+\$)?#@\w+@", "", format_key)
    texts, used = [outside], specifiers(outside)
    for name, variable in variables.items():
        if variable.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType":
            problems.append(f"{name} needs NSStringFormatSpecTypeKey = NSStringPluralRuleType")
        if variable.get("NSStringFormatValueTypeKey") != "lld":
            problems.append(f"{name} needs NSStringFormatValueTypeKey = lld")
        missing = CATEGORIES[language] - set(variable)
        if missing:
            problems.append(f"{name} is missing the {', '.join(sorted(missing))} form")
        for form, value in variable.items():
            if form in ("zero", "one", "two", "few", "many", "other"):
                texts.append(value)
                if form == "other":
                    used.update(specifiers(value))
    allowed = specifiers(key)
    # A form may leave the number out ("one file"), but may not add or retype an argument.
    if any(allowed.get(i) != kind for text in texts for i, kind in specifiers(text).items()) or any(
            used.get(i) != kind for i, kind in specifiers(english_other).items()):
        problems.append("format specifiers differ")
    problems += [f"stray % in {text!r}" for text in texts if stray_percent(text)]
    problems += [f"stray backslash in {text!r}" for text in texts if "\\" in text]
    return problems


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
    language = name.removesuffix(".lproj")
    if language not in CATEGORIES:
        return [f"{name}: not a supported language; add its plural categories to CATEGORIES"]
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
        if SPECIFIER.search(key) and stray_percent(value):
            problems.append(f"{name}: stray % in {key!r}: {value!r}")
        if specifiers(value) != specifiers(key):
            problems.append(f"{name}: format specifiers differ in {key!r}: {value!r}")
        # A doubly escaped quote or newline from a translator shows on screen as a backslash.
        if value.count("\\") > key.count("\\"):
            problems.append(f"{name}: stray backslash in {key!r}: {value!r}")
        if tokens(value) != tokens(key):
            problems.append(f"{name}: Markdown or command text differs in {key!r}: {value!r}")
    for key in sorted(set(plurals) & set(plural_entries)):
        problems += [f"{name}: plural {key!r}: {p}" for p in check_plural(language, key, plurals[key], plural_entries[key])]
    return problems


def self_test():
    """The checker itself: a faithful translation passes; each way of breaking one doesn't."""
    keys = {"Move %1$@ to %2$@", "Run **Clean** with git stash", "%lld of %lld", "Reset to %@"}
    plurals = {"%@: %lld files": (2, "%1$@: %2$lld file", "%1$@: %2$lld files")}
    tables = {"ServicesMenu.strings": {"Clean": "Clean"}}
    good = {"Move %1$@ to %2$@": "%2$@ <- %1$@", "Run **Clean** with git stash": "git stash: **X**",
            "%lld of %lld": "%lld / %lld", "Reset to %@": "100 %% %@"}
    broken = {
        "missing key": {k: v for k, v in good.items() if k != "%lld of %lld"},
        "dropped placeholder": {**good, "%lld of %lld": "%lld"},
        "retyped placeholder": {**good, "%lld of %lld": "%lld / %@"},
        "lost Markdown": {**good, "Run **Clean** with git stash": "git stash: X"},
        "translated command": {**good, "Run **Clean** with git stash": "git cache: **X**"},
        **{f"stray percent {bad!r}": {**good, "Reset to %@": bad} for bad in ("%@ %s", "%@ %2$s", "%@ %.2f", "%@ %n", "100 % %@")},
    }
    form = "%1$@: %2$lld x"
    variable = {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
                "one": form, "few": form, "many": form, "other": form}
    entry = {"NSStringLocalizedFormatKey": "%2$#@c@", "c": variable}
    broken_plurals = {
        "missing category": {**entry, "c": {k: v for k, v in variable.items() if k != "few"}},
        "missing variable": {**entry, "NSStringLocalizedFormatKey": "%2$#@d@"},
        "wrong argument position": {**entry, "NSStringLocalizedFormatKey": "%#@c@"},
        "missing spec type": {**entry, "c": {k: v for k, v in variable.items() if k != "NSStringFormatSpecTypeKey"}},
        "wrong value type": {**entry, "c": {**variable, "NSStringFormatValueTypeKey": "d"}},
        "dropped argument": {**entry, "c": {**variable, "other": "%2$lld x"}},
        "stray percent": {**entry, "c": {**variable, "few": form + " %s"}},
    }
    with tempfile.TemporaryDirectory() as tmp:
        def problems(strings=good, plural=entry, menu={"Clean": "x"}, language="ru"):
            folder = os.path.join(tmp, f"{language}.lproj")
            os.makedirs(folder, exist_ok=True)
            for name, table in (("Localizable.strings", strings), ("ServicesMenu.strings", menu)):
                with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
                    f.writelines(f"{quoted(k)} = {quoted(v)};\n" for k, v in table.items())
            with open(os.path.join(folder, "Localizable.stringsdict"), "wb") as f:
                plistlib.dump({"%@: %lld files": plural}, f)
            return check_language(folder, keys, plurals, tables)
        assert problems() == [], problems()
        for what, strings in broken.items():
            assert problems(strings), f"the checker accepted a {what}"
        for what, plural in broken_plurals.items():
            assert problems(plural=plural), f"the checker accepted a plural with a {what}"
        assert problems(menu={}), "the checker accepted a missing Services menu title"
        assert problems(language="xx"), "the checker accepted an unsupported language"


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
