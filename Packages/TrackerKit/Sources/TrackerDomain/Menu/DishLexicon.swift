/// How a dish is built. It decides how large each part of the plate usually is.
enum DishKind: Sendable {
    case plate, salad, soup
    /// Bread, dough or rice holds the rest: burger, wrap, pizza, roll.
    case filled
}

enum CookingMethod: Sendable { case raw, boiled, baked, fried }

/// Ordinary make-up of a dish that menus often name without explaining.
struct DishRecipe: Sendable {
    var kind = DishKind.plate
    var method: CookingMethod?
    /// Part of every dish with this name: a burger has a bun, listed or not.
    var base: [String] = []
    /// Ordinary filling. Each one counts only when the menu gives no list and names nothing in that role.
    var usual: [String] = []
}

/// What one phrase of a menu says about a dish.
enum DishTerm: Sendable {
    case food(DishIngredient)
    case recipe(DishRecipe)
    /// A dish when the name starts with it, leaves when it is one thing on a list.
    case salad
    case method(CookingMethod)
    /// Herbs, spices, lemon: real, and too light to matter.
    case garnish
    /// Says how it tastes or where it comes from, not what is in it.
    case filler
    case double
    /// "Без", "no": what follows is not in the dish.
    case without
    /// "Або", "or": only one of the two is served.
    case either
    /// "На вибір": the menu does not say what is served.
    case openChoice
    /// Fish without head and bones.
    case fillet
    case severalDishes
    /// A drink without a reference entry.
    case drink
    /// A dish whose main part no reference food stands for, such as a cake.
    case notEstimated
    /// Real food without a reference entry. Its kind still matters for exclusions.
    case unlisted(Set<FoodTag>)
    /// "Веганський бургер": the usual recipe without anything of these kinds.
    case free(from: Set<FoodTag>)
}

enum DishLexicon {
    static let terms = PhraseTable<DishTerm>(
        DishFoods.rows.map { (patterns: $0.words, value: .food($0.ingredient)) }
            + recipes.map { (patterns: $0.words, value: .recipe($0.recipe)) }
            + words
    )

