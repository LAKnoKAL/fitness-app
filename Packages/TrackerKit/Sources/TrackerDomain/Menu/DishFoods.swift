/// Ingredients the estimator knows, the words menus use for them, and usual amounts.
///
/// The amounts are rough restaurant portions chosen for this app. They are engineering heuristics, not
/// nutrition data: they only decide how a plate is split, and the assumptions of every estimate say so.
enum DishFoods {
    typealias Row = (ingredient: DishIngredient, words: String)

    static let rows: [Row] = proteins + starches + vegetables + extras + saucesAndFats + drinks
    static let all = Dictionary(uniqueKeysWithValues: rows.map { ($0.ingredient.key, $0.ingredient) })

    static let hiddenOil = DishIngredient(
        key: "hidden_oil", slug: "sunflower_oil", role: .fat, amount: PlateAmount(5, 10, 20), tags: [.oil],
        assumptions: [.hiddenOil], names: [.ukrainian: "Олія для приготування", .english: "Cooking oil"]
    )

    private static func row(
        _ key: String, _ slug: String, _ role: DishPart, _ low: Rational, _ usual: Rational, _ high: Rational,
        _ words: String, tags: Set<FoodTag> = [], generic: FoodTag? = nil, _ assumptions: [DishAssumption] = [],
        uk: String? = nil, en: String? = nil, needsNoFat: Bool = false, whole: Bool = false
    ) -> Row {
        var tags = tags
        if role == .protein, usual >= 100, generic != .main { tags.insert(.main) }
        if role == .vegetable { tags.insert(.vegetables) }
        if role == .sauce { tags.insert(.sauce) }
        var names: [AppLanguage: String] = [:]
        names[.ukrainian] = uk
        names[.english] = en
        return (DishIngredient(
            key: key, slug: slug, role: role, amount: PlateAmount(low, usual, high), tags: tags, genericFor: generic,
            assumptions: assumptions, names: names, needsNoFat: needsNoFat, isServedWhole: whole
        ), words)
    }

