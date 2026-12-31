import Foundation

/// Words that say what a message wants, in the comparison form of `TextNormalizer.words`.
enum IntentWords {
    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map { TextNormalizer.words(String($0)).first ?? String($0) })
    }

    static let suggest = set("""
        підбери підберіть порадь порадьте порекомендуй порекомендуйте запропонуй запропонуйте suggest recommend poleć polec \
        doradź doradz zaproponuj
        """)
    static let question = set("що чого what co")
    static let ordering = set("""
        замовити з'їсти поїсти взяти обрати вибрати приготувати order eat have get cook choose zamówić zamowic zjeść zjesc \
        wybrać wybrac ugotować ugotowac
        """)

    // MARK: Changing what is there

    static let remove = set("""
        відміни відмініть відмінити прибери приберіть прибрати видали видаліть видалити скасуй скасуйте викресли убери зітри remove \
        delete drop cancel undo usuń usun skasuj cofnij
        """)
    /// "Подвійну курку відмовили", "подвійної курки немає": the kitchen took it off the order.
    static let refused = missing.union(set("відмовили відмовились відмовилися refused odmówili odmowili"))
    /// Not on the menu or not in the house. It says nothing about food that was eaten.
    static let missing = set("""
        немає нема закінчився закінчилась закінчилася закінчилось закінчилося закінчились закінчилися unavailable brak zabrakło zabraklo \
        skończyły skonczyly skończył skonczyl
        """)
    /// With a negation in front the same: "сібас не привезли", "they didn't bring the bread".
    static let bring = set("""
        привезли привіз принесли приніс дали поклали доставили bring brought deliver delivered serve served przywieźli przywiezli \
        przynieśli przyniesli dali dostarczyli
        """)
    static let without = set("без without no bez")
    static let instead = set("замість instead zamiast")
    /// "Заміни гречку на рис"
    static let replace = set("заміни замініть замінити поміняй поміняйте зміни змініть replace swap change zamień zamien zmień zmien podmień podmien")
    /// "Зменш курку до 150 г", "збільш гречку на 50 г"
    static let reduce = set("зменш зменште зменшити reduce decrease lower zmniejsz")
    static let enlarge = set("збільш збільште збільшити increase raise zwiększ zwieksz")
    static let greater = set("більше больше more więcej wiecej")
    static let smaller = set("менше меньше less fewer mniej")
    static let add = set("додай додайте добав добавте add dodaj")
    static let move = set("перенеси перенесіть перенести пересунь move przenieś przenies")
    static let again = set("повтори повторіть повторити repeat again powtórz powtorz")
    /// "Те саме", "так само", "same as yesterday", "to samo"
    static let same = set("саме само самий саму same samo")
    static let that = set("те так такий таку такий такого the as to tak")
    static let correct = set("""
        було була був були насправді виправ виправте зміни змініть точніше помилка помилився помилилась was were actually fix \
        change correct wrong було bylo była byla był byl popraw zmień zmien właściwie wlasciwie
        """)
    /// The part of `correct` that can only be an order. "Була" may also describe new food.
    static let correctOrder = set("виправ виправте зміни змініть fix change correct popraw zmień zmien").union(reduce).union(enlarge)
    static let no = set("ні no nie")
    static let yes = set("так ага угу yes yeah yep tak")
    /// "Ті самі" and "інші" as answers to whether food was logged already.
    static let sameOnes = set("та ті цей ця ці самі сама той those these te")
    static let other = set("інший інша інші другий друга нові нова other others different new inne inny nowe")
    static let interjections = set("ой oops ups")
    static let now = set("зараз щойно тепер now teraz właśnie wlasnie")
    /// "Ой, 150 г", "а ні, 150": takes back what was just said.
    static let oops = no.union(interjections)
    static let negation = set("не not didn't didnt don't dont doesn't haven't hasn't hadn't wasn't weren't never nie")
    static let but = set("а але but ale")
    static let skip = set("пропустив пропустила пропустили пропускаю skipped skip pominąłem pominalem pominęłam pominelam")
    /// The mark a skipped meal leaves in the diary.
    static let skipMark = set("пропуск пропуску пропущений пропущене")
    static let entry = set("запис запису записи entry entries wpis wpisu")
    static let last = set("останній останню останнє останнього last latest ostatni ostatnią ostatnia")
    static let this = set("це цей цю його її їх this that it them to ten tę te go ją")

    // MARK: Eating

    static let mealVerbs = set("""
        снідав снідала снідали обідав обідала обідали вечеряв вечеряла вечеряли їв їла їли ate had eat jadłem jadlem jadłam jadlam
        """)
    static let drinkVerbs = set("""
        пив пила пили випив випила випили допив допила допили доп'ю допью вип'ю drank drink drunk wypiłem wypilem wypiłam \
        wypilam piłem pilem piłam pilam
        """)
    static let finish = set("""
        допив допила допили доїв доїла доїли доп'ю доїм finish finished dopiłem dopilem dopiłam dopilam dojadłem dojadlem dojadłam dojadlam
        """)
    /// Said as one word. "Не доїв" is `finish` after a negation.
    static let unfinished = set("недоїв недоїла недоїли недопив недопила недопили")
    static let thrownAway = set("""
        викинув викинула викинули вилив вилила вилили threw thrown throw poured tossed discarded wyrzuciłem wyrzucilem wyrzuciłam \
        wyrzucilam wylałem wylalem wylałam wylalam
        """)
    static let spoiled = set("зіпсувався зіпсувалась зіпсувалася зіпсувалося скис скисло скисла протух протухла протухло spoiled rotten zepsuł zepsul zepsuło zepsulo")
    /// Kept for later, whatever is said next.
    static let carry = set("""
        забрав забрала забрали забираю заберу відклав відклала відклали відкладу took take kept keep saved save zabrałem zabralem \
        zabrałam zabralam zabieram odłożyłem odlozylem odłożyłam odlozylam
        """)
    /// Left for later when a meal is named, and otherwise left on the plate.
    static let leave = set("""
        залишив залишила залишили залишаю залишу лишив лишила лишили left leave leaving zostawiłem zostawilem zostawiłam zostawilam
        """)
    /// "Взяв сібаса на вечерю" is the fish of this lunch when lunch has one, and new food otherwise.
    static let take = set("взяв взяла взяли wziąłem wzialem wzięłam wzielam")
    /// Where food taken along goes. Never part of its name.
    static let along = set("додому домому дому собою собі home away out go me wynos domu sobą soba")
    static let rest = set("решта решту решти залишок залишку rest remainder reszta resztę reszte reszty")
    static let more = set("ще another more jeszcze")
    /// Says where the food came from, and not that it was eaten.
    static let made = set("""
        зробив зробила зробили приготував приготувала приготували зварив зварила купив купила купили made cooked prepared bought zrobiłem \
        zrobilem zrobiłam zrobilam ugotowałem ugotowalem ugotowałam ugotowalam kupiłem kupilem kupiłam kupilam
        """)
    static let plan = set("план плані плану заплануй заплануйте запланувати plan planned zaplanuj planie")
    static let notYet = set("ще yet jeszcze")
    static let toEat: [String: MealSlot] = ["снідати": .breakfast, "обідати": .lunch, "вечеряти": .dinner]
    /// "Вечеря була така, як планував"
    static let asPlanned = set("""
        планував планувала планували запланував запланувала запланували заплановане заплановану запланована запланований планом така такий такою \
        planowałem planowalem planowałam planowalam planowane zaplanowane such
        """)
    /// Before a meal: it says when something is eaten, or where it goes.
    static let toward = set("на до під в у for to at during na do w")

    // MARK: Amounts

    static let total = set("всього усього разом загалом весь все total altogether overall razem łącznie lacznie")
    /// "All of it" and "everything" as an answer to how much.
    static let everything = set("""
        все усе весь увесь вся уся всю усю цілий ціла ціле цілу повністю цілком all everything whole entire completely wszystko \
        całość calosc cały caly całą cala całe cale całkiem calkiem
        """)
    static let only = set("тільки лише лиш всього усього only just tylko")
    static let almost = set("майже almost nearly prawie")
    /// Answers that leave the amount open.
    static let vague = set("""
        трохи трішки троха небагато багато кілька знаю пам'ятаю майже bit little some lot much know remember few almost nearly \
        trochę troche dużo duzo wiem pamiętam pamietam prawie
        """)
    /// "Одне 60 г"
    static let one = set("один одна одне одну одного однієї one single jeden jedna jedno jedną")
    static let perPortion = set("порцію порції кожну кожній portion each serving porcję porcje")
    static let mine = set("моя моє мою частина частину половина половину my mine part half moja moją część czesc połowa polowa")
    static let budgetQuestion = set("скільки how ile")
    static let budget = set("""
        калорій калорії ккал білка білків залишилось залишилося лишилось лишилося left calories kcal protein eaten kalorii \
        zostało zostalo białka bialka
        """)

    // MARK: Answers to a review on screen

    static let confirm = set("""
        так ага ок окей окей добре гаразд вірно правильно точно все записуй запиши записати запишіть підтверджую зберегти збережи \
        yes yeah yep ok okay correct right confirm save log it that's tak dobrze zapisz potwierdzam zgadza się sie
        """)
    static let dismiss = set("""
        ні скасуй скасувати відміна відміни забудь прибери no cancel dismiss discard forget it nevermind nie anuluj
        """)
    /// A refusal only after a negation: "не треба".
    static let needed = set("треба потрібно хочу need want trzeba potrzebne chcę chce")
    /// The same: "не записуй".
    static let saving = set("записуй запиши записувати зберігай збережи save log zapisuj zapisz")
    static let greetings = set("привіт вітаю hello hi hey cześć czesc hej")
    static let politeness = set("будь ласка дякую please thanks thank you proszę prosze dzięki dzieki")
    static let smallTalk = set("""
        привіт вітаю дякую спасибі добрий доброго доброго день дня ранок ранку вечір вечора ок окей добре так ні hello hi hey \
        thanks thank you good morning evening ok okay yes no cześć czesc hej dziękuję dziekuje dzięki dzieki dzień dzien dobry tak nie
        """)

    /// Drinks are often named with a bare number of litres: "пиво 0,5".
    static let drinks = ["пив", "вод", "сік", "сок", "кол", "молок", "кефір", "вин", "квас", "лимонад", "компот", "узвар", "чай",
                         "beer", "water", "juice", "cola", "milk", "wine", "lemonade", "piw", "wod", "sok", "mlek", "win"]

    static let weight = set("вага важу зважився зважилась зважилася weight weigh waga ważę waze")

    // MARK: Medicine

    /// Beginnings of words about medicine. Pills are recorded in their own place and never from a sentence.
    static let medicine = ["таблет", "пігулк", "капсул", "ліки", "ліків", "антибіот", "препарат", "вітамін", "pill", "tablet", "capsule",
                           "medicine", "medication", "vitamin", "tabletk", "lekarstw", "kapsuł", "kapsul", "witamin"]
    /// Said of medicine and never of food. "Took" and "biorę" fit both, so they are not here.
    static let medicineVerbs = set("""
        приймаю приймає приймаємо приймають приймав приймала приймали прийняв прийняла прийняли przyjmuję przyjmuje przyjął \
        przyjęła zażywam zażywa zażył zażyła
        """)
    /// Supplements and medicines that people name without "pill". They count as the thing taken, not as a part of a food:
    /// "молоко з кальцієм" and "sok multiwitamina" are drinks.
    static let supplements = [
        "мультивітамін", "омега", "магній", "магнію", "кальцій", "кальцію", "цинк", "залізо", "заліза", "йод", "селен", "калій", "калію",
        "мелатонін", "креатин", "пробіотик", "фолієв", "аскорбін", "глюкозамін", "коензим", "парацетамол", "ібупрофен", "нурофен", "аспірин",
        "анальгін", "цитрамон", "но-шп", "панадол", "спазмалгон", "терафлю", "мезим", "панкреатин", "корвалол", "валідол", "валеріан",
        "лоратадин", "цетрин", "метформін", "еутирокс", "левотироксин", "конкор", "омез", "сорбекс", "смект",
        "multivitamin", "omega", "magnesium", "calcium", "zinc", "iron", "iodine", "selenium", "potassium", "melatonin", "creatine",
        "probiotic", "folic", "glucosamine", "coenzyme", "paracetamol", "acetaminophen", "ibuprofen", "nurofen", "aspirin", "metformin",
        "levothyroxine", "multiwitamin", "magnez", "wapń", "wapn", "cynk", "żelazo", "zelazo", "kreatyn", "probiotyk", "aspiryn", "ibuprom",
        "apap",
    ]
    /// Endings that international names of medicines share: "амоксицилін", "омепразол", "lisinopril".
    static let medicineEndings = [
        "цилін", "міцин", "празол", "сартан", "оприл", "олол", "статин", "профен", "тадин", "зепам", "cillin", "mycin", "prazole", "prazol",
        "sartan", "opril", "olol", "statin", "profen", "tadine", "zepam",
    ]
    /// "D3 2000", "B12 1000", "Q10", in either script. A2 is a kind of milk and E150 a colour, so not every letter with a
    /// number is a vitamin.
    static let vitaminCodes: Set<String> = Set(
        ["b", "в"].flatMap { letter in ["1", "2", "3", "5", "6", "7", "9", "12"].map { letter + $0 } }
            + ["d2", "d3", "д2", "д3", "k1", "k2", "к1", "к2", "q10"]
    )

    // MARK: Around a food name

    /// Orders to the app and small talk around a food name.
    static let fillers = [
        remove, refused, bring, replace, reduce, enlarge, greater, smaller, add, suggest, correct, carry, leave, take, along, move, again, skip, more,
        instead, unfinished, thrownAway, spoiled, plan, negation, almost, skipMark, entry, last, interjections, rest, now, made,
        politeness, greetings, asPlanned,
    ].reduce(set("""
        порахуй порахуйте запиши запишіть запишу записую записати врахуй занеси беру замовив замовила замовили тільки лише будь ласка мені \
        сьогодні ще також потім решту залишок log count track record ordered order please only just also i my some the a an \
        записав записала записано додав додала додано logged added recorded zapisałem zapisałam dodałem dodałam any yet there they we \
        have eat drink finish їсти пити jeść jesc pić pic policz zapisz zamówiłem zamowilem tylko proszę prosze зжер стрескав
        """)) { $0.union($1) }
}
