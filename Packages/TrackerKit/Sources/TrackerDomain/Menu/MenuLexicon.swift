/// Words that decide what a line on a menu screenshot is, in Ukrainian, English and Polish.
enum MenuLexicon {
    // MARK: Units

    static func currency(_ token: String) -> MenuCurrency? {
        switch token {
        case "₴", "грн", "гривень", "гривні", "гривня", "uah": .uah
        case "zł", "zl", "pln", "зл", "złotych": .pln
        case "€", "eur", "євро", "euro": .eur
        case "$", "usd": .usd
        case "£", "gbp": .gbp
        default: nil
        }
    }

    /// Unit and how many of it one printed unit is.
    static func size(_ word: String) -> (unit: MeasureUnit, factor: Rational)? {
        switch word {
        // A lone "r" after a number is a misread "г".
        case "г", "гр", "грам", "грама", "грамів", "g", "gr", "gram", "grams", "gramów", "r": (.gram, 1)
        case "кг", "kg": (.gram, 1000)
        case "мл", "ml": (.milliliter, 1)
        case "л", "l", "літр", "літра", "litr", "liter", "litre": (.milliliter, 1000)
        default: nil
        }
    }

    static func energyUnit(_ word: String) -> NutrientUnit? {
        switch word {
        case "ккал", "kcal", "калорій", "калорії", "cal", "calories": .kcal
        case "кдж", "kj": .kJ
        default: nil
        }
    }

    static let energyLabels: Set<String> = [
        "калорійність", "ккал", "kcal", "calories", "energy", "kalorie", "kaloryczność",
    ]

    static func macro(_ word: String) -> NutrientID? {
        switch word {
        case "білки", "білок", "білка", "білків", "протеїн", "протеїну", "protein", "proteins", "białko",
             "białka": .protein
        case "жири", "жирів", "жир", "жиру", "fat", "fats", "tłuszcz", "tłuszcze", "tłuszczu": .fat
        case "вуглеводи", "вуглеводів", "вугл", "carbs", "carb", "carbohydrate", "carbohydrates", "węglowodany",
             "węglowodanów": .carbohydrate
        default: nil
        }
    }

    /// One-letter macro keys. They count only when at least two of one set stand together, because "в"
    /// is also a preposition.
    static let macroLetters: [[String: NutrientID]] = [
        ["б": .protein, "ж": .fat, "в": .carbohydrate, "у": .carbohydrate],
        ["p": .protein, "f": .fat, "c": .carbohydrate],
        ["b": .protein, "t": .fat, "w": .carbohydrate],
    ]

    /// "КБЖВ 450/25/12/40": the letters name the numbers that follow.
    static let macroCodes: [String: [NutrientID]] = [
        "бжв": [.protein, .fat, .carbohydrate], "бжу": [.protein, .fat, .carbohydrate],
        "кбжв": [.energy, .protein, .fat, .carbohydrate], "кбжу": [.energy, .protein, .fat, .carbohydrate],
        "btw": [.protein, .fat, .carbohydrate], "pfc": [.protein, .fat, .carbohydrate],
    ]

    /// Heading above the numbers. It says nothing about the dish itself.
    static let nutritionHeading = PhraseTable<Void>([
        ("харчова цінність,поживна цінність,енергетична цінність,харчова та енергетична цінність,"
            + "енергетична та харчова цінність,nutrition,nutrition facts,nutritional value*,nutrition information,"
            + "wartość odżywcza,wartości odżywcze,wartość energetyczna,кбжв,кбжу,бжв,бжу", ()),
    ])

    static let startingFrom: Set<String> = ["від", "from", "od"]
    static let sizeLabels: Set<String> = [
        "вага", "вихід", "маса", "порція", "об'єм", "ок", "приблизно", "близько", "weight", "size", "approx", "waga",
        "porcja", "ok",
    ]

    // MARK: Lines that are not dishes

    static let soldOut = PhraseTable<Void>([
        ("немає в наявності,немає у наявності,нема в наявності,нема у наявності,немає в продажу,закінчилось,"
            + "закінчилося,закінчився,закінчилась,закінчилися,закінчились,недоступно,недоступний,недоступна,"
            + "недоступне,недоступні,тимчасово недоступн*,тимчасово відсутн*,розпродано,розкуплено,стоп-лист,sold out,"
            + "sold-out,out of stock,unavailable,currently unavailable,not available,niedostępn*,chwilowo niedostępn*,"
            + "wyprzedan*,brak w ofercie,brak w menu", ()),
    ])
    /// Short marks that mean "sold out" only when nothing else is on the line.
    static let soldOutAlone = PhraseTable<Void>([
        ("brak,немає,нема,закінчено,відсутній,відсутня,відсутнє,відсутні", ()),
    ])