    private static let proteins: [Row] = [
        row("chicken", "chicken_breast_roasted", .protein, 110, 150, 200,
            "курк*,курочк*,куряч*,курч*,курятин*,chicken*,kurczak*,kurczęc*",
            tags: [.chicken, .poultry, .meat], generic: .chicken, [.cutNotStated], uk: "Курка", en: "Chicken"),
        row("chicken_breast", "chicken_breast_roasted", .protein, 110, 150, 200,
            "куряч* філе,філе кур*,філе з курк*,куряч* груд*,груд* кур*,chicken breast*,chicken fillet*,"
                + "filet* z kurczak*,pierś z kurczak*,piersi z kurczak*",
            tags: [.chicken, .poultry, .meat], uk: "Куряче філе", en: "Chicken breast"),
        row("chicken_thigh", "chicken_thigh_roasted", .protein, 110, 150, 200,
            "куряч* стегн*,стегн* кур*,стегенц*,філе стегн*,chicken thigh*,ud* z kurczak*",
            tags: [.chicken, .poultry, .meat], uk: "Куряче стегно", en: "Chicken thigh"),
        row("turkey", "turkey_breast_roasted", .protein, 110, 150, 200, "індич*,філе індич*,turkey*,indyk*,indycz*",
            tags: [.poultry, .meat], [.cutNotStated], uk: "Індичка", en: "Turkey"),
        row("beef", "beef_sirloin_steak_broiled", .protein, 110, 150, 200,
            "ялович*,ростбіф*,roast beef,телятин*,теляч*,beef*,veal,wołowin*,cielęcin*",
            tags: [.beef, .meat], generic: .beef, [.cutNotStated], uk: "Яловичина", en: "Beef"),
        row("beef_steak", "beef_sirloin_steak_broiled", .protein, 110, 150, 200,
            "рібай*,філе-міньйон*,філе міньйон*,стриплойн*,ribeye*,rib-eye*,sirloin*,striploin*,filet mignon,rostbef*",
            tags: [.beef, .meat], [.similarFood], uk: "Стейк з яловичини", en: "Beef steak"),
        row("steak", "beef_sirloin_steak_broiled", .protein, 110, 150, 200, "стейк*,steak*,stek,stekiem,steki",
            tags: [.beef, .meat], generic: .main, [.cutNotStated], uk: "Стейк", en: "Steak"),
        row("ground_beef", "ground_beef_80_20_cooked", .protein, 100, 140, 180,
            "ялович* фарш*,фарш* ялович*,ялович* котлет*,котлет* ялович*,"
                + "котлет* з яловичин*,ground beef,beef patty,beef patties,minced beef,"
                + "mielon* wołowin*,kotlet wołowy",
            tags: [.beef, .meat], uk: "Котлета з яловичини", en: "Ground beef"),
        row("pork", "pork_loin_roasted", .protein, 110, 150, 200,
            "свинин*,свиняч*,ошийок,ошийк*,корейк*,карбонад*,pork*,wieprzow*,schab*,karkówk*",
            tags: [.pork, .meat], generic: .pork, [.cutNotStated], uk: "Свинина", en: "Pork"),
        row("bacon", "bacon_cooked", .protein, 15, 25, 40, "бекон*,bacon*,boczek,boczk*",
            tags: [.pork, .meat], needsNoFat: true),
        row("ham", "ham_sliced", .protein, 25, 40, 60, "шинк*,прошут*,ham,prosciutto,szynk*",
            tags: [.pork, .meat], needsNoFat: true),
        row("sausage", "pork_sausage_cooked", .protein, 80, 120, 160,
            "ковбас*,сосиск*,сардельк*,пеперон*,салям*,чоризо,sausage*,pepperoni,salami*,chorizo,kiełbas*,parówk*",
            tags: [.pork, .meat], [.similarFood], uk: "Ковбаски", en: "Sausages", needsNoFat: true),
        row("salmon", "salmon_atlantic_farmed_cooked", .protein, 110, 150, 190,
            "лосос*,сьомг*,семг*,salmon*,łosoś,łososi*",
            tags: [.fish]),
        row("trout", "salmon_atlantic_farmed_cooked", .protein, 120, 150, 180, "форел*,trout*,pstrąg*",
            tags: [.fish], [.similarFood], uk: "Форель", en: "Trout", whole: true),
        row("sea_bass", "sea_bass_cooked", .protein, 120, 150, 180, "сібас*,сибас*,sea bass,seabass,labraks*",
            tags: [.fish], whole: true),
        row("sea_bream", "sea_bass_cooked", .protein, 120, 150, 180, "дорад*,dorad*,sea bream",
            tags: [.fish], [.similarFood], uk: "Дорадо", en: "Sea bream", whole: true),
        row("cod", "cod_cooked", .protein, 110, 150, 190, "тріск*,cod,dorsz*", tags: [.fish]),
        row("white_fish", "cod_cooked", .protein, 110, 150, 190,
            "хек,хека,хеком,минта*,судак*,палтус*,окун*,камбал*,щук*,короп*,hake,pollock,halibut,perch,mintaj*,"
                + "sandacz*",
            tags: [.fish], [.similarFood], uk: "Біла риба", en: "White fish"),
        row("fish", "cod_cooked", .protein, 110, 150, 190,
            "риба,риби,рибу,рибою,рибн*,рибк*,fish,ryba,ryby,rybę,rybą,rybn*",
            tags: [.fish], generic: .fish, [.similarFood], uk: "Риба", en: "Fish"),
        row("mackerel", "mackerel_cooked", .protein, 100, 130, 170, "скумбр*,mackerel*,makrel*", tags: [.fish]),
        row("herring", "herring_pickled", .protein, 50, 70, 100, "оселед*,herring*,śled*",
            tags: [.fish], needsNoFat: true),
        row("tuna", "tuna_canned_in_water", .protein, 60, 80, 110, "тунець,тунц*,tuna*,tuńczyk*",
            tags: [.fish], [.similarFood], uk: "Тунець", en: "Tuna"),
        row("shrimp", "shrimp_cooked", .protein, 70, 100, 140, "креветк*,креветок,shrimp*,prawn*,krewet*",
            tags: [.seafood]),
        row("seafood", "shrimp_cooked", .protein, 70, 110, 150,
            "морепродукт*,морськ* коктейл*,краб*,мідії,мідій,мідіями,кальмар*,восьмин*,гребінц*,морськ* гребін*,seafood*,crab*,mussel*,squid,calamari,"
                + "octopus,scallop*,owoc* morza,małż*,kalmar*,ośmiornic*",
            tags: [.seafood], generic: .seafood, [.similarFood], uk: "Морепродукти", en: "Seafood"),
        // Crab sticks are made of white fish.
        row("surimi", "shrimp_cooked", .protein, 50, 80, 120,
            "крабов* паличк*,паличк* краб*,сурімі,crab stick*,surimi,paluszk* krabow*",
            tags: [.fish, .seafood], [.similarFood], uk: "Крабові палички", en: "Crab sticks", needsNoFat: true),
        row("egg", "egg_hard_boiled", .protein, 50, 60, 110,
            "яйце,яйця,яєць,яйцем,яйцями,яйце пашот,яйцем пашот,egg,eggs,poached egg*,jajko,jajka,jajkiem,jajek",
            tags: [.egg], needsNoFat: true),
        row("fried_egg", "egg_fried", .protein, 90, 120, 170, "яєчня,яєчню,яєчнею,fried egg*,scrambled egg*,jajecznic*",
            tags: [.egg], needsNoFat: true),
        row("tofu", "tofu_firm", .protein, 90, 120, 160, "тофу,tofu", tags: [.soy, .legumes]),
        row("chickpeas", "chickpeas_cooked", .protein, 50, 80, 120, "нут,нуту,нутом,chickpea*,ciecierzyc*",
            tags: [.legumes]),
        row("falafel", "chickpeas_cooked", .protein, 80, 110, 150, "фалафел*,falafel*",
            tags: [.legumes], [.similarFood], uk: "Фалафель", en: "Falafel"),
        row("lentils", "lentils_cooked", .protein, 80, 120, 170, "сочевиц*,lentil*,soczewic*", tags: [.legumes]),
        row("beans", "kidney_beans_cooked", .protein, 50, 80, 120, "квасол*,beans,kidney bean*,fasol*",
            tags: [.legumes]),
    ]

