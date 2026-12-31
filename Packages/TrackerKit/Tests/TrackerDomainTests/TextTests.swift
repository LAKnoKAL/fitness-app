import Foundation
import Testing
@testable import TrackerDomain

@Suite struct TextTests {
    private func values(_ text: String) -> [Rational] {
        NumberScanner.scan(TextNormalizer.normalize(text)).map(\.value)
    }

    @Test func numbersInMixedFormats() {
        #expect(values("Białko 5,2 g") == ["5.2"])
        #expect(values("544 kJ / 130 kcal") == [544, 130])
        #expect(values("1 250 ккал і 0,5 г") == [1250, "0.5"])
        #expect(values("2/3 упаковки, ½ порції, 1½ ложки") == [Rational(2, 3), Rational(1, 2), Rational(3, 2)])
        #expect(values("25.12.2026") == [25, 12, 2026])
        #expect(values("200г курки") == [200])
        #expect(values("5/0") == [5, 0])
        #expect(values("немає") == [])
        #expect(values("0,2% 500 мл") == ["0.2", 500])
        #expect(values("0 125") == [0, 125])
    }

    @Test func wordsSplitUnitsAndRepairMixedScripts() {
        #expect(TextNormalizer.words("Доп’ю 200г, риcу") == ["доп'ю", "200", "г", "рису"])
        #expect(TextNormalizer.words("по 3 в упаковці!") == ["по", "3", "в", "упаковці"])
        #expect(TextNormalizer.words("0,2% молоко") == ["0,2", "молоко"])
    }

    @Test func inflectedNamesMatch() {
        let menu = ["Скляна курка", "Подвійна курка з рисом", "Сібас на грилі", "Борщ з пампушками", "Млинці з маком", "Млинці з сиром"]
        func find(_ query: String) -> String? { NameMatcher.best(query, in: menu) { [$0] } }
        #expect(find("скляну курку") == "Скляна курка")
        #expect(find("подвійну курку") == "Подвійна курка з рисом")
        #expect(find("сібаса") == "Сібас на грилі")
        #expect(find("борщу") == "Борщ з пампушками")
        #expect(find("млинці з маком") == "Млинці з маком")
        #expect(find("млинці") == nil, "Two equal matches must lead to a question")
        #expect(find("піца") == nil)
        #expect(NameMatcher.matches("млинці", in: menu) { [$0] }.count == 2)
    }
}
