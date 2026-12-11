#!/usr/bin/env python3
"""export DIR: the English strings as numbered JSON parts for a translator.
import DIR LANG...: build Resources/Localization/LANG.lproj from DIR/LANG.partN.json, then run scripts/strings.py --check."""
import glob, importlib.util, json, os, plistlib, sys

spec = importlib.util.spec_from_file_location("strings_py", os.path.join(os.path.dirname(os.path.abspath(__file__)), "strings.py"))
s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)
EN = os.path.join(s.LOCALIZATION, "en.lproj")
TABLES = ("InfoPlist.strings", "ServicesMenu.strings")


def numbered():
    strings, plurals = s.read(EN)
    items = [(f"s{i}", "s", k, strings[k]) for i, k in enumerate(sorted(strings))]
    items += [(f"p{i}", "p", k, {f: plurals[k]["count"][f] for f in ("one", "other")}) for i, k in enumerate(sorted(plurals))]
    for table in TABLES:
        for k, v in sorted(s.parse(os.path.join(EN, table)).items()):
            items.append((f"t{sum(i[1] == 't' for i in items)}", "t", (table, k), v))
    return items


def export(out, size=16000):
    os.makedirs(out, exist_ok=True)
    parts, used = [{}], 0
    for ident, _, _, english in numbered():
        n = len(json.dumps(english, ensure_ascii=False))
        if used + n > size and parts[-1]:
            parts.append({})
            used = 0
        parts[-1][ident] = english
        used += n
    for i, part in enumerate(parts, 1):
        with open(os.path.join(out, f"en.part{i}.json"), "w", encoding="utf-8") as f:
            json.dump(part, f, ensure_ascii=False, indent=0)
    print(f"{len(parts)} parts, {sum(map(len, parts))} entries")


def load(out, language):
    done = {}
    for path in glob.glob(os.path.join(out, f"{language}.part*.json")):
        with open(path, encoding="utf-8") as f:
            done.update(json.load(f))
    return done


def build(out, language):
    done, items = load(out, language), numbered()
    missing = [i for i, *_ in items if i not in done]
    if missing:
        return [f"{language}: {len(missing)} entries not translated, first {missing[:5]}"]
    english_plurals = s.read(EN)[1]
    strings, plurals, tables = {}, {}, {t: {} for t in TABLES}
    for ident, kind, key, _ in items:
        if kind == "s":
            strings[key] = done[ident]
        elif kind == "p":
            entry = dict(english_plurals[key])
            entry["count"] = {k: v for k, v in entry["count"].items() if k.startswith("NSString")} | done[ident]
            plurals[key] = entry
        else:
            tables[key[0]][key[1]] = done[ident]
    folder = os.path.join(s.LOCALIZATION, f"{language}.lproj")
    os.makedirs(folder, exist_ok=True)
    for name, table in [("Localizable.strings", strings), *tables.items()]:
        with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
            f.writelines(f"{s.quoted(k)} = {s.quoted(v)};\n" for k, v in table.items())
    with open(os.path.join(folder, "Localizable.stringsdict"), "wb") as f:
        plistlib.dump(plurals, f)
    keys, en_plural_keys = set(s.read(EN)[0]), s.plural_pairs()
    en_tables = {t: s.parse(os.path.join(EN, t)) for t in TABLES}
    return s.check_language(folder, keys, en_plural_keys, en_tables)


if __name__ == "__main__":
    command, out, *languages = sys.argv[1:]
    if command == "export":
        export(out)
    else:
        problems = [p for language in languages for p in build(out, language)]
        print("\n".join(problems) or f"OK: {', '.join(languages)}")
        sys.exit(bool(problems))
