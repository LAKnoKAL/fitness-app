# Evaluation

`Tools/Evaluate` measures how well the app reads photos of labels and menus. It is a program for the Mac. It is no part of
the app and sends nothing anywhere. It uses the same code as the phone: `ImagePreparation`, `VisionRecognizer`, `LabelParser`,
`MenuParser` and `OrderAnswer`.

```bash
swift run --package-path Tools/Evaluate evaluate FOLDER     # your own photos
swift run --package-path Tools/Evaluate evaluate --drawn    # labels and menus drawn by the computer, about a minute
```

## What it reports

- Every field of a label and the price and weight of every dish: right, wrong, not read, each as n of N. A value that is not
  printed and that the app shows is *invented*. Values the app asks for count as not read, and their number is stated.
- Energy: the mean absolute error and the mean absolute percentage error, for the printed value and for what was eaten, over
  the cases with a true value above zero.
- Menus: dishes found, missed, there twice and invented, wrong marks for sold out and for dairy, prices shown as a weight.
- The same by language, condition, source and kind.

The exit code is 1 when a price was shown as a weight, a dish is there twice or a value was invented. These must never happen,
however bad a photo is. Everything else is reported and left to your judgement. The code is 2 when a case cannot be read.

## A case

One folder per product or per menu, with its photos and a `case.json`. A value of `null` means "not on the pack". A value that
is left out was not checked and does not count.

```json
{
  "kind": "label", "photos": ["front.jpg", "table.jpg"], "language": "uk", "condition": "tilted", "source": "kitchen",
  "label": {
    "name": "Вівсяне печиво", "basis": "100 g", "energy": 452, "protein": 6.3, "fat": 17.2, "carbohydrate": 66,
    "other": { "saturated_fat": 8.1, "salt": 0.5, "fiber": null }, "netContent": "400 g"
  },
  "eaten": { "note": "3 печива, 45 г", "grams": 45, "kcal": 203 }
}
```

```json
{
  "kind": "menu", "photos": ["menu-1.png"], "language": "uk", "condition": "sharp", "source": "delivery app",
  "menu": [
    { "name": "Борщ український", "price": 145, "weight": 300, "soldOut": false, "dairy": true },
    { "name": "Сібас на грилі", "price": 420, "weight": null, "soldOut": true, "dairy": false }
  ]
}
```

Energy is in kilocalories. The keys under `other` are the names in `NutrientID.swift`. `eaten` is optional: what the scales said,
and the words typed with the photo.

## Which photos to take

Real photos stay out of the project. Put them into a folder named `Evaluation/`, which Git ignores.

- Ukrainian, English and Polish packs, and packs with two languages.
- Each in good light and once the way it happens: in the evening, at an angle, a little blurred, from a can, from a soft bag.
- Simple tables, tables with two columns, and supplements with brackets in their rows.
- Menus from two or three delivery apps, and paper menus with the prices in a column of their own.
- Dishes of every kind: one piece of meat, a mixed plate, a soup, a set. For a few, weigh what you eat.

Keep one product or one restaurant on one side. If one of its photos was used to improve the app, all of them belong to tuning
and none of them to testing. Otherwise the app is tested on what it has already seen.

## Baseline on drawn pictures, 1 January 2027

48 cases, 8 per kind and language: sharp, blurred, tilted by 4 degrees, and bent with the camera to the side.

| | right | wrong | not read | invented |
|---|---|---|---|---|
| Values on 24 labels | 240 of 240 | 0 | 0 | 0 |
| Prices and weights on 24 menus | 287 of 288 | 0 | 1 | 0 |

All 144 dishes were found. In one blurred menu a name came apart, which made one dish too many and two wrong marks.

**These numbers say nothing about real photos.** The pictures are drawn from a few layouts with a system font in black on
white, in even light, and the layouts come from the same hand as the code that reads them. They show whether a change broke
something. A real photo also has glare, shadows, a busy background, folds in several directions, tiny and coloured print,
unusual fonts, text around a corner, other languages next to each other and fingers in the picture. None of that is tested here.

## What the tool cannot measure

- How much food is on a plate. That needs weighed meals, not printed values.
- How long it takes a person to check and correct what was read.
- Whether the result is better after the person has looked at it than before.
- Advice. It compares what was read with what is printed, not whether a dish was a good choice.
