#!/usr/bin/env python3
"""Manages the app's string catalogs. Every key exists in Ukrainian and English.

  strings.py load FILE.tsv     add or replace many keys: key<TAB>uk<TAB>en, one per line
  strings.py set KEY UK EN     add or replace one key
  strings.py plural KEY --uk ONE FEW MANY OTHER --en ONE OTHER   (use %lld for the number)
  strings.py remove KEY...     delete keys
  strings.py check             every tr("key") in the code exists in both languages with matching placeholders

The part of a key before the first dot picks the table: "today.title" lives in Today.xcstrings.
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FOLDERS = [ROOT / "App/Resources/Strings", ROOT / "ShareExtension/Strings"]
SOURCES = [ROOT / "App", ROOT / "ShareExtension"]
PLACEHOLDER = re.compile(r"%(?:(\d+)\$)?(@|lld|d|[.\d]*f)")


def table_path(key):
    if "." not in key:
        sys.exit(f"Key needs a table prefix: {key}")
    prefix = key.split(".")[0]
    folder = FOLDERS[1] if prefix == "share" else FOLDERS[0]
    return folder / (prefix[0].upper() + prefix[1:] + ".xcstrings")


def read(path):
    if path.exists():
        return json.loads(path.read_text(encoding="utf-8"))
    return {"sourceLanguage": "uk", "strings": {}, "version": "1.0"}


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    data["strings"] = dict(sorted(data["strings"].items()))
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n", encoding="utf-8")


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def store(entries):
    tables = {}
    for key, languages in entries:
        path = table_path(key)
        tables.setdefault(path, read(path))["strings"][key] = {
            "extractionState": "manual", "localizations": languages}
    for path, data in tables.items():
        write(path, data)
    print(f"{len(entries)} keys saved in {len(tables)} tables")


def values(localization):
    if "stringUnit" in localization:
        return [localization["stringUnit"]["value"]]
    return [v["stringUnit"]["value"] for v in localization["variations"]["plural"].values()]


def placeholders(text):
    found = PLACEHOLDER.findall(text.replace("%%", ""))
    return sorted((int(position) if position else index + 1, kind) for index, (position, kind) in enumerate(found))


def check():
    problems, known = [], set()
    for folder in FOLDERS:
        for path in sorted(folder.glob("*.xcstrings")) if folder.exists() else []:
            for key, entry in read(path)["strings"].items():
                known.add(key)
                if table_path(key) != path:
                    problems.append(f"{key}: stored in {path.name}")
                languages = entry.get("localizations", {})
                for language in ("uk", "en"):
                    if language not in languages or not all(v.strip() for v in values(languages[language])):
                        problems.append(f"{key}: missing {language}")
                if "uk" in languages and "en" in languages:
                    shapes = {str(placeholders(v)) for language in ("uk", "en") for v in values(languages[language])}
                    if any(re.search(r"\w[ʼ']\w", v) for v in values(languages["uk"])):
                        problems.append(f"{key}: use ’ as the Ukrainian apostrophe")
                    if len(shapes) > 1:
                        problems.append(f"{key}: placeholders differ between forms {sorted(shapes)}")
                    if "variations" in languages["uk"]:
                        forms = set(languages["uk"]["variations"]["plural"])
                        if forms != {"one", "few", "many", "other"}:
                            problems.append(f"{key}: Ukrainian plural needs one, few, many, other")
    used, families, literals, stems = {}, set(), set(), set()
    for source in SOURCES:
        for path in source.rglob("*.swift") if source.exists() else []:
            text = path.read_text(encoding="utf-8")
            for match in re.finditer(r'\btr\(\s*"([^"\\]+)"(\s*\+)?', text):
                if match.group(2) or match.group(1).endswith("."):
                    families.add(match.group(1))
                else:
                    used.setdefault(match.group(1), path.relative_to(ROOT))
            for match in re.finditer(r'\btr\(\s*"([^"\\]*)\\\(', text):
                families.add(match.group(1))
            # A key may be chosen first and translated later: tr(isNew ? "pills.new" : "pills.edit").
            for literal in re.findall(r'"((?:[^"\\]|\\.)*)"', text):
                literals.add(literal)
                stem = re.match(r"([a-zA-Z]+\.[\w.]*)\\\(", literal)
                if stem:
                    stems.add(stem.group(1))
    for key, path in sorted(used.items()):
        if key not in known:
            problems.append(f"{key}: used in {path} but not translated")
    for family in sorted(families):
        if not any(key.startswith(family) for key in known):
            problems.append(f"{family}*: no translated keys for this dynamic prefix")
    unused = [k for k in sorted(known) if k not in used and k not in literals and not any(k.startswith(f) for f in families | stems)]
    for line in problems:
        print("PROBLEM", line)
    print(f"{len(known)} keys, {len(used)} used directly, {len(families)} dynamic prefixes, {len(unused)} unused")
    if "--unused" in sys.argv:
        print("\n".join(unused))
    return 1 if problems else 0


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    command, rest = sys.argv[1], sys.argv[2:]
    if command == "check":
        sys.exit(check())
    if command == "set" and len(rest) == 3:
        store([(rest[0], {"uk": unit(rest[1]), "en": unit(rest[2])})])
    elif command == "load" and len(rest) == 1:
        entries = []
        for number, line in enumerate(pathlib.Path(rest[0]).read_text(encoding="utf-8").splitlines(), 1):
            if not line.strip() or line.startswith("#"):
                continue
            parts = [p.replace("\\n", "\n") for p in line.split("\t")]
            if len(parts) != 3:
                sys.exit(f"Line {number} needs three tab-separated fields: {line!r}")
            entries.append((parts[0].strip(), {"uk": unit(parts[1]), "en": unit(parts[2])}))
        store(entries)
    elif command == "remove" and rest:
        for key in rest:
            path = table_path(key)
            data = read(path)
            del data["strings"][key]
            write(path, data)
            print(f"{key} removed")
    elif command == "plural" and "--uk" in rest and "--en" in rest:
        key, uk, en = rest[0], rest[rest.index("--uk") + 1:rest.index("--en")], rest[rest.index("--en") + 1:]
        if len(uk) != 4 or len(en) != 2:
            sys.exit("Ukrainian needs one few many other; English needs one other")
        store([(key, {
            "uk": {"variations": {"plural": {f: unit(v) for f, v in zip(("one", "few", "many", "other"), uk)}}},
            "en": {"variations": {"plural": {f: unit(v) for f, v in zip(("one", "other"), en)}}}})])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
