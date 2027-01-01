/// "Алергени: 1, 3, 7": menus save space with the numbers of the EU list of allergens (Regulation 1169/2011, Annex II).
enum AllergenNumbers {
    static let tags: [Int: Set<FoodTag>] = [
        1: [.gluten], 2: [.seafood], 3: [.egg], 4: [.fish], 5: [.nuts, .legumes], 6: [.soy], 7: [.dairy], 8: [.nuts], 14: [.seafood],
    ]
    /// The numbers right after the word "allergens". Empty when they are not from the list.
    static func found(in text: String) -> Set<Int> { Set(list(in: text)?.numbers ?? []) }

    /// "алергени 7", when the list names milk.
    static func milk(in text: String) -> String? {
        list(in: text).flatMap { list in list.numbers.contains(7) ? list.heading + " 7" : nil }
    }

    private static func list(in text: String) -> (heading: String, numbers: [Int])? {
        let words = TextNormalizer.words(text.replacing(",", with: ", "))
        guard let start = words.firstIndex(where: { word in ["алерген", "аллерген", "allergen", "alergen"].contains(where: word.hasPrefix) })
        else { return nil }
        let numbers = words[(start + 1)...].prefix { $0.allSatisfy(\.isNumber) }.compactMap { Int($0) }
        return !numbers.isEmpty && numbers.allSatisfy((1...14).contains) ? (words[start], numbers) : nil
    }
}
