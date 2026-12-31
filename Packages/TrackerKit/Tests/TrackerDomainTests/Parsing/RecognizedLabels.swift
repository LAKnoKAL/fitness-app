import Foundation
@testable import TrackerDomain

/// What Apple's text recognition really returned for two made-up labels photographed at an angle: boxes that grow with the
/// tilt, rows that do not line up, lost diacritics and a digit read as a letter.
enum RecognizedLabel {
    /// Every line is "x y width height text".
    private static func image(_ id: String, _ lines: String) -> RecognizedImage {
        RecognizedImage(id: id, lines: lines.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 4)
            let box = parts.prefix(4).map { Double($0) ?? 0 }
            return RecognizedLine(
                text: String(parts[4]), box: NormalizedRect(x: box[0], y: box[1], width: box[2], height: box[3])
            )
        })
    }

    static let powder = image("powder", """
        0.051 0.048 0.561 0.122 PROTEINA SERWATKOWA
        0.048 0.160 0.192 0.064 Masa netto: 700 g
        0.519 0.216 0.331 0.065 Liczba porcji w opakowaniu: 23
        0.044 0.238 0.216 0.070 Wartość odżywcza
        0.042 0.298 0.238 0.069 Wartość energetyczna
        0.441 0.279 0.070 0.056 100 g
        0.606 0.308 0.146 0.044 porcja (30 g)
        0.441 0.343 0.103 0.037 1580 kJ /
        0.602 0.357 0.093 0.045 474 kJ /
        0.438 0.392 0.096 0.036 375 kcal
        0.602 0.403 0.094 0.048 113 kcal
        0.036 0.406 0.087 0.034 Tłuszcz
        0.435 0.442 0.059 0.047 5,8 g
        0.600 0.463 0.056 0.041 1,7 g
        0.034 0.462 0.260 0.055 w tym kwasy tłuszczowe
        0.033 0.507 0.104 0.042 nasycone
        0.431 0.542 0.056 0.044 2,1 g
        0.596 0.559 0.055 0.044 0,6 g
        0.031 0.552 0.154 0.059 Węglowodany
        0.429 0.597 0.056 0.041 6,1 g
        0.595 0.616 0.055 0.041 1,8 g
        0.026 0.606 0.132 0.057 w tym cukry
        0.426 0.651 0.059 0.046 4,9 g
        0.589 0.667 0.059 0.047 1,5 g
        0.026 0.662 0.083 0.044 Błonnik
        0.425 0.710 0.069 0.041 <0,5 g
        0.588 0.725 0.070 0.043 <0,5 g
        0.022 0.716 0.071 0.044 Białko
        0.418 0.755 0.057 0.053 72 g
        0.582 0.773 0.056 0.051 22 g
        0.022 0.773 0.038 0.036 Sól
        0.417 0.814 0.073 0.047 0,62 g
        0.577 0.832 0.075 0.046 0,19 g
        0.015 0.830 0.661 0.110 *RWS - Referencyjna wartość spożycia dla przeciętnej osoby dorosłej (8400 kJ/2000 kcal)
        0.823 0.325 0.100 0.044 % RWS*
        0.822 0.384 0.038 0.036 6%
        0.815 0.482 0.042 0.041 2%
        0.809 0.581 0.044 0.041 3%
        0.811 0.638 0.038 0.036 1%
        0.806 0.689 0.043 0.042 2%
        0.800 0.797 0.056 0.043 43%
        0.800 0.855 0.038 0.036 3%
        """)

    /// Printed: 3,6 g of carbohydrate per 30 g.
    static let misreadCarbohydrate = image("misread", """
        0.078 0.045 0.138 0.091 Wartość odżywcza
        0.076 0.127 0.164 0.098 Wartość energetyczna
        0.074 0.209 0.060 0.064 Tłuszcz
        0.070 0.284 0.250 0.107 w tym kwasy tłuszczowe nasycone
        0.069 0.353 0.106 0.087 Weglowodany
        0.067 0.441 0.090 0.059 w tym cukry
        0.065 0.511 0.057 0.050 Błonnik
        0.061 0.578 0.051 0.062 Białko
        0.061 0.659 0.030 0.045 Sól
        0.416 0.123 0.043 0.056 100 g
        0.407 0.189 0.112 0.084 918kJ/222kcal
        0.412 0.279 0.030 0.056 17g
        0.407 0.348 0.040 0.070 6,6g
        0.408 0.425 0.030 0.061 12g
        0.403 0.497 0.037 0.061 5,9g
        0.401 0.575 0.037 0.056 7,6g
        0.398 0.644 0.040 0.070 1,4g
        0.397 0.726 0.046 0.061 2,52g
        0.626 0.166 0.095 0.066 porcja (30 g)
        0.623 0.241 0.102 0.072 275kJ/67kcal
        0.623 0.318 0.035 0.061 5,1g
        0.620 0.391 0.035 0.061 2,0g
        0.618 0.469 0.035 0.061 З,6g
        0.614 0.538 0.039 0.069 1,8g
        0.614 0.620 0.035 0.056 2,3g
        0.612 0.693 0.035 0.056 0,4g
        0.608 0.763 0.047 0.067 0,76g
        0.838 0.198 0.070 0.069 % RWS*
        0.835 0.291 0.037 0.050 25%
        0.831 0.355 0.040 0.067 39%
        0.831 0.436 0.037 0.050 27%
        0.829 0.514 0.037 0.050 30%
        0.829 0.587 0.035 0.050 22%
        0.822 0.737 0.037 0.050 20%
        0.820 0.810 0.037 0.050 20%
        """)
}
