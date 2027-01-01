#!/usr/bin/env python3
"""Checks the app against docs/DESIGN.md: the ten signs of generic design, tokens, wording and contrast.

What a script cannot see (hierarchy, rhythm, whether a number answers a question) is reviewed on screenshots.
Usage: scripts/design-check.py   exits with 1 when something breaks a rule
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOKENS = ROOT / "Shared/Design/Theme.swift"
SOURCES = [path for folder in ("App", "Shared", "ShareExtension") for path in sorted((ROOT / folder).rglob("*.swift"))
           # Drawn photos for tests, not screens.
           if path.name != "DebugPictures.swift"]
CATALOGS = [path for folder in ("App", "ShareExtension") for path in sorted((ROOT / folder).rglob("*.xcstrings"))]
problems = []


def report(rule, where, what):
    problems.append(f"{rule:<11} {where}: {what}")


# (rule, pattern, why, files where it is allowed)
CODE_RULES = [
    ("1 colour", r"\b(?:Linear|Radial|Angular|Mesh|Elliptical)?Gradient\b", "gradient", ()),
    ("1 colour", r"(?:Color|Theme)?\.(?:purple|indigo|blue|teal|cyan|mint|pink|orange|yellow|green|red|brown)\b(?!\()",
     "stock colour instead of a token", ()),
    ("1 colour", r"Color\((?:red|hue|white|light|\.system|\.secondary|\.tertiary)|UIColor\.system|#colorLiteral",
     "colour defined outside Theme.swift", ("Shared/Design/Theme.swift",)),
    ("1 colour", r"\.accentColor\b", "use Theme.accent", ()),
    ("1 colour", r"(?:foregroundStyle|foregroundColor|fill|tint)\((?:Color)?\.(?:secondary|tertiary|quaternary|primary|gray)\b",
     "system grey instead of ink", ()),
    ("2 glass", r"\.(?:ultraThin|thin|regular|thick|ultraThick)Material\b|\.glassEffect|\.glass(?:Prominent)?\b|background\(\.bar\)",
     "glass or material of our own", ()),
    ("2 glass", r"\.shadow\(|\.blur\(", "shadow or blur", ()),
    ("5 cards", r"\.insetGrouped|GroupBox|\bCard(?:Screen|Title)?\b", "card layout", ()),
    ("6 centred", r"multilineTextAlignment\(\.center\)|ContentUnavailableView|VStack\(alignment: \.center",
     "centred text", ("Shared/Design/Buttons.swift",)),
    ("8 spacing", r"(?:spacing|minLength): (?!0\b)\d|\.padding\((?:\.\w+, |\[[^\]]+\], )?\d", "gap outside Space", ()),
    ("8 spacing", r"cornerRadius: \d|RoundedRectangle(?!\(cornerRadius: Radius\.)|\.capsule\b|Capsule\(", "corner outside Radius",
     ("Shared/Design/Theme.swift",)),
    ("8 rows", r"\bNavigationLink\b", "use PageLink, the arrow of iOS is too pale", ("App/DesignSystem/PageLink.swift",)),
    ("7 type", r"\.font\(\.caption2?\b", "text smaller than a footnote", ()),
    ("7 type", r"design: \.(?:rounded|serif)", "second typeface", ()),
]

ICON_BUTTON = re.compile(r"Button(?:\([^)]*\))? *\{[^{}]*\} *label: *\{\s*Image\(systemName:[^{}]*\}", re.S)

FILLER = {
    "en": ["get started", "learn more", "seamless", "effortless", "unlock", "supercharge", "elevate", "empower", "all-in-one",
           "your journey", "at your fingertips", "powered by ai", "smart insights", "oops", "awesome", "let's go", "crush",
           "revolution", "next level", "take control", "simply", "easily", "magic"],
    "uk": ["почати зараз", "дізнатися більше", "безшовн", "легко й просто", "розблокуй", "ваш шлях", "ваша подорож",
           "розумні інсайти", "на базі ші", "ой!", "неймовірн", "революці", "новий рівень", "візьміть під контроль", "просто додай",
           "вітаємо!"],
}
GUILT = {
    "en": ["cheat", "guilt", "bad food", "junk", "failed your", "you failed", "burn it off", "punish", "naughty"],
    "uk": ["зірвал", "провин", "шкідлива їжа", "відпрац", "покаран", "зрив", "ви не впорал"],
}
VAGUE_BUTTONS = {"ok", "submit", "continue", "proceed", "click here", "далі більше", "підтвердити", "продовжити", "надіслати форму"}
EMOJI = re.compile("[\U0001F000-\U0001FAFF\u2600-\u27BF\u2B50\u2B55\uFE0F]")
# Marks that are text, not pictures.
TEXT_MARKS = {"✓"}


def strip_comments(text):
    return re.sub(r"//[^\n]*", "", text)


def arguments(text, start):
    """What stands between the opening bracket before `start` and the one that closes it."""
    depth, end = 1, start
    while depth and end < len(text):
        depth += {"(": 1, ")": -1}.get(text[end], 0)
        end += 1
    return text[start:end]


def check_code():
    for path in SOURCES:
        name = str(path.relative_to(ROOT))
        text = strip_comments(path.read_text())
        for rule, pattern, why, allowed in CODE_RULES:
            if name in allowed:
                continue
            for match in re.finditer(pattern, text):
                line = text.count("\n", 0, match.start()) + 1
                report(rule, f"{name}:{line}", f"{why} ({match.group(0).strip()[:50]})")
        for match in ICON_BUTTON.finditer(text):
            tail = text[match.end():match.end() + 400].split("\n\n")[0]
            if "accessibilityLabel" not in tail and "accessibilityLabel" not in match.group(0):
                report("4 icons", f"{name}:{text.count(chr(10), 0, match.start()) + 1}", "icon button without a name")
        for match in re.finditer(r"\b(?:TextField|SecureField)\((?!configuration)", text):
            if "prompt:" not in arguments(text, match.end()):
                line = text.count("\n", 0, match.start()) + 1
                report("contrast", f"{name}:{line}", "field without a prompt of its own, the system draws the hint too pale")
        heroes = len(re.findall(r"HeroNumber\(", text))
        screens = len(re.findall(r"struct \w+(?:<[^>]*>)?: View", text))
        if heroes > max(screens, 1):
            report("7 type", name, "more than one hero number on a screen")


def check_assets():
    for path in (ROOT / "App/Resources").rglob("*"):
        if path.suffix.lower() in {".png", ".jpg", ".jpeg", ".pdf", ".svg", ".usdz", ".json"} and "AppIcon" not in str(path):
            if path.name != "Contents.json" and "xcassets" in str(path):
                report("3 pictures", str(path.relative_to(ROOT)), "decorative picture")


def check_words():
    if not CATALOGS:
        report("9 wording", "string catalogs", "none found")
    for path in CATALOGS:
        for key, entry in json.loads(path.read_text())["strings"].items():
            for language, value in entry.get("localizations", {}).items():
                units = [value["stringUnit"]["value"]] if "stringUnit" in value else [
                    form["stringUnit"]["value"] for form in value.get("variations", {}).get("plural", {}).values()
                ]
                for text in units:
                    low = text.lower()
                    where = f"{key} ({language})"
                    for phrase in FILLER.get(language, []):
                        if re.search(r"(?<!\w)" + re.escape(phrase), low):
                            report("9 wording", where, f"filler “{phrase}”")
                    for phrase in GUILT.get(language, []):
                        if re.search(r"(?<!\w)" + re.escape(phrase), low):
                            report("tone", where, f"judges the person “{phrase}”")
                    if low.strip(" .!…") in VAGUE_BUTTONS:
                        report("9 wording", where, f"button does not say what happens “{text}”")
                    if set(EMOJI.findall(text)) - TEXT_MARKS:
                        report("4 icons", where, "emoji")
                    if "—" in text:
                        report("9 wording", where, "long dash")


def luminance(value):
    channels = [(value >> shift & 0xFF) / 255 for shift in (16, 8, 0)]
    linear = [c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]


def contrast(first, second):
    high, low = sorted((luminance(first), luminance(second)), reverse=True)
    return (high + 0.05) / (low + 0.05)


# (foreground, background, lowest allowed ratio): 4.5 for text, 3 for lines and controls (WCAG 2.2, 1.4.3 and 1.4.11)
PAIRS = [
    ("ink", "paper", 4.5), ("ink", "raised", 4.5), ("inkSoft", "paper", 4.5), ("inkSoft", "raised", 4.5),
    ("accent", "paper", 4.5), ("accent", "raised", 4.5), ("clay", "paper", 4.5), ("clay", "raised", 4.5),
    ("onAccent", "accent", 4.5), ("paper", "ink", 4.5), ("paper", "switchOn", 3), ("clay", "ink", 1.2), ("switchOn", "paper", 3),
]


def check_contrast():
    tokens = {
        name: (int(light, 16), int(dark, 16))
        for name, light, dark in re.findall(
            r"static let (\w+) = Color\(light: 0x([0-9A-F]{6}), dark: 0x([0-9A-F]{6})\)", TOKENS.read_text()
        )
    }
    lowest = {}
    for index, theme in enumerate(("light", "dark")):
        for front, back, minimum in PAIRS:
            ratio = contrast(tokens[front][index], tokens[back][index])
            if ratio < minimum:
                report("contrast", f"{theme} theme", f"{front} on {back} is {ratio:.2f}, needs {minimum}")
            if minimum == 4.5:
                lowest[theme] = min(lowest.get(theme, 99), ratio)
    # The accent must not drift into the violet and blue range that every template uses.
    for index, theme in enumerate(("light", "dark")):
        for name, pair in tokens.items():
            red, green, blue = (pair[index] >> 16 & 0xFF, pair[index] >> 8 & 0xFF, pair[index] & 0xFF)
            if blue > max(red, green) + 24:
                report("1 colour", f"Theme.{name} ({theme})", "blue or violet")
    return lowest


check_code()
check_assets()
check_words()
lowest = check_contrast()
for line in sorted(problems):
    print(line)
print(f"{len(problems)} design problems. Lowest text contrast: light {lowest['light']:.1f}, dark {lowest['dark']:.1f} (needs 4.5)")
sys.exit(1 if problems else 0)
