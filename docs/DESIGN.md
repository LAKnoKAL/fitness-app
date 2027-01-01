# Design

The app looks like the label printed on a package of food: ink on paper, heavy rules above what matters, one large
narrow number, names on the left and numbers on the right. Everybody who logs food already knows how to read that label.

## Rules

| What | Rule | Where |
|---|---|---|
| Colour | Six tokens per theme. Green marks only what can be tapped or is chosen. Clay marks energy that leaves the body, anything that needs a look, and a button that removes or stops something, never a verdict on food. Data is drawn in ink. What can be filled in stands on the raised surface. | `Theme`, `filledNumber`, `filledWords` |
| Type | System font, two cuts: the compressed heavy cut for the one main number, the regular cut for everything else. Nothing smaller than a footnote (13 pt). | `HeroNumber` |
| Gaps | 4, 8, 12, 16, 24, 40. Nothing else. | `Space` |
| Corners | 8 for controls, 12 for panels and wide buttons. What sits inside a panel uses the smaller one. | `Radius` |
| Lines | Hairline between rows, 4 pt above a block, 12 pt for the budget of the day. The heavy line is also the progress bar. | `Rule`, `RuleMeter` |
| Layout | Left-aligned. No cards. One main button per screen, at the bottom, named after what it does. At the accessibility text sizes the number moves under its name. | `LabelPage`, `LabelList`, `LabelRow`, `SplitRow`, `bottomAction` |
| Words in rows | A value that is a word on its own starts with a capital ("Дозволено"), a word in front of a number does not ("близько 2200 ккал"). Notes under a list start 8 below its line. | `ListNote` |
| Icons | SF Symbols only, with a visible word next to them. The gear, the arrows of the day switcher and the back button are the exceptions, and each has a spoken name. At the accessibility text sizes the camera and the plus of the bottom bar also stand without a word, because the field between them needs the room. | `RowLabelStyle` |
| Plans and partial days | Told by words and by the shape of a line, never by colour alone. | `MealSections`, `MonthGrid` |
| Charts | A whole day is a solid bar, a partly recorded one an outline, a known zero a stub on the base line, and a day without records stays empty. The goal line runs under the bars. In a week it goes on over bars that pass it clearly. | `DayChart` |
| Glass | Only what iOS draws by itself: the tab bar and the navigation bar buttons. | |

Light and dark are two sets of the same tokens. **Settings → Appearance** picks light, dark or the iPhone's own setting.
The Share extension follows the same choice.

## Ten signs of generic design, and what we do about each

`scripts/design-check.py` tests the ones marked *script*. The rest are reviewed on screenshots of every screen in both
themes and at the largest text size.

1. **Violet and blue gradients, template colours.** One accent with a reason, no gradients, no stock colours. *script*
2. **Glass everywhere.** None of our own. Contrast is measured on the real background. *script*
3. **Abstract 3D shapes and stock illustrations.** There are no decorative pictures in the app. *script*
4. **Emoji as icons.** One symbol set, words next to symbols. *script*
5. **A big heading and three equal cards.** No cards. The first block of each screen answers its main question, and the
   blocks after it differ in weight.
6. **Everything centred.** Text, lists and forms start on the left. *script*
7. **No hierarchy.** At most one hero number per screen. Squint at the screenshot: one thing must stand out. *script counts*
8. **Uneven gaps and corners.** Only tokens. *script*
9. **Filler wording.** Buttons name what happens next. No "get started", no praise, no blame. *script*
10. **Decorative dashboards.** Every number has a unit and a time range, opens what it is made of, and says when it is
    partial. Charts have labelled axes. Sample data exists only in debug builds.

## Contrast

WCAG 2.2: at least 4.5 for text, 3 for lines and controls that carry meaning. The script computes every pair of tokens in
both themes and fails below that. Lowest text pair now: 5.5 in light, 7.0 in dark.

## Icon

The letter Щ of «Щоденник» (diary) as three bars that fill up: food, activity, pills. Flat, one colour, with dark and
tinted versions. Drawn by `scripts/icon.swift`:

```bash
swift scripts/icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset
```