    private static let starches: [Row] = [
        row("rice", "rice_white_cooked", .starch, 130, 170, 220, "рис,рису,рисом,рисі,рисов*,rice,ryż,ryżu,ryżem",
            tags: [.rice], generic: .rice),
        row("brown_rice", "rice_brown_cooked", .starch, 130, 170, 220,
            "бур* рис,бур* рису,бур* рисом,brown rice,brązow* ryż*,ryż* brązow*",
            tags: [.rice]),
        row("buckwheat", "buckwheat_roasted_cooked", .starch, 130, 170, 220,
            "гречк*,гречан* каш*,buckwheat*,kasz* grycz*"),
        row("bulgur", "bulgur_cooked", .starch, 120, 160, 210, "булгур*,bulgur*", tags: [.gluten]),
        row("couscous", "couscous_cooked", .starch, 120, 160, 210, "кускус*,кус-кус*,couscous*,kuskus*",
            tags: [.gluten]),
        row("quinoa", "quinoa_cooked", .starch, 110, 150, 190, "кіноа,quinoa*,komos*"),
        row("pasta", "pasta_cooked", .starch, 170, 210, 270,
            "паста,пасти,пасту,пастою,спагет*,макарон*,пенне,фетучін*,фетучин*,феттучіне,тальятел*,лінгвін*,pasta*,"
                + "spaghetti,penne,fettuccine,tagliatelle,linguine,makaron*", tags: [.gluten]),
        row("noodles", "pasta_cooked", .starch, 150, 200, 260,
            "локшин*,рисов* локшин*,гречан* локшин*,скляна локшина,удон*,соба,noodle*,rice noodle*,udon*,soba",
            tags: [.gluten], [.similarFood], uk: "Локшина", en: "Noodles"),
        row("egg_noodles", "pasta_cooked", .starch, 150, 200, 260, "яєчн* локшин*,локшин* яєчн*,egg noodle*,makaron* jajeczn*",
            tags: [.gluten, .egg], [.similarFood], uk: "Яєчна локшина", en: "Egg noodles"),
        row("fries", "french_fries", .starch, 100, 140, 180,
            "картопл* фрі,картоплян* фрі,фрі,french fries,fries,frytk*",
            tags: [.potatoes], needsNoFat: true),
        row("mashed_potatoes", "potatoes_mashed", .starch, 140, 180, 230,
            "картопл* пюре,картоплян* пюре,пюре картопл*,пюре з картопл*,пюре,mashed potato*,mash,puree ziemniacz*,"
                + "ziemniak* puree,puree",
            tags: [.potatoes, .dairy], needsNoFat: true),
        row("baked_potatoes", "potatoes_baked", .starch, 140, 180, 230,
            "запечен* картопл*,картопл* запечен*,картопл* по-селянськи,baked potato*,roasted potato*,potato wedge*,"
                + "ziemniak* pieczon*,pieczon* ziemniak*", tags: [.potatoes]),
        row("potatoes", "potatoes_boiled", .starch, 140, 180, 230, "картопл*,картоплян*,potato*,ziemniak*,ziemniacz*",
            tags: [.potatoes], generic: .potatoes),
        row("bread", "bread_white", .starch, 40, 60, 90,
            "хліб,хліба,хлібом,багет*,булк*,булочк*,чіабат*,пампушк*,бріош*,bread,bun,buns,brioche,baguette*,"
                + "ciabatta*,bułk*,bagietk*,chleb*,pieczyw*",
            tags: [.bread, .gluten], generic: .bread, needsNoFat: true),
        row("toast", "bread_white_toasted", .starch, 25, 40, 70,
            "тост*,грінк*,грінок,крутон*,сухарик*,toast*,crouton*,grzank*,grzanek",
            tags: [.bread, .gluten], needsNoFat: true),
        row("tortilla", "tortilla_flour", .starch, 55, 70, 95,
            "тортиль*,тортіль*,лаваш*,піта,піті,пітою,tortill*,lavash,pita,wrap*",
            tags: [.bread, .gluten], needsNoFat: true),
        row("pizza_dough", "bread_white", .starch, 170, 230, 290, "тіст* для піц*,pizza dough",
            tags: [.gluten], [.similarFood],
            uk: "Тісто для піци", en: "Pizza dough", needsNoFat: true),
        row("dumpling_dough", "pasta_cooked", .starch, 120, 160, 210, "тіст* для вареник*",
            tags: [.gluten], [.similarFood], uk: "Тісто для вареників", en: "Dumpling dough"),
        row("oatmeal", "oatmeal_cooked_water", .starch, 180, 250, 320,
            "вівсянк*,вівсян* каш*,oatmeal,porridge,owsiank*",
            needsNoFat: true),
    ]

