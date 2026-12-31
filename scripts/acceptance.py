#!/usr/bin/env python3
"""Writes docs/ACCEPTANCE.md: every supplied acceptance case with the tests that name it.

A test belongs to a case when the comment above it, or the MARK of its section, contains the number of the case.
`acceptance.py check` fails when a case has no test or the document is out of date.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs/ACCEPTANCE.md"
CASE = re.compile(r"\b(S(?:0[1-9]|1[0-8]))\b")

NUMBERS = [
    ("N01 to N09", "Nutrition: portions, packs, raw and cooked food, missing values, rounding"),
    ("E01 to E07", "Burned energy, the balance, resting estimates"),
    ("R01, R02", "Weeks with gaps and an empty period"),
    ("G01 to G03", "Daily goals, exceptions and a goal for the whole period"),
    ("P01 to P03", "Counts of doses, repeated actions, undo"),
    ("V01, V02", "Vitamin D from food and two supplements"),
]

SCENARIOS = {
    "S01": ("Seven overlapping menu screenshots give every dish once, no sold-out dish is offered, a price is no weight, nothing is logged", ""),
    "S02": ("A refused dish is gone, only the chosen dish is counted, and asking twice adds nothing", ""),
    "S03": ("Front and back of a pack are one product, and only the 200 g eaten count", ""),
    "S04": ("Three pieces in a pack without a weight lead to a question, never to 100 g each", ""),
    "S05": ("The soup is lunch, the fish becomes the planned dinner and counts once, the bread is asked about", ""),
    "S06": ("“Yesterday” is yesterday in the diary's zone, only what was drunk is confirmed, a newer edit wins", ""),
    "S07": ("Teaspoons with a heap do not take over the weight of a tablespoon", ""),
    "S08": ("One component is removed once, every total follows, undo brings back the exact entry", ""),
    "S09": ("A workout is never added to the burned energy a second time, a deletion lowers it", "Real Health data"),
    "S10": ("No readable Health data is neither “denied” nor zero", "The system's permission sheet"),
    "S11": ("Midnight, both clock changes and a trip put every meal and dose on one day, once", ""),
    "S12": ("Without notifications the list still works, and an old alert cannot record a dose", "Airplane mode, restart, Focus, delivery"),
    "S13": ("A dose that is also in Apple Health, taken after midnight and tapped twice, counts once", "Apple Health medications"),
    "S14": ("25 µg and 1000 IU of vitamin D are one amount, vitamin A and compound weights are not converted", ""),
    "S15": ("Orders inside a picture, timeouts and broken answers change nothing, and no paid service steps in", ""),
    "S16": ("Goals of the past stay, and importing the same file twice adds nothing", ""),
    "S17": ("Without permission nothing is sent, and erasing removes everything but Apple Health", "Waiting alerts and the Keychain"),
    "S18": ("Half of a portion is gone, so three quarters are refused and the half that is left is shown", ""),
}


SWIFT_TEST = re.compile(r"((?:^[ \t]*///.*\n)*)^[ \t]*(?:@Test[^{]*?func (\w+)|func (test\w+)\()", re.M)
SECTION = re.compile(r"^[ \t]*// MARK:(.*)$", re.M)


def tests():
    """Yields (case, file, test name)."""
    for path in sorted((ROOT / "Packages/TrackerKit/Tests").rglob("*.swift")) + sorted((ROOT / "Tests").rglob("*.swift")):
        text = path.read_text()
        sections = [(found.start(), CASE.findall(found.group(1))) for found in SECTION.finditer(text)]
        for test in SWIFT_TEST.finditer(text):
            section = next((cases for start, cases in reversed(sections) if start < test.start()), [])
            for case in sorted(set(section + CASE.findall(test.group(1)))):
                yield case, path.stem, test.group(2) or test.group(3)
    for path in sorted((ROOT / "backend/test").glob("*.test.ts")):
        for title in re.findall(r'test\("(S\d\d[^"]*)"', path.read_text()):
            yield title[:3], path.name.removesuffix(".test.ts") + " (server)", title[5:]


def document():
    found = {}
    for case, file, name in tests():
        names = found.setdefault(case, {}).setdefault(file, [])
        if name not in names:
            names.append(name)
    lines = [
        "# Acceptance cases", "",
        "Written by `scripts/acceptance.py` from the comments in the tests. The cases come from `Tracker-Claude-Kit/acceptance.json`.", "",
        "## Numbers", "",
        "`AcceptanceTests` reads the supplied file and compares every expected value exactly. E06 uses other body values than the kit, because the kit's belong to a real person.", "",
        "| Cases | What is compared |", "|---|---|",
    ]
    lines += [f"| {cases} | {text} |" for cases, text in NUMBERS]
    lines += ["", "## Scenarios", "", "| Case | What has to hold | Tests | Only a phone can show |", "|---|---|---|---|"]
    for case, (text, device) in SCENARIOS.items():
        files = "<br>".join(f"{file}: {', '.join(names)}" for file, names in sorted(found.get(case, {}).items()))
        lines.append(f"| {case} | {text} | {files} | {device} |")
    missing = [case for case in SCENARIOS if case not in found]
    return "\n".join(lines) + "\n", missing


if __name__ == "__main__":
    text, missing = document()
    if missing:
        sys.exit("No test names " + ", ".join(missing))
    if sys.argv[1:] == ["check"]:
        if not OUT.exists() or OUT.read_text() != text:
            sys.exit("docs/ACCEPTANCE.md is out of date. Run scripts/acceptance.py")
        print("All 18 scenarios have tests, and the table is current")
    else:
        OUT.write_text(text)
        print(f"Wrote {OUT.relative_to(ROOT)}")