    static let recipes: [(words: String, recipe: DishRecipe)] = [
        ("цезар*,caesar*,cezar*", DishRecipe(kind: .salad, base: ["lettuce", "toast", "parmesan", "creamy_dressing"])),
        ("грецьк* салат*,салат грецьк*,greek salad*,sałatk* greck*",
         DishRecipe(
            kind: .salad, usual: ["tomato", "cucumber", "bell_pepper", "onion", "feta", "olives", "olive_oil"]
         )),
        ("борщ*,barszcz*", DishRecipe(kind: .soup, usual: ["beets", "cabbage", "potatoes", "beef", "sour_cream"])),
        ("карбонар*,carbonara", DishRecipe(base: ["pasta"], usual: ["bacon", "parmesan", "cream_sauce"])),
        ("болоньєз*,болоньез*,bolognese,bolońsk*",
         DishRecipe(base: ["pasta"], usual: ["ground_beef", "tomato_sauce", "parmesan"])),
        ("бургер*,гамбургер*,burger*,hamburger*",
         DishRecipe(kind: .filled, base: ["bread"], usual: ["ground_beef", "lettuce", "tomato", "creamy_dressing"])),
        ("чізбургер*,cheeseburger*",
         DishRecipe(
            kind: .filled, base: ["bread", "cheddar"], usual: ["ground_beef", "lettuce", "tomato", "creamy_dressing"]
         )),
        ("шаурм*,шаверм*,донер*,shawarma*,doner*,döner*",
         DishRecipe(
            kind: .filled, base: ["tortilla"],
            usual: ["chicken", "cabbage", "cucumber", "tomato", "creamy_dressing"]
         )),
        ("сендвіч*,сандвіч*,бутерброд*,sandwich*,kanapk*,панін*,panini", DishRecipe(kind: .filled, base: ["toast"])),
        ("тако,такос*,taco*,кесадиль*,кесаділь*,quesadill*", DishRecipe(kind: .filled, base: ["tortilla"])),
        ("піц*,pizza*,pizz*", DishRecipe(kind: .filled, base: ["pizza_dough", "pizza_cheese", "tomato_sauce"])),
        ("піц* маргарит*,маргарит*,pizza margherita,margherita*,margarit*",
         DishRecipe(kind: .filled, base: ["pizza_dough", "pizza_cheese", "tomato_sauce"])),
        ("філадельфі*,philadelphia*,filadelfi*",
         DishRecipe(kind: .filled, method: .raw, base: ["rice", "cream_cheese", "salmon"], usual: ["cucumber"])),
        ("рол,роли,рола,ролом,ролл,ролли,суші,нігірі,гункан*,маки,sushi,sushi roll*,nigiri*,maki,uramaki*",
         DishRecipe(kind: .filled, method: .raw, base: ["rice"])),
        ("каліфорні*,california*,kaliforni*",
         DishRecipe(kind: .filled, method: .raw, base: ["rice"], usual: ["seafood", "avocado", "cucumber"])),
        ("хот-дог*,хот дог*,hot dog*,hot-dog*,hotdog*",
         DishRecipe(kind: .filled, base: ["bread", "sausage"], usual: ["ketchup"])),
        ("боул*,bowl*", DishRecipe(usual: ["rice", "vegetables"])),
        ("плов*,pilaf*,pilaw*", DishRecipe(method: .fried, base: ["rice", "carrot"], usual: ["beef", "onion"])),
        ("різото,ризото,ризотто,risotto*", DishRecipe(base: ["rice", "parmesan", "butter"])),
        ("омлет*,omelet*,omlet*", DishRecipe(base: ["fried_egg"])),
        ("котлет* по-київськи,котлет* по київськи,київськ* котлет*,chicken kyiv,chicken kiev,kotlet* po kijowsku",
         DishRecipe(method: .fried, base: ["chicken_breast", "breading", "butter"])),
        ("нагетс*,нагетц*,nugget*", DishRecipe(method: .fried, base: ["breading"], usual: ["chicken_breast"])),
        ("шніцел*,відбивн*,schnitzel*,sznycel*,kotlet schabow*,schabow*",
         DishRecipe(method: .fried, base: ["breading"], usual: ["pork"])),
        ("скляна,скляну,скляної,скляною",
         DishRecipe(method: .fried, base: ["breading"], usual: ["chicken", "sweet_sauce"])),
        ("вареник*,pierog*", DishRecipe(kind: .filled, method: .boiled, base: ["dumpling_dough"], usual: ["potatoes"])),
        ("пельмен*,равіолі,dumpling*,ravioli",
         DishRecipe(kind: .filled, method: .boiled, base: ["dumpling_dough"], usual: ["ground_beef"])),
        ("поке,poke", DishRecipe(kind: .salad, method: .raw, base: ["rice"])),
        ("рамен*,ramen*", DishRecipe(kind: .soup, base: ["noodles", "egg"], usual: ["pork"])),
        ("окрошк*,chłodnik*", DishRecipe(kind: .soup, method: .raw, usual: ["egg", "cucumber", "potatoes", "yogurt"])),
        ("олів'є,олівье,olivier",
         DishRecipe(kind: .salad, usual: ["potatoes", "carrot", "egg", "ham", "cucumber", "mayonnaise"])),
    ]