    private static let vegetables: [Row] = [
        ("tomato", "tomato_raw", "томат*,помідор*,чері,tomato*,cherry tomato*,pomidor*"),
        ("cucumber", "cucumber_raw", "огір*,cucumber*,ogór*"),
        ("lettuce", "lettuce_raw",
            "айсберг*,ромен*,романо,рукол*,руккол*,латук*,лист* салат*,салатн* лист*,салат айсберг,салат* ромен*,"
                + "салат* латук*,мікс салат*,lettuce,romaine*,iceberg,arugula,rocket,mixed greens,sałat* lodow*,"
                + "rukol*,roszponk*"),
        ("cabbage", "cabbage_raw", "капуст*,cabbage*,kapust*"),
        ("carrot", "carrot_raw", "моркв*,carrot*,marchew*"),
        ("onion", "onion_raw", "цибул*,цибуля-порей,цибулі-порей,порей,порею,пореєм,шалот*,onion*,shallot*,leek*,scallion*,cebul*,szalotk*"),
        ("bell_pepper", "red_pepper_raw",
            "перець,перцем,перцю,перці,болгарськ* пер*,солодк* пер*,bell pepper*,peppers,papryk*"),
        ("broccoli", "broccoli_cooked", "брокол*,broccoli,brokuł*"),
        ("spinach", "spinach_raw", "шпинат*,spinach,szpinak*"),
        ("mushrooms", "mushrooms_white_raw",
            "гриб,гриби,грибів,грибами,грибн*,печериц*,шампіньйон*,глив*,лисичк*,шиітаке,шіїтаке,шитаке,ерінг*,еринг*,еноки,енокі,"
                + "опеньк*,маслюк*,портобел*,трюфел*,mushroom*,chanterelle*,shiitake,portobello*,truffle,truffles,enoki,pieczark*,"
                + "grzyb*,kurk,kurki,kurkami,borowik*,boczniak*,trufl*"),
        ("beets", "beets_cooked", "буряк*,буряч*,beet,beets,beetroot*,burak*"),
        ("eggplant", "eggplant_cooked", "баклажан*,eggplant*,aubergine*,bakłażan*"),
        ("zucchini", "zucchini_cooked", "кабач*,цукін*,zucchini,courgette*,cukini*"),
        ("corn", "sweet_corn_cooked", "кукурудз*,corn,sweetcorn,kukurydz*"),
    ].map { key, slug, words in row(key, slug, .vegetable, "0.6", 1, "1.5", words) } + [
        row("vegetables", "broccoli_cooked", .vegetable, "0.6", 1, "1.5", "овоч*,vegetable*,veggies,warzyw*",
            generic: .vegetables, [.similarFood], uk: "Овочі", en: "Vegetables"),
    ]

