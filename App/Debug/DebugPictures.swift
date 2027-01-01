#if DEBUG
import UIKit

/// Drawn stand-ins for photos, so that reading a label can be tried with real text recognition and no real pictures.
enum DebugPictures {
    /// Front and back of one 500 g pack, case S03.
    static var label: [Data] { [front, back] }

    private static let front = draw(CGSize(width: 900, height: 1200)) { size in
        UIColor(white: 0.93, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        text("Риба в томатному соусі", 78, .heavy, CGRect(x: 60, y: 220, width: 780, height: 260))
        text("з овочами", 52, .regular, CGRect(x: 60, y: 480, width: 780, height: 80))
        text("Маса нетто 500 г", 46, .semibold, CGRect(x: 60, y: 1060, width: 780, height: 70))
    }

    private static let back = table(
        title: "Поживна цінність на 100 г",
        rows: [("Енергетична цінність", "543 кДж / 130 ккал"), ("Жири", "8,1 г"), ("з них насичені", "1,2 г"),
               ("Вуглеводи", "8,3 г"), ("з них цукри", "4,0 г"), ("Білки", "5,2 г"), ("Сіль", "1,1 г")]
    )

    /// Two printing mistakes a camera makes: a letter in a number and a value without its unit.
    static let hardLabel = table(
        title: "Wartość odżywcza w 100 g",
        rows: [("Wartość energetyczna", "1569 kJ / 375 kcal"), ("Tłuszcz", "5,8 g"), ("w tym kwasy nasycone", "O,5 g"),
               ("Węglowodany", "6,1 g"), ("w tym cukry", "3,29"), ("Białko", "72 g"), ("Sól", "0,8 g")]
    )

    /// Overlapping screenshots of one long delivery menu: a sold-out dish, a price that could be a weight, sauces and dairy.
    static var menu: [Data] {
        let dishes: [(name: String, details: String, size: String, price: String, isSoldOut: Bool)] = [
            ("Скляна курка", "Хрустка курка в солодко-гострому соусі, кунжут", "350 г", "239 ₴", false),
            ("Подвійна курка з рисом", "Куряче філе, рис, соус теріякі, овочі", "520 г", "345 ₴", false),
            ("Борщ український", "Буряк, капуста, картопля, яловичина, сметана", "350 г", "145 ₴", true),
            ("Салат з куркою та авокадо", "Куряче філе, авокадо, томати, айсберг", "280 г", "245 ₴", false),
            ("Сібас на грилі", "Сібас, лимон, зелень, оливкова олія", "350 г", "420 ₴", false),
            ("Паста карбонара", "Паста, бекон, вершки, пармезан", "320 г", "235 ₴", false),
            ("Рис з овочами", "Рис, броколі, морква, перець", "200 г", "95 ₴", false),
        ]
        let card: CGFloat = 300
        let page = draw(CGSize(width: 1000, height: card * CGFloat(dishes.count))) { size in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            for (index, dish) in dishes.enumerated() {
                let y = card * CGFloat(index)
                UIColor(white: 0.85, alpha: 1).setFill()
                UIRectFill(CGRect(x: 40, y: y, width: 920, height: 2))
                text(dish.name, 44, .bold, CGRect(x: 40, y: y + 34, width: 640, height: 60))
                text(dish.details, 32, .regular, CGRect(x: 40, y: y + 100, width: 620, height: 90), .left, UIColor(white: 0.35, alpha: 1))
                text(dish.size, 34, .regular, CGRect(x: 40, y: y + 206, width: 160, height: 50))
                text(dish.isSoldOut ? "Немає в наявності" : dish.price, 38, .semibold, CGRect(x: 220, y: y + 204, width: 420, height: 56))
                UIColor(red: 0.86, green: 0.72, blue: 0.52, alpha: 1).setFill()
                UIBezierPath(roundedRect: CGRect(x: 720, y: y + 40, width: 230, height: 220), cornerRadius: 24).fill()
            }
        }
        guard let whole = UIImage(data: page) else { return [] }
        return stride(from: CGFloat(0), through: whole.size.height - 900, by: 600).map { top in
            draw(CGSize(width: 1000, height: 900)) { _ in whole.draw(at: CGPoint(x: 0, y: -top)) }
        }
    }

    /// The page of one dish, with what can be added to it.
    static let dish = draw(CGSize(width: 1000, height: 1100)) { size in
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        text("Скляна курка", 56, .bold, CGRect(x: 50, y: 60, width: 900, height: 80))
        text("350 г", 36, .regular, CGRect(x: 50, y: 160, width: 300, height: 50))
        text("Хрустка курка в солодко-гострому соусі, кунжут", 36, .regular, CGRect(x: 50, y: 230, width: 900, height: 60))
        text("239 ₴", 44, .semibold, CGRect(x: 50, y: 320, width: 400, height: 70))
        text("Додатково", 46, .bold, CGRect(x: 50, y: 470, width: 600, height: 70))
        for (index, extra) in [("Подвійна курка", "+60 ₴"), ("Рис", "+45 ₴"), ("Соус теріякі", "+25 ₴")].enumerated() {
            let y = 580 + 120 * CGFloat(index)
            text(extra.0, 40, .regular, CGRect(x: 50, y: y, width: 560, height: 60))
            text(extra.1, 40, .regular, CGRect(x: 700, y: y, width: 250, height: 60), .right)
        }
    }

    static let supplement = table(
        title: "Склад на 2 капсули",
        rows: [("Вітамін D3", "50 мкг (2000 МО)"), ("Вітамін C", "80 мг"), ("Магній", "100 мг"), ("Цинк", "10 мг"), ("Селен", "55 мкг")]
    )

    /// The top of a delivery app with invented details about a person, for the sheet before sending.
    static let order = draw(CGSize(width: 1000, height: 900)) { size in
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        for (index, line) in [
            "вул. Вигадана, 12, кв. 5", "Тест Тестенко", "+380 00 123 45 67", "Сібас на грилі 350 г", "Рис з овочами 200 г", "Лимонад 300 мл",
        ].enumerated() {
            text(line, 48, index < 3 ? .regular : .bold, CGRect(x: 50, y: 60 + CGFloat(index) * 130, width: 900, height: 80))
        }
    }

    static let plate = draw(CGSize(width: 1200, height: 900)) { size in
        UIColor(red: 0.55, green: 0.42, blue: 0.30, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        UIColor(white: 0.97, alpha: 1).setFill()
        UIBezierPath(ovalIn: CGRect(x: 220, y: 70, width: 760, height: 760)).fill()
        UIColor(red: 0.80, green: 0.55, blue: 0.28, alpha: 1).setFill()
        UIBezierPath(ovalIn: CGRect(x: 340, y: 260, width: 300, height: 220)).fill()
        UIColor(red: 0.90, green: 0.86, blue: 0.70, alpha: 1).setFill()
        UIBezierPath(ovalIn: CGRect(x: 620, y: 380, width: 260, height: 260)).fill()
    }

    static func table(title: String, rows: [(String, String)]) -> Data {
        draw(CGSize(width: 1000, height: 260 + 110 * CGFloat(rows.count))) { size in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            text(title, 50, .bold, CGRect(x: 50, y: 60, width: 900, height: 80))
            for (index, row) in rows.enumerated() {
                let y = 190 + 110 * CGFloat(index)
                UIColor.black.setFill()
                UIRectFill(CGRect(x: 50, y: y - 16, width: 900, height: 3))
                text(row.0, 42, .regular, CGRect(x: 50, y: y, width: 520, height: 70))
                text(row.1, 42, .semibold, CGRect(x: 580, y: y, width: 370, height: 70), .right)
            }
        }
    }

    static func draw(_ size: CGSize, _ body: (CGSize) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { _ in body(size) }
    }

    static func text(
        _ string: String, _ size: CGFloat, _ weight: UIFont.Weight, _ frame: CGRect, _ alignment: NSTextAlignment = .left,
        _ color: UIColor = .black
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        NSAttributedString(string: string, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style,
        ]).draw(with: frame, options: .usesLineFragmentOrigin, context: nil)
    }
}
#endif