    /// One of these anywhere makes the whole line, price included, part of the app and not of a dish.
    static let service = PhraseTable<Void>([
        ("доставк*,доставлен*,кур'єр*,самовивіз*,кошик*,промокод*,знижк*,безкоштовн*,кешбек*,бонус*,"
            + "мінімальн* замовлен*,мін замовлен*,до сплати,сервісн* збір,оформити замовлення,переглянути замовлення,"
            + "відгук*,відкрито до,відкрито з,зачинено до,працюємо з", ()),
        ("delivery,free delivery,basket,view cart,your cart,promo code,discount*,voucher*,minimum order,min order,"
            + "service fee,subtotal,checkout,reviews,open until,opens at", ()),
        ("dostaw*,darmow*,koszyk*,zniżk*,rabat*,promocj*,kod rabatowy,minimaln* zamówien*,opłata serwisowa,opini*,"
            + "do zapłaty", ()),
    ])

    /// Buttons, tabs and badges. They count only when nothing else is on the line.
    static let interface = PhraseTable<Void>([
        ("додати,додано,замовити,замовлення,обрати,вибрати,змінити,видалити,детальніше,докладніше,показати,"
            + "переглянути,дивитися,дивитись,усі,всі,все,ще,більше,назад,пошук,шукати,меню,інфо,інформація,про заклад,"
            + "головна,профіль,обране,фільтр,фільтри,сортування,готово,закрити,скасувати,продовжити,далі,кількість,"
            + "поділитися,увійти,разом,всього,сума,чайові,рейтинг,відкрито,зачинено,закрито,за,в,у,до,шт", ()),
        ("хіт,хіт продажів,топ,топ продажів,новинка,нове,новий,акція,акції,популярно,рекомендуємо,вибір гостей,"
            + "вибір шефа,бестселер,спеціальна пропозиція,спецпропозиція,промо,гостре,гостра,гострий,хв,хвилин,км,м",
         ()),
        ("add,added,add to cart,add to order,order,order now,choose,select,edit,remove,details,see all,show all,"
            + "show more,view all,view,more,all,back,search,menu,info,about,home,profile,orders,favourites,favorites,"
            + "filter,filters,sort,done,close,cancel,continue,next,quantity,share,log in,sign in,total,tip,rating,"
            + "open,closed,for", ()),
        ("bestseller,best seller,hit,new,top,promo,special offer,most liked,spicy,min,mins,km,off", ()),
        ("dodaj,dodano,zamów,zamów teraz,wybierz,zmień,usuń,szczegóły,zobacz,zobacz wszystko,pokaż,więcej,wstecz,"
            + "szukaj,informacje,konto,filtry,sortuj,gotowe,zamknij,anuluj,dalej,ilość,zaloguj,razem,suma,napiwek,"
            + "ocena,otwarte,zamknięte,nowość,polecamy,ostre,do,za", ()),
    ])

    /// Category names. A category directly above a price is a dish after all ("Борщ" under "Супи" is
    /// not listed here, "Комбо 199 ₴" is), so the parser decides from what follows.
    static let category = PhraseTable<Void>([
        ("популярне,популярні страви,основні страви,гарячі страви,перші страви,другі страви,страви,страви на грилі,"
            + "страви дня,страви з м'яса,страви з риби,супи,салати,закуски,холодні закуски,гарячі закуски,гарніри,"
            + "напої,гарячі напої,холодні напої,безалкогольні напої,алкоголь,алкогольні напої,десерти,піца,суші,роли,"
            + "сети,суші та роли,бургери,паста,паста та різото,снеки,сніданки,обіди,бізнес-ланчі,бізнес-ланч,комбо,"
            + "новинки,спеціальні пропозиції,вок,гриль,м'ясо,риба,риба та морепродукти,морепродукти,соуси,додатки,"
            + "хліб,випічка,кава та чай,чай та кава,дитяче меню,веганські страви,боули,поке,шаурма,"
            + "вареники та пельмені,овочі", ()),
        ("popular,most popular,picked for you,mains,main courses,main dishes,starters,appetizers,appetisers,salads,"
            + "soups,desserts,drinks,hot drinks,cold drinks,beverages,sides,side dishes,burgers,pizza,pizzas,sushi,"
            + "rolls,pasta,breakfast,lunch,dinner,offers,combos,sauces,bowls,grill,fish,meat,seafood,kids menu", ()),
        ("popularne,polecane,dania,dania główne,drugie dania,zupy,sałatki,przystawki,napoje,napoje gorące,desery,"
            + "dodatki,pizze,makarony,burgery,śniadania,obiady,lunch dnia,zestawy,sosy,ryby,mięsa,dla dzieci,nowości,"
            + "promocje", ()),
    ])

    /// Starts a list of options for the dish above it.
    static let optionsHeading = PhraseTable<Void>([
        ("оберіть,обери,виберіть,вибери,додатково,додати до страви,на вибір,choose your,choose a,choose an,"
            + "choose up to,select your,extras,add-ons,add ons,add extras,customise,customize,wybierz swój,"
            + "wybierz sos,wybierz dodatki,dodatkowo,dodatki do dania", ()),
    ])

    /// "Додати сир +25 ₴" names an add-on after the button word.
    static let addVerbs: Set<String> = ["додати", "додай", "add", "extra", "dodaj", "+"]
}
