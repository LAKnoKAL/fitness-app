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
        "0001234567", "Address: 1 Sample Road", "просп. Уявний, буд. 3, під'їзд 2", "Вигадана площа, 12", "Уявний узвіз,",
        "вул. Вигадана,", "вул. Вигадана, 12 г", "12 Sample Road", "Flat 3, 12 Sample St", "al. Zmyślona 5", "пл. Уявна 7", "3 поверх, кв. 5",
    ])
    func personalLinesAreFound(_ line: String) { #expect(leftOut([line]) == [line]) }

    /// Names of dishes, weights, prices, barcodes and values of a label are what the request is about.
    @Test(arguments: [
        "Цезар з куркою", "Сет Філадельфія Велика", "Піца 30 см", "4820000000017", "0,5 л", "Енергія 1046 кДж / 250 ккал",
        "Білки 5,2 г", "Стейк Рибай 300 г", "Кава 0.3", "Борщ український", "Штрудель", "Milk 2.5%", "100 г 52 ккал", "Alfredo 350 g",
        "15%", "9%", "5G", "15% 350", "Flat white 250 мл 75 ₴", "Flat white, 75", "Penne al pomodoro 320 г", "Ред Бул 250 мл", "1st course 300 g",
        "Салат Бульвар 250 г", "Вино біле 0,75 л, пл. 1", "Соус поверх сиру 50 г", "Street burger 350 г", "Доставка за 30 хв",
    ])
    func foodStays(_ line: String) { #expect(leftOut([line]).isEmpty) }

    /// Two capitalised words are a name only next to a phone number.
    @Test func aDishNameIsNoPerson() {
        #expect(leftOut(["Курка Теріякі", "Салат Грецький"]).isEmpty)
        #expect(leftOut(["Тест Тестенко", "+380001234567"]).count == 2)
    }

    /// Whatever the street is called, and whoever stands below it.
    @Test func whatFollowsAnAddressHeadingIsLeftOut() {
        let order = ["Адреса доставки", "Вигадана площа, 12", "Тест Тестенко", "Сібас на грилі 350 г", "Лимонад 300 мл"]
        #expect(leftOut(order) == Array(order[0...2]))
        #expect(leftOut(["Адреса доставки", "Вигадана, 12", "Курка Теріякі", "250 г, 245 грн"]) == ["Адреса доставки", "Вигадана, 12"])
        #expect(leftOut(["Доставити до:", "Уявна Слобода", "Рис білий"]) == ["Доставити до:", "Уявна Слобода"])
        #expect(leftOut(["Адреса доставки", "Сібас на грилі 350 г"]) == ["Адреса доставки"])
        #expect(leftOut(["вул. Вигадана,", "12, кв. 5"]).count == 2)
        #expect(leftOut(["вул. Вигадана,", "12", "Борщ 300 г"]) == ["вул. Вигадана,", "12"])
    }

    @Test func aDeliveryTimeSaysNothingAboutTheLineBelow() {
        for time in ["Доставка за 30 хв", "Доставка на 19:30", "Доставити до 19:30"] {
            #expect(leftOut([time, "Сет Філадельфія Велика", "Сібас на грилі 350 г"]).isEmpty)
        }
    }

    /// The same percentage is a battery at the top of a screenshot and the fat on a pack.
    @Test func aPercentageIsTheBatteryOnlyNextToTheClock() {
        #expect(leftOut(["19:42", "5G", "87%", "Сметана", "15%", "350 г"]) == ["19:42", "5G", "87%"])
        #expect(leftOut(["87%", "LTE", "Меню"]) == ["87%", "LTE"])
        #expect(leftOut(["Сметана", "15%", "350 г"]).isEmpty)
    }

    @Test func onlyKeptLinesAreSent() throws {
        let read = RecognizedImage(id: "img-1", text: "вул. Вигадана, 12\nСібас 250 г")
        let leftOut = PersonalLines.find(in: read.lines.map(\.text))
        let input = try #require(FoodAnalysisRequest.Input(read, without: leftOut))
        #expect(input.content == .text("Сібас 250 г"))
        #expect(FoodAnalysisRequest.Input(read, without: [0, 1]) == nil)
    }
}