    private static let extras: [Row] = [
        row("mozzarella", "mozzarella_part_skim", .extra, 25, 40, 60, "моцарел*,mozzarell*", tags: [.dairy, .cheese]),
        row("burrata", "mozzarella_part_skim", .extra, 40, 70, 100,
            "бурат*,буррат*,страчател*,страчетел*,burrat*,stracciatell*", tags: [.dairy, .cheese], [.similarFood],
            uk: "Бурата", en: "Burrata"),
        row("pizza_cheese", "mozzarella_part_skim", .extra, 80, 110, 150, "сир для піци,pizza cheese",
            tags: [.dairy, .cheese]),
        row("parmesan", "parmesan", .extra, 8, 15, 25, "пармезан*,пармідж*,грана падано,пекорін*,parmesan*,parmigian*,parmezan*,grana padano,pecorin*",
            tags: [.dairy, .cheese]),
        row("feta", "feta", .extra, 30, 45, 65, "фета,фети,фету,фетою,бринз*,feta,bryndz*", tags: [.dairy, .cheese]),
        row("cheddar", "cheddar", .extra, 15, 25, 40, "чедер*,чеддер*,cheddar*", tags: [.dairy, .cheese]),
        row("cream_cheese", "cream_cheese", .extra, 25, 35, 50,
            "вершков* сир,вершков* сиру,вершков* сиром,крем-сир*,крем сир,крем сиром,сир філадельфі*,"
                + "сиром філадельфі*,крем-чіз*,крем чіз*,крем-сиру,крем сиру,філа,філу,філою,маскарпоне,рікот*,рикот*,креметт*,cream cheese,"
                + "philadelphia cheese,mascarpone,ricott*,serek śmietankow*,serek,serka,serkiem", tags: [.dairy, .cheese]),
        row("cottage_cheese", "cottage_cheese", .extra, 90, 130, 170,
            "творог*,творож*,кисломолочн* сир,кисломолочн* сиру,кисломолочн* сиром,домашн* сир,домашн* сиром,"
                + "cottage cheese,twaróg,twarog*",
            tags: [.dairy, .cheese], [.similarFood], uk: "Кисломолочний сир", en: "Cottage cheese"),
        row("other_cheese", "gouda", .extra, 20, 30, 45,
            "гауд*,едам,едаму,ементал*,емментал*,маасдам*,масдам*,сулугун*,камамбер*,брі,дорблю,дор блю,дор-блю,горгонзол*,рокфор*,блю-чіз*,"
                + "блю чіз*,проволон*,грюєр*,раклет*,халум*,халлум*,адигейськ*,плавлен* сир*,сирок,сирка,сирком,чіз,gouda,edam,"
                + "emmental*,camembert*,brie,gorgonzol*,roquefort*,blue cheese,provolone,gruyere*,gruyère*,raclett*,halloumi*,ementaler*,"
                + "oscyp*,ser* pleśniow*,ser* topion*", tags: [.dairy, .cheese], [.similarFood], uk: "Сир", en: "Cheese"),
        row("cheese", "gouda", .extra, 20, 30, 45, "сир,сиру,сиром,сири,сирн*,cheese*,ser,sera,serem,serow*",
            tags: [.dairy, .cheese], generic: .cheese, [.similarFood], uk: "Сир", en: "Cheese"),
        row("sour_cream", "sour_cream", .extra, 20, 35, 50, "сметан*,крем-фреш,крем фреш,sour cream,creme fraiche,crème fraîche,śmietan*", tags: [.dairy]),
        row("milk", "milk_2_percent", .extra, 20, 40, 80, "молоко,молока,молоком,milk,mleko,mleka,mlekiem",
            tags: [.dairy]),
        row("yogurt", "yogurt_plain_whole", .extra, 40, 70, 120, "йогурт*,дзадзик*,цацик*,тцатцик*,yogurt*,yoghurt*,tzatziki,jogurt*", tags: [.dairy]),
        row("avocado", "avocado_raw", .extra, 40, 60, 90, "авокадо,гуакамоле,avocado*,guacamole,awokado"),
        row("olives", "olives_ripe_canned", .extra, 10, 20, 35,
            "оливки,оливок,оливками,маслин*,olives,oliwki,oliwek,oliwkami"),
        row("hummus", "hummus", .extra, 40, 60, 90, "хумус*,hummus*", tags: [.legumes]),
        row("walnuts", "walnuts", .extra, 8, 15, 25, "волоськ* горіх*,walnut*,orzech* włosk*", tags: [.nuts]),
        row("almonds", "almonds", .extra, 8, 15, 25, "мигдал*,almond*,migdał*", tags: [.nuts]),
        row("cashews", "cashews_raw", .extra, 8, 15, 25, "кеш'ю,кешью,cashew*,nerkow*", tags: [.nuts]),
        row("peanuts", "peanuts_raw", .extra, 8, 15, 25, "арахіс*,peanut*,orzeszk* ziemn*,orzech* ziemn*",
            tags: [.nuts, .legumes]),
        row("peanut_butter", "peanut_butter", .extra, 10, 20, 30,
            "арахісов* паст*,арахісов* масл*,peanut butter,masł* orzechow*",
            tags: [.nuts, .legumes]),
        row("nuts", "walnuts", .extra, 8, 15, 25, "горіх*,горішк*,nuts,orzech*,orzeszk*", tags: [.nuts], generic: .nuts, [.similarFood],
            uk: "Горіхи", en: "Nuts"),
        row("other_nuts", "walnuts", .extra, 8, 15, 25,
            "фісташк*,фундук*,ліщин*,пекан*,макадамі*,кедров* горі*,бразильськ* горі*,pistachio*,hazelnut*,pecan*,macadamia*,pine nut*,brazil nut*,"
                + "pistacj*,laskow*", tags: [.nuts], [.similarFood], uk: "Горіхи", en: "Nuts"),
        row("seeds", "pumpkin_seeds", .extra, 5, 8, 15,
            "гарбузов* насін*,насіння гарбуз*,насіння,seeds,pumpkin seeds,pestk*",
            [.similarFood], uk: "Насіння", en: "Seeds"),
        row("honey", "honey", .extra, 5, 10, 18, "мед,меду,медом,медов*,honey,miód,miod*"),
        row("sugar", "sugar", .extra, 3, 8, 15, "цукор,цукру,цукром,sugar,cukier,cukru,cukrem"),
        row("jam", "jam", .extra, 20, 30, 45, "варення,варенням,джем*,jam,dżem*,konfitur*"),
        row("ice_cream", "vanilla_ice_cream", .extra, 70, 100, 140, "морозив*,пломбір*,ice cream,ice-cream,gelato,lody", tags: [.dairy]),
        row("chocolate", "dark_chocolate_70_85", .extra, 10, 20, 35, "шоколад*,chocolate*,czekolad*", [.similarFood],
            uk: "Шоколад", en: "Chocolate"),
        row("banana", "banana_raw", .extra, 60, 90, 120, "банан*,banana*"),
        row("apple", "apple_raw_with_skin", .extra, 60, 90, 130, "яблук*,яблуч*,apple*,jabłk*"),
        row("strawberries", "strawberries_raw", .extra, 40, 70, 110, "полуниц*,strawberr*,truskawk*"),
        row("blueberries", "blueberries_raw", .extra, 25, 45, 80, "лохин*,чорниц*,blueberr*,borówk*"),
        row("raspberries", "raspberries_raw", .extra, 25, 45, 80, "малин*,raspberr*"),
        row("pear", "pear_raw", .extra, 40, 70, 110, "груш*,pear,pears,gruszk*"),
    ]

