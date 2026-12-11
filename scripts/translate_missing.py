#!/usr/bin/env python3
"""export DIR: DIR/missing.json (English entries some translation lacks) and DIR/obsolete.json (keys no longer in English).
import DIR LANG...: add DIR/LANG.json to Resources/Localization/LANG.lproj, drop obsolete keys, then check that language.
JSON keys are prefixed by table: "Localizable.strings:KEY", "Localizable.stringsdict:KEY" (value {one, other}), "InfoPlist.strings:KEY", "ServicesMenu.strings:KEY".
Set TRANSLATE_LOCALIZATION to work on a copy of Resources/Localization."""
import glob, importlib.util, json, os, plistlib, sys

spec = importlib.util.spec_from_file_location("strings_py", os.path.join(os.path.dirname(os.path.abspath(__file__)), "strings.py"))
s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)
LOCALIZATION = os.environ.get("TRANSLATE_LOCALIZATION", s.LOCALIZATION)
EN = os.path.join(LOCALIZATION, "en.lproj")
STRINGS, DICT = "Localizable.strings", "Localizable.stringsdict"
REFERENCE = "es"


def english():
    """Every English entry as {"Table:key": English text, or {one, other} for a plural}."""
    strings, plurals = s.read(EN)
    items = {f"{STRINGS}:{k}": k for k in strings}
    items |= {f"{DICT}:{k}": {f: plurals[k]["count"][f] for f in ("one", "other")} for k in plurals}
    for table in s.PLIST_TABLES:
        items |= {f"{table}:{k}": v for k, v in s.parse(os.path.join(EN, table)).items()}
    return items


def present(folder):
    strings, plurals = s.read(folder)
    keys = {f"{STRINGS}:{k}" for k in strings} | {f"{DICT}:{k}" for k in plurals}
    for table in s.PLIST_TABLES:
        keys |= {f"{table}:{k}" for k in s.parse(os.path.join(folder, table))}
    return keys


def folders():
    return {os.path.basename(f).removesuffix(".lproj"): f for f in sorted(glob.glob(os.path.join(LOCALIZATION, "*.lproj"))) if f != EN}


def export(out):
    en, found = english(), {name: present(f) for name, f in folders().items()}
    reference = found[REFERENCE]
    for name, keys in found.items():
        if keys != reference:
            print(f"{name} differs from {REFERENCE}: {len(set(en) - keys - (set(en) - reference))} missing here only, "
                  f"{len(set(en) - reference - (set(en) - keys))} missing in {REFERENCE} only, "
                  f"{len(keys - set(en) - (reference - set(en)))} obsolete here only, {len(reference - set(en) - (keys - set(en)))} obsolete in {REFERENCE} only")
    missing = {k: en[k] for k in sorted(set(en) - reference)}
    obsolete = sorted(reference - set(en))
    os.makedirs(out, exist_ok=True)
    for name, data in (("missing.json", missing), ("obsolete.json", obsolete)):
        with open(os.path.join(out, name), "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=0)
    characters = sum(len(v) if isinstance(v, str) else len(v["one"]) + len(v["other"]) for v in missing.values())
    print(f"{len(missing)} missing, {len(obsolete)} obsolete, {characters} English characters to translate; {len(found)} languages, all equal to {REFERENCE}: {all(k == reference for k in found.values())}")


def write(folder, strings, plurals, tables):
    for name, table in [(STRINGS, strings), *tables.items()]:
        with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
            f.writelines(f"{s.quoted(k)} = {s.quoted(table[k])};\n" for k in sorted(table))
    with open(os.path.join(folder, DICT), "wb") as f:
        plistlib.dump(plurals, f)


def add(language, out):
    folder = folders().get(language)
    if not folder:
        return [f"{language}: no such .lproj"]
    path = os.path.join(out, f"{language}.json")
    try:
        with open(path, encoding="utf-8") as f:
            done = json.load(f)
    except (OSError, ValueError) as error:
        return [f"{language}: cannot read {path}: {error}"]
    en = english()
    unknown = sorted(set(done) - set(en))
    if unknown:
        return [f"{language}: {len(unknown)} keys are not English entries, first {unknown[:3]}"]
    bad = [k for k, v in done.items() if not (isinstance(v, dict) and all(isinstance(x, str) for x in v.values()) if k.startswith(DICT) else isinstance(v, str))]
    if bad:
        return [f"{language}: wrong value type for {bad[:3]}"]
    strings, plurals = s.read(folder)
    tables = {t: s.parse(os.path.join(folder, t)) for t in s.PLIST_TABLES}
    english_plurals = s.read(EN)[1]
    for key, value in done.items():
        table, name = key.split(":", 1)
        if table == STRINGS:
            strings[name] = value
        elif table == DICT:
            entry = dict(english_plurals[name])
            entry["count"] = {k: v for k, v in entry["count"].items() if k.startswith("NSString")} | value
            plurals[name] = entry
        else:
            tables[table][name] = value
    for name in set(strings) - {k.split(":", 1)[1] for k in en if k.startswith(STRINGS)}:
        del strings[name]
    for name in set(plurals) - set(english_plurals):
        del plurals[name]
    for table, entries in tables.items():
        for name in set(entries) - {k.split(":", 1)[1] for k in en if k.startswith(table)}:
            del entries[name]
    write(folder, strings, plurals, tables)
    english_strings = s.read(EN)[0]
    return s.check_language(folder, set(english_strings), s.plural_pairs(), {t: s.parse(os.path.join(EN, t)) for t in s.PLIST_TABLES})


if __name__ == "__main__":
    command, out, *languages = sys.argv[1:]
    if command == "export":
        export(out)
    else:
        problems = [p for language in languages for p in add(language, out)]
        print("\n".join(problems) or f"OK: {', '.join(languages)}")
        sys.exit(bool(problems))
