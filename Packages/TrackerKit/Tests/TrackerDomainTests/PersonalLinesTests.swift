import Foundation
import Testing
@testable import TrackerDomain

/// "Strip EXIF, addresses and identifying UI." All names and numbers are invented.
@Suite struct PersonalLinesTests {
    private func leftOut(_ lines: [String]) -> [String] { PersonalLines.find(in: lines).sorted().map { lines[$0] } }

    @Test func aDeliveryHeaderIsLeftOutAndTheMenuStays() {
        let lines = [
            "19:42", "LTE 87%", "Отримувач", "Тест Тестенко", "+380 00 123 45 67", "вул. Вигадана, 12, кв. 5", "Сібас на грилі",
            "250 г, 245 грн", "Рис білий", "Локшина скляна з куркою 320 г", "Разом 490 грн",
        ]
        #expect(leftOut(lines) == Array(lines[0...5]))
    }

    @Test(arguments: [
        "Доставити до: Zmyslona 4", "Deliver to Test Street 5", "ul. Zmyślona 7 m. 3", "test@example.com", "(000) 123-45-67",
        "0001234567", "Address: 1 Sample Road", "просп. Уявний, буд. 3, під'їзд 2",
    ])
    func personalLinesAreFound(_ line: String) { #expect(leftOut([line]) == [line]) }

    /// Names of dishes, weights, prices, barcodes and values of a label are what the request is about.
    @Test(arguments: [
        "Цезар з куркою", "Сет Філадельфія Велика", "Піца 30 см", "4820000000017", "0,5 л", "Енергія 1046 кДж / 250 ккал",
        "Білки 5,2 г", "Стейк Рибай 300 г", "Кава 0.3", "Борщ український", "Штрудель", "Milk 2.5%", "100 г 52 ккал", "Alfredo 350 g",
    ])
    func foodStays(_ line: String) { #expect(leftOut([line]).isEmpty) }

    /// Two capitalised words are a name only next to a phone number.
    @Test func aDishNameIsNoPerson() {
        #expect(leftOut(["Курка Теріякі", "Салат Грецький"]).isEmpty)
        #expect(leftOut(["Тест Тестенко", "+380001234567"]).count == 2)
    }

    @Test func onlyKeptLinesAreSent() throws {
        let read = RecognizedImage(id: "img-1", text: "вул. Вигадана, 12\nСібас 250 г")
        let leftOut = PersonalLines.find(in: read.lines.map(\.text))
        let input = try #require(FoodAnalysisRequest.Input(read, without: leftOut))
        #expect(input.content == .text("Сібас 250 г"))
        #expect(FoodAnalysisRequest.Input(read, without: [0, 1]) == nil)
    }
}