    static let words: [(patterns: String, value: DishTerm)] = [
        ("суп,супу,супом,супи,суп-пюре,суп-крем,юшк*,крем-суп*,капусняк*,уха,soup*,chowder,zup*",
         .recipe(DishRecipe(kind: .soup, usual: ["potatoes", "carrot", "onion"]))),
        ("бульйон*,том ям*,том-ям*,broth*,tom yum,tom yam,rosół,rosoł*,bulion*", .recipe(DishRecipe(kind: .soup))),
        ("салат*,salad*,sałatk*,surówk*", .salad),
        ("сет,сети,сету,комбо,набір,набор*,на двох,на трьох,на компані*,на 2,на 3,на 4,бізнес-ланч*,бізнес ланч*,"
            + "комплексн* обід,set,sets,combo*,for two,for 2,meal deal,business lunch*,zestaw*,dla dwojga,dla dwóch",
         .severalDishes),
        ("млинц*,млинець,налисник*,панкейк*,оладк*,вафл*,круасан*,лазан*,запіканк*,пиріг,пирог*,пиріж*,торт,торти,"
            + "торту,тістечк*,чізкейк*,десерт*,тірамісу,брауні,маффін*,кекс*,еклер*,штрудел*,хачапур*,чебурек*,самса,"
            + "самси,голубц*,холодец*,паштет*,сирник*,дерун*,пудинг*,панакот*,гранол*,мюсл*", .notEstimated),
        ("pancake*,waffle*,croissant*,lasagn*,casserole*,pie,pies,cake*,cheesecake*,dessert*,tiramisu,brownie*,"
            + "muffin*,quiche*,pastry,pudding*,granola,naleśnik*,gofr*,zapiekank*,lazani*,ciast*,tort,torty,sernik*,"
            + "deser*,krokiet*,plack*,gołąbk*,bigos*,pasztet*",
         .notEstimated),

        ("лимонад*,морс*,узвар*,компот*,сік,соки,соку,фреш,фреші,смузі,кава,кави,каву,лате,латте,капучино,капучіно,"
            + "какао,флет вайт*,мохіто,глінтвейн*,вода,води,водою,газован* вод*,мінеральн* вод*,lemonade*,juice*,"
            + "smoothie*,coffee*,latte,cappuccino*,flat white,cocoa,water,lemoniad*,sok,soki,kawa,kawy,woda,wody,"
            + "kompot*", .drink),

        ("смажен*,обсмажен*,підсмажен*,фритюр*,вок,воку,fried,deep-fried,stir-fried,pan-fried,wok,smażon*,frytur*",
         .method(.fried)),
        ("запечен*,печен*,гриль,гриля,грилі,грил*,на грилі,мангал*,шашлик*,вогні,підпечен*,grilled,baked,roasted,"
            + "roast,bbq grilled,grillowan*,grill*,pieczon*,szaszłyk*,z grilla", .method(.baked)),
        ("варен*,відварн*,відварен*,на парі,паров*,тушкован*,томлен*,су-від*,сувід*,boiled,steamed,poached,stewed,"
            + "braised,sous vide,gotowan*,duszon*,na parze", .method(.boiled)),
        ("тартар з,тартар із,карпачо,севіче,сашимі,tartare,carpaccio,ceviche,sashimi", .method(.raw)),
        ("філе,філейн*,fillet*,filet*", .fillet),

        ("баранин*,баранячий,бараняча,ягня*,кролик*,крол,кроля,кролятин*,печінк*,язик,язиком,м'ясо,м'яса,м'ясом,"
            + "м'ясн*,lamb,mutton,rabbit,liver,meat*,jagnięcin*,baranin*,królik*,wątróbk*,mięs*", .unlisted([.meat])),
        ("качк*,качин*,гуск*,гусяч*,duck*,goose,kaczk*,gęś,gęsi*", .unlisted([.poultry, .meat])),
        ("вугор,вугр*,ікра,ікри,ікрою,анчоус*,шпрот*,eel,caviar,roe,anchov*,sardine*,węgorz*,kawior*",
         .unlisted([.fish])),

        ("кокосов* молок*,кокосов* вершк*,мигдальн* молок*,вівсян* молок*,соєв* молок*,рослинн* молок*,"
            + "рослинн* вершк*,coconut milk,coconut cream,almond milk,oat milk,soy milk,mlek* kokosow*,"
            + "mlek* migdałow*,mlek* owsian*,mlek* sojow*", .unlisted([])),

        ("подвійн*,double,podwójn*", .double),
        ("без,no,without,bez", .without),
        ("або,чи,or,lub,albo", .either),
        ("на вибір,до вибору,за вибором,of your choice,of choice,your choice of,do wyboru", .openChoice),

        ("зелень,зелені,зеленню,зелен* цибул*,петрушк*,кріп,кропу,кропом,базилік*,кінз*,м'ят*,розмарин*,орегано,"
            + "чебрец*,тим'ян*,часник,часнику,часником,лимон,лимона,лимону,лимоном,лайм*,кунжут*,сезам*,імбир*,спеці*,"
            + "прянощ*,сіль,солі,чорн* перець,перець чорний,перець чилі,перцем чилі,чилі,гірчиц*,гірчичн*,оцет*,оцту,"
            + "бальзамі*,хрін*,каперс*,норі,васабі,мікрогрін*,паростк*,редис*,халапень*,цедр*,лимонн* сік,"
            + "лимонн* соком,сік лимон*,тобіко,ікра тобіко,ікрою тобіко,місо паст*,паст* місо,місо-паст*,"
            + "трюфельн* паст*,паст* карі", .garnish),
        ("herbs,greens,parsley,dill,basil*,cilantro,coriander,mint,rosemary,oregano,thyme,garlic,lemon,lime,sesame*,"
            + "ginger,spices,spice,seasoning*,salt,black pepper,pepper,chili,chilli,chili pepper*,mustard,vinegar*,"
            + "balsamic*,horseradish,capers,nori,seaweed,wasabi,microgreens,sprouts,radish*,jalapeno*,jalapeño*,zest,"
            + "lemon juice,spring onion*", .garnish),
        ("zioł*,pietruszk*,koper*,bazyli*,kolendr*,mięt*,rozmaryn*,tymian*,czosnek,czosnk*,cytryn*,limonk*,sezam*,"
            + "imbir*,przypraw*,sól,soli,pieprz*,musztard*,ocet*,octem,chrzan*,kapar*,rzodkiew*,kiełk*,sok* z cytryn*",
         .garnish),

        ("український,українська,українськ*,домашн*,фірмов*,авторськ*,італійськ*,японськ*,китайськ*,корейськ*,тайськ*,"
            + "азійськ*,азіатськ*,мексиканськ*,американськ*,грузинськ*,середземноморськ*,скандинавськ*,французьк*,"
            + "європейськ*,класичн*,традиційн*,по-домашньому,по-українськи,по-тайськи,по-азійськи,по-італійськи,"
            + "по-селянськи,свіж*,велик*,мала,малий,мале,маленьк*,середн*,міні,гостр*,солодк*,кисл*,солон*,пікантн*,"
            + "ніжн*,соковит*,ароматн*,легк*,ситн*,тепл*,холодн*,гаряч*,дитяч*,фітнес,"
            + "протеїнов*,маринован*,копчен*,вершков*,страв*,основн*,порці*,гарнір*,шматочк*,скибк*,кубик*,слайс*,"
            + "котлет*,тефтел*,фрикадел*,рулет*,скляш*,склян* пляшк*,см,шт,гр,новинк*,хіт,топ,мікс*,асорті,"
            + "цільнозернов*,червон*,біл*,зелен*,жовт*,чорн*,молод*,крем*,на кістці,дик*,атлантичн*,тигров*,"
            + "королівськ*,фруктов*", .filler),
        ("веган*,пісн*,vegan*,wegańsk*,wegan*", .free(from: FoodTag.animal)),
        ("вегетаріанськ*,vegetarian*,wegetariańsk*", .free(from: FoodTag.flesh)),
        ("безлактозн*,безглютенов*,gluten-free,lactose-free,bezglutenow*,bezlaktozow*", .filler),
        ("ukrainian,homemade,house,signature,italian,japanese,chinese,korean,thai,asian,mexican,american,georgian,"
            + "mediterranean,french,classic,traditional,fresh,large,small,medium,mini,spicy,sweet,sour,tender,juicy,"
            + "light,hearty,warm,hot,cold,kids,marinated,pickled,smoked,main,portion*,side,sides,"
            + "piece*,slice*,cutlet*,meatball*,cm,pcs,new,mix,red,white,green,black,wild,style,homestyle,fruit*",
         .filler),
        ("ukraińsk*,domow*,włosk*,japońsk*,chińsk*,koreańsk*,tajsk*,azjatyck*,meksykańsk*,klasyczn*,tradycyjn*,śwież*,"
            + "duż*,mał*,ostr*,słodk*,kwaśn*,delikatn*,soczyst*,lekk*,ciepł*,zimn*,gorąc*,"
            + "marynowan*,wędzon*,porcj*,dodat*,plaster*,kotlet*,klopsik*,szt,biał*,czerwon*,zielon*,czarn*,"
            + "śmietanow*,owocow*", .filler),
    ]

    /// Whole kinds of food a person may want to avoid.
    static let categories = PhraseTable<Set<FoodTag>>([
        ("м'яс*,meat*,mięs*", [.meat]), ("птиц*,poultry,drób,drobi*", [.poultry]),
        ("морепродукт*,shellfish,owoc* morza", [.seafood]), ("seafood", [.seafood, .fish]),
        ("яйц*,яєць,egg*,jaj*", [.egg]), ("глютен*,gluten*,пшениц*,wheat,pszenic*", [.gluten]),
        ("молоч*,молоко,dairy,milk,nabiał*,mleko", [.dairy]),
        ("бобов*,legume*,strączkow*", [.legumes]), ("соя,сої,сою,соєв*,soy*,soj*", [.soy]),
        ("алкогол*,alcohol*,alkohol*", [.alcohol]),
    ])

    static let lactose = PhraseTable<Void>([("лактоз*,lactose,laktoz*", ())])

    /// Words that only join the ones around them.
    static let connectives: Set<String> = [
        "з", "із", "зі", "та", "і", "й", "в", "у", "на", "до", "по", "під", "для", "від", "за",
        "with", "and", "in", "on", "the", "a", "an", "of", "served", "z", "ze", "i", "w", "na", "do", "oraz",
    ]
}