    private static let saucesAndFats: [Row] = [
        row("breading", "bread_white_toasted", .coating, 15, 25, 40,
            "паніровк*,паніровц*,панірован*,паніруванн*,панко,кляр,клярі,темпур*,хрустк*,crispy,crunchy,breaded,panko,tempura,batter*,"
                + "panierowan*,panierk*,chrupiąc*",
            tags: [.gluten], [.coatingAmount, .similarFood], uk: "Паніровка", en: "Coating"),
        row("teriyaki", "teriyaki_sauce", .sauce, 25, 40, 60,
            "теріяк*,соус* теріяк*,teriyaki,teriyaki sauce*,sos* teriyaki",
            tags: [.soy, .gluten], [.sauceAmount]),
        row("sweet_sauce", "teriyaki_sauce", .sauce, 25, 40, 60,
            "кисло-солодк* соус*,кисло-солодк*,солодко-гостр* соус*,солодко-гостр*,солодк* чилі,глазур*,sweet chili*,"
                + "sweet and sour,sweet and sour sauce*,glazed,glaze,słodko-kwaśn*,słodko-kwaśn* sos*",
            [.sauceAmount, .similarFood], uk: "Кисло-солодкий соус", en: "Sweet and sour sauce"),
        // Brewed with wheat.
        row("soy_sauce", "soy_sauce", .sauce, 8, 15, 25, "соєв* соус*,соус* соєв*,soy sauce*,sos* sojow*",
            tags: [.soy, .gluten], [.sauceAmount]),
        row("tomato_sauce", "tomato_sauce", .sauce, 45, 70, 110,
            "томатн* соус*,соус* томатн*,томатн* паст*,маринара,tomato sauce*,marinara,sos* pomidorow*",
            [.sauceAmount]),
        row("ketchup", "ketchup", .sauce, 15, 30, 45, "кетчуп*,барбекю,соус* барбекю,bbq,bbq sauce*,ketchup*",
            [.sauceAmount]),
        row("mayonnaise", "mayonnaise", .sauce, 15, 25, 40, "майонез*,mayo,mayonnaise*,majonez*",
            tags: [.egg], [.sauceAmount]),
        row("creamy_dressing", "mayonnaise", .sauce, 15, 25, 40,
            "часников* соус*,соус* часников*,соус* цезар*,заправк* цезар*,тартар*,соус* тартар*,спайсі,соус* спайсі,"
                + "соус* ранч*,garlic sauce*,caesar dressing,caesar sauce,tartar sauce*,ranch*,spicy mayo,"
                + "sos* czosnkow*,sos* cezar*",
            tags: [.egg], [.sauceAmount, .similarFood], uk: "Майонезний соус", en: "Mayonnaise-based sauce"),
        row("cream_sauce", "heavy_cream", .sauce, 30, 50, 80,
            "вершки,вершками,вершків,вершков* соус*,соус* вершков*,сливки,сливками,сливок,сливочн*,альфредо,бешамел*,alfredo,cream,creamy,cream sauce*,creamy sauce*,"
                + "bechamel,śmietank*,sos* śmietanow*", tags: [.dairy], [.sauceAmount]),
        row("sauce", "teriyaki_sauce", .sauce, 25, 40, 60, "соус*,заправк*,sauce*,dressing*,sos,sosu,sosem,sosie,sosy",
            generic: .sauce, [.sauceAmount, .sauceType], uk: "Соус", en: "Sauce"),
        row("butter", "butter_salted", .fat, 6, 10, 18,
            "масло,масла,маслом,вершков* масло,вершков* масла,вершков* маслом,butter,masło,masła,masłem",
            tags: [.dairy, .oil]),
        row("olive_oil", "olive_oil", .fat, 4, 8, 15,
            "оливков* олі*,олі* оливков*,оливков* масл*,olive oil,oliwa,oliwą,oliw* z oliwek", tags: [.oil]),
        row("pesto", "olive_oil", .fat, 7, 12, 18, "песто,pesto",
            tags: [.oil, .sauce, .dairy, .nuts], [.sauceAmount, .similarFood], uk: "Песто", en: "Pesto"),
        row("oil", "sunflower_oil", .fat, 4, 8, 15,
            "олія,олії,олію,олією,соняшников* олі*,соняшников* масл*,рослинн* олі*,рослинн* масл*,кунжутн* олі*,"
                + "кунжутн* масл*,трюфельн* олі*,трюфельн* масл*,oil,sesame oil,truffle oil,vegetable oil,olej*",
            tags: [.oil], generic: .oil),
    ]

    private static let drinks: [Row] = [
        row("cola", "cola", .drink, 200, 330, 500, "кола,кока-кола,coca-cola,cola,pepsi,пепсі"),
        row("orange_juice", "orange_juice", .drink, 200, 250, 330,
            "апельсинов* сік,апельсинов* фреш*,сік апельсинов*,фреш* апельсинов*,orange juice,sok* pomarańczow*"),
        row("coffee", "coffee_brewed", .drink, 40, 150, 250,
            "еспресо,американо,чорна кава,espresso,americano,black coffee,kawa czarna"),
        row("tea", "tea_black_brewed", .drink, 200, 300, 450, "чай,чаю,tea,herbata"),
        row("beer", "beer_regular", .drink, 300, 500, 500, "пиво,пива,beer,piwo", tags: [.alcohol, .gluten]),
        row("wine", "red_wine", .drink, 100, 150, 200, "вино,вина,wine,wino", tags: [.alcohol]),
    ]
}
