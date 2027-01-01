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
    /// What dough is usually filled with. Any other filling the menu names takes its place, whatever kind of food that is.
    var filling: [String] = []
    /// "Салат", "суп": what is usual only when the dish has no name of its own. A Caesar has no cucumber.
    var isPlain = false
    /// Kinds of food in every such dish that the estimate does not count, such as the egg in carbonara.
    var tags: Set<FoodTag> = []
}

/// What one phrase of a menu says about a dish.
enum DishTerm: Sendable {
    case food(DishIngredient)
    case recipe(DishRecipe)
    /// A dish when the name starts with it, leaves when it is one thing on a list.
    case salad
    case method(CookingMethod)
    /// Herbs, spices, lemon: real, and too light to matter. Their kind still matters for exclusions.
    case garnish(Set<FoodTag>)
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
    /// "М'ясо": a whole kind of food without a reference entry. "Без м'яса" rules out all of it, "без качки" only the duck.
    case kind(FoodTag)
    /// "Котлета": minced something. A menu usually says what, and without that nobody knows.
    case shape
    /// "Веганський бургер": the usual recipe without anything of these kinds.
    case free(from: Set<FoodTag>)
}

enum DishLexicon {
    static let terms = PhraseTable<DishTerm>(
        DishFoods.rows.map { (patterns: $0.words, value: .food($0.ingredient)) }
            + recipes.map { (patterns: $0.words, value: .recipe($0.recipe)) }
            + words
    )

    /// True when any of the words is something to eat or drink. "Доставка" and "Кімната" are not.
    static func namesFood(_ words: [String]) -> Bool {
        terms.matches(in: words).contains { match in
            switch match.value {
            case .food, .recipe, .salad, .garnish, .severalDishes, .drink, .notEstimated, .unlisted, .kind, .shape: true
            case .method, .filler, .double, .without, .either, .openChoice, .fillet, .free: false
            }
        }
    }

    static let recipes: [(words: String, recipe: DishRecipe)] = [
        ("цезар*,caesar*,cezar*", DishRecipe(kind: .salad, base: ["lettuce", "toast", "parmesan", "creamy_dressing"])),
        ("грецьк* салат*,салат грецьк*,greek salad*,sałatk* greck*",
         DishRecipe(
            kind: .salad, usual: ["tomato", "cucumber", "bell_pepper", "onion", "feta", "olives", "olive_oil"]
         )),
        ("борщ*,barszcz*,borsch*", DishRecipe(kind: .soup, usual: ["beets", "cabbage", "potatoes", "beef", "sour_cream"])),
        ("карбонар*,carbonara", DishRecipe(base: ["pasta"], usual: ["bacon", "parmesan", "cream_sauce"], tags: [.egg])),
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
        ("різото,різотто,ризото,ризотто,risotto*", DishRecipe(base: ["rice", "parmesan", "butter"])),
        ("омлет*,omelet*,omlet*", DishRecipe(base: ["fried_egg"])),
        ("котлет* по-київськи,котлет* по київськи,київськ* котлет*,chicken kyiv,chicken kiev,kotlet* po kijowsku",
         DishRecipe(method: .fried, base: ["chicken_breast", "breading", "butter"])),
        ("нагетс*,нагетц*,nugget*", DishRecipe(method: .fried, base: ["breading"], usual: ["chicken_breast"])),
        ("шніцел*,відбивн*,schnitzel*,sznycel*,kotlet schabow*,schabow*",
         DishRecipe(method: .fried, base: ["breading"], usual: ["pork"])),
        ("скляна,скляну,скляної,скляною",
         DishRecipe(method: .fried, base: ["breading"], usual: ["chicken", "sweet_sauce"])),
        ("вареник*,pierog*,varenyk*,varenik*",
         DishRecipe(kind: .filled, method: .boiled, base: ["dumpling_dough"], filling: ["potatoes"])),
        ("пельмен*,равіолі,dumpling*,ravioli,pelmen*",
         DishRecipe(kind: .filled, method: .boiled, base: ["dumpling_dough"], filling: ["ground_beef"])),
        ("поке,poke", DishRecipe(kind: .salad, method: .raw, base: ["rice"])),
        ("рамен*,ramen*", DishRecipe(kind: .soup, base: ["noodles", "egg"], usual: ["pork"])),
        ("окрошк*,chłodnik*", DishRecipe(kind: .soup, method: .raw, usual: ["egg", "cucumber", "potatoes", "yogurt"])),
        ("олів'є,олівье,olivier",
         DishRecipe(kind: .salad, usual: ["potatoes", "carrot", "egg", "ham", "cucumber", "mayonnaise"])),
    ]

    static let words: [(patterns: String, value: DishTerm)] = [
        ("суп,супу,супом,супи,суп-пюре,суп-крем,юшк*,крем-суп*,капусняк*,уха,soup*,chowder,zup*",
         .recipe(DishRecipe(kind: .soup, usual: ["potatoes", "carrot", "onion"], isPlain: true))),
        ("бульйон*,том ям*,том-ям*,broth*,tom yum,tom yam,rosół,rosoł*,bulion*", .recipe(DishRecipe(kind: .soup))),
        ("салат*,salad*,sałatk*,surówk*", .salad),
        ("сет,сети,сету,комбо,набір,набор*,на двох,на трьох,на компані*,на 2,на 3,на 4,бізнес-ланч*,бізнес ланч*,"
            + "комплексн* обід,set,sets,combo*,for two,for 2,meal deal,business lunch*,zestaw*,dla dwojga,dla dwóch",
         .severalDishes),
        ("млинц*,млинець,налисник*,панкейк*,оладк*,вафл*,круасан*,лазан*,запіканк*,пиріг,пирог*,пиріж*,торт,торти,"
            + "торту,наполеон*,млинчик*,тістечк*,чізкейк*,десерт*,тірамісу,брауні,маффін*,кекс*,еклер*,штрудел*,хачапур*,чебурек*,самса,"
            + "самси,голубц*,холодец*,паштет*,сирник*,дерун*,пудинг*,панакот*,панна кот*", .notEstimated),
        ("pancake*,waffle*,croissant*,lasagn*,casserole*,pie,pies,cake*,cheesecake*,dessert*,tiramisu,brownie*,"
            + "muffin*,quiche*,pastry,pudding*,naleśnik*,gofr*,zapiekank*,lazani*,ciast*,tort,torty,sernik*,"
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
        ("варен*,відварн*,відварен*,на парі,на пару,паров*,тушкован*,томлен*,су-від*,сувід*,boiled,steamed,poached,stewed,"
            + "braised,sous vide,gotowan*,duszon*,na parze", .method(.boiled)),
        ("тартар з,тартар із,карпачо,севіче,сашимі,tartare,carpaccio,ceviche,sashimi", .method(.raw)),
        ("філе,філейн*,fillet*,filet*", .fillet),

        ("м'ясо,м'яса,м'ясом,м'ясн*,meat*,mięs*", .kind(.meat)),
        ("котлет*,тефтел*,фрикадел*,рулет*,cutlet*,meatball*,kotlet*,klopsik*", .shape),
        ("баранин*,баранячий,бараняча,ягня*,кролик*,крол,кроля,кролятин*,печінк*,язик,язиком,бастурм*,суджук*,хінкал*,манти,мантів,"
            + "деміглас*,демі-глас*,lamb,mutton,rabbit,liver,demi-glace,demiglace,jagnięcin*,baranin*,królik*,wątróbk*",
         .unlisted([.meat])),
        ("качк*,качин*,гуск*,гусяч*,duck*,goose,kaczk*,gęś,gęsi*", .unlisted([.poultry, .meat])),
        ("крильц*,крилець,стріпс*,wing,wings,skrzydeł*", .unlisted([.chicken, .poultry, .meat])),
        ("гуанчал*,панчет*,хамон*,буженин*,сало,сала,салом,шпик*,грудинк*,підчеревин*,рульк*,реберц*,ребра,ребер,ребрам*,"
            + "мортадел*,балик,спек,карбонат,шкварк*,шкварок,guanciale,pancetta,jamon,jamón,lard,ribs,mortadella,boczk* wędzon*,golonk*,słonin*,żeber*,"
            + "żeberk*", .unlisted([.pork, .meat])),
        ("вугор,вугр*,ікра,ікри,ікрою,анчоус*,шпрот*,сардин*,унагі,хамачі,магуро,даші,рибн* соус*,рибн* бульйон*,eel,unagi,hamachi,"
            + "dashi,caviar,roe,anchov*,sardine*,fish sauce*,węgorz*,kawior*,sardynk*,szprot*,sos* rybn*", .unlisted([.fish])),
        ("устриц*,вонголе,лангустин*,омар,омара,омари,омарів,омаром,лобстер*,рапан*,равлик*,каракатиц*,молюск*,oyster*,vongole,clams,clam,"
            + "langoustine*,lobster*,cuttlefish,snails,ostryg*,homar*,langust*", .unlisted([.seafood])),
        ("устричн* соус*,oyster sauce*,sos* ostrygow*", .garnish([.seafood, .soy, .gluten])),
        ("сате,сатай,satay*,saté", .unlisted([.nuts, .legumes])),
        ("марципан*,пралине,нутел*,нуга,marzipan,praline*,nutella", .unlisted([.nuts])),
        ("едамаме,темпе,соя,сої,соєв* спарж*,edamame,tempeh", .unlisted([.soy, .legumes])),
        ("горох*,горошк*,горошок,горошку,зелен* горош*,маш,pea,peas,groch*,groszek,groszk*", .unlisted([.legumes])),
        ("сейтан*,полб*,спельт*,перлов*,перлівк*,ячмін*,ячн*,манн* каш*,манк*,борошн*,тісто,тіста,тістом,тісті,листков*,ньокі*,орзо,птитім*,"
            + "фокач*,брускет*,савоярд*,бейгл*,паляниц*,сухарі,сухарями,грінки,печив*,бісквіт*,вафельн*,пшениц*,пшеничн*,житн*,солод,"
            + "seitan,spelt,barley,semolina,flour,dough,sourdough,gnocchi,orzo,focaccia,bruschetta,bagel*,wheat,rye,biscuit*,cookie*,"
            + "kasz* mann*,kasz* jęczm*,pęczak*,mąka,mąki,ciasto,kopytk*,żytn*", .unlisted([.gluten])),
        ("безе,меренг*,айолі,бенедикт*,яєчн* білок,жовток,жовтк*,meringue*,aioli,benedict,yolk*,beza,bezy", .unlisted([.egg])),
        ("голландськ* соус*,соус* голландськ*,голандськ* соус*,соус* голандськ*,голландез*,hollandaise*,sos* holendersk*",
         .unlisted([.egg, .dairy])),
        ("заварн* крем*,крем* заварн*,custard", .unlisted([.egg, .dairy])),
        ("вівсян* пластівц*,пластівц*,oats,rolled oats,płatk* owsian*", .unlisted([])),
        ("айран*,кефір*,ряжанк*,маслянк*,згущен*,сгущен*,сироватк*,казеїн*,лактоза,лактози,капрез*,ayran,kefir*,buttermilk,whey,casein*,"
            + "lactose,condensed milk,caprese,maślank*,mizeri*,mleko skondensowan*", .unlisted([.dairy])),
        ("батат*,гарбуз*,спарж*,кімчі*,редьк*,дайкон*,артишок*,пастернак*,топінамбур*,ріпа,ріпи,кольрабі,стручков*,пак-чой*,бок-чой*,пак чой*,бок чой*,бамбук*,"
            + "мангольд*,кейл,кале,манго,ананас*,апельсин*,мандарин*,грейпфрут*,помело,папай*,ківі,персик*,абрикос*,слива,сливи,сливою,сливов*,"
            + "виноград*,родзинк*,ізюм*,курага,кураги,курагою,чорнослив*,фінік*,інжир*,журавлин*,брусниц*,смородин*,вишн*,черешн*,обліпих*,"
            + "ожин*,ягод*,ягід,ягідн*,диня,дині,динею,кавун*,хурм*,гранат*,маракуй*,лічі,фрукт*,кокос*,полент*,пшон*,амарант*,"
            + "чіа,льон*,халв*,желе,сорбет*,мармелад*,карамел*,чорнил*,соління,солінь,начос*", .unlisted([])),
        ("sweet potato*,kimchi*,pumpkin*,squash,asparagus,artichoke*,parsnip*,green beans,bok choy,pak choi,bamboo,kale,chard,mango*,pineapple*,"
            + "orange,oranges,grapefruit*,papaya,kiwi*,peach*,apricot*,plum,plums,grape,grapes,raisin*,prune*,date,dates,fig,figs,"
            + "cranberr*,currant*,cherr*,blackberr*,berr*,melon*,watermelon*,pomegranate*,passion fruit,coconut,polenta,millet,chia,"
            + "flaxseed*,caramel,maple", .unlisted([])),
        ("batat*,dyni*,szparag*,karczoch*,jarmuż*,mango,ananas*,pomarańcz*,mandarynk*,brzoskwin*,morel*,śliwk*,winogron*,rodzynk*,"
            + "żurawin*,porzeczk*,wiśni*,jagod*,arbuz*,granat*,kokos*,karmel*", .unlisted([])),
        ("гранол*,мюсл*,granola,muesli,musli", .unlisted([.gluten])),

        ("кокосов* молок*,кокосов* вершк*,мигдальн* молок*,вівсян* молок*,соєв* молок*,рослинн* молок*,"
            + "рослинн* вершк*,coconut milk,coconut cream,almond milk,oat milk,soy milk,mlek* kokosow*,"
            + "mlek* migdałow*,mlek* owsian*,mlek* sojow*", .unlisted([])),

        ("подвійн*,double,podwójn*", .double),
        ("без,no,without,bez", .without),
        ("або,чи,or,lub,albo", .either),
        ("на вибір,до вибору,за вибором,of your choice,of choice,your choice of,do wyboru", .openChoice),

        ("зелень,зелені,зеленню,зелен* цибул*,петрушк*,кріп,кропу,кропом,базилік*,кінз*,м'ят*,розмарин*,орегано,"
            + "чебрец*,тим'ян*,часник,часнику,часником,часников*,лимон,лимона,лимону,лимоном,лайм*,кунжут*,сезам*,імбир*,спеці*,"
            + "прянощ*,приправ*,сіль,солі,чорн* перець,перець чорний,перець чилі,перцем чилі,чилі,гірчиц*,гірчичн*,оцет*,оцту,"
            + "бальзамі*,хрін*,хрону,каперс*,норі,васабі,мікрогрін*,мікрозелен*,паростк*,редис*,халапень*,цедр*,лимонн* сік,"
            + "лимонн* соком,сік лимон*,трюфельн* паст*,паст* карі,карі,куркум*,паприк*,кориц*,ваніл*,кмин*,зір*,кардамон*,шафран*,"
            + "гвоздик*,шавлі*,естрагон*,тархун*,кресс*,щавл*,щавель,черемш*,водорост*,вакаме,чука,чуки,комбу,ламінар*,аджик*,"
            + "сальс*,чатні,табаско,шрірач*,наршараб*,чімічур*,реліш,пікул*,корнішон*,селер*,фенхел*,каркаде,мускатн*,"
            + "лавров*,пряност*,лемонграс*,галангал*,тамаринд*,барбарис*,тахін*,майоран*,заквас*,ткемал*,хмелі-сунелі,сироп*,желатин*,агар*,крохмал*,розпушувач*,дріждж*,лід,льоду,пелюстк*", .garnish([])),
        ("тобіко,ікра тобіко,ікрою тобіко,масаго,боніто,стружк* тунц*,вустер*,ворчестер*,tobiko,masago,bonito,worcester*", .garnish([.fish])),
        ("місо паст*,паст* місо,місо-паст*,місо,miso", .garnish([.soy])),
        ("понзу,хойсін*,унагі соус*,соус* унагі,ponzu,hoisin*", .garnish([.soy, .gluten])),
        ("herbs,greens,parsley,dill,basil*,cilantro,coriander,mint,rosemary,oregano,thyme,garlic,lemon,lime,sesame*,"
            + "ginger,spices,spice,seasoning*,salt,black pepper,pepper,chili,chilli,chili pepper*,mustard,vinegar*,"
            + "balsamic*,horseradish,capers,nori,seaweed,wasabi,microgreens,sprouts,radish*,daikon,jalapeno*,jalapeño*,zest,"
            + "lemon juice,spring onion*,turmeric,paprika,cinnamon,vanilla,cumin,saffron,sage,tarragon,salsa,chutney,"
            + "sriracha,chimichurri,pickle*,gherkin*,celery,fennel,lemongrass,galangal,tamarind,tahini,syrup*,yeast,starch,wakame", .garnish([])),
        ("zioł*,pietruszk*,koper*,bazyli*,kolendr*,mięt*,rozmaryn*,tymian*,czosnek,czosnk*,cytryn*,limonk*,sezam*,"
            + "imbir*,przypraw*,sól,soli,pieprz*,musztard*,ocet*,octem,chrzan*,kapar*,rzodkiew*,kiełk*,sok* z cytryn*,"
            + "curry,majeranek,majerank*,kurkum*,cynamon*,wanili*,kmin*,seler*,szczypior*,syrop*,drożdż*,zakwas*", .garnish([])),

        ("український,українська,українськ*,домашн*,фірмов*,авторськ*,італійськ*,японськ*,китайськ*,корейськ*,тайськ*,"
            + "азійськ*,азіатськ*,мексиканськ*,американськ*,грузинськ*,середземноморськ*,скандинавськ*,французьк*,"
            + "європейськ*,класичн*,традиційн*,по-домашньому,по-українськи,по-тайськи,по-азійськи,по-італійськи,"
            + "по-селянськи,свіж*,велик*,мала,малий,мале,маленьк*,середн*,міні,гостр*,солодк*,кисл*,солон*,пікантн*,"
            + "ніжн*,соковит*,ароматн*,легк*,ситн*,тепл*,холодн*,гаряч*,дитяч*,фітнес,"
            + "протеїнов*,маринован*,копчен*,вершков*,страв*,основн*,порці*,гарнір*,шматочк*,скибк*,кубик*,слайс*,"
            + "скляш*,склян* пляшк*,см,шт,гр,новинк*,хіт,топ,мікс*,асорті,"
            + "цільнозернов*,червон*,біл*,зелен*,жовт*,чорн*,молод*,крем*,на кістці,дик*,атлантичн*,тигров*,"
            + "королівськ*,фруктов*,слабосолен*,слабосолон*,кваш*,квашен*,в'ялен*,сушен*,мелен*,подрібнен*,нарізан*,терт*,"
            + "лісов*,польов*,сезонн*,фермерськ*,органічн*,натуральн*,добірн*,свій,свої,власн*,приготов*,приготув*,виготовл*,виробництв*,"
            + "рецепт*,шеф*,подаєм*,подають*,подається,подача,подачі,вугіл*,вугіллі,дров*,печі,піч,духов*,соломк*,слайси,шматки,листя,"
            + "лист,листям,скоринк*,скоринкою,начинк*,основ*,підлив*,гратен,карамелізован*,глазурован*,басматі,жасмин*,каламат*,"
            + "айдахо,пекінськ*,савойськ*,морськ*,річков*,ніжк*,гомілк*,м'якот*,вирізк*,дуже,трохи,багато,"
            + "містить,містять,алерген*,інгредієнт*,склад*,вага,суміш*,насичен*,прян*",
         .filler),
        ("а-ля,а ля", .filler),
        ("веган*,пісн*,vegan*,wegańsk*,wegan*", .free(from: FoodTag.animal)),
        ("вегетаріанськ*,vegetarian*,wegetariańsk*", .free(from: FoodTag.flesh)),
        ("безлактозн*,безглютенов*,gluten-free,lactose-free,bezglutenow*,bezlaktozow*", .filler),
        ("ukrainian,homemade,house,signature,italian,japanese,chinese,korean,thai,asian,mexican,american,georgian,"
            + "mediterranean,french,classic,traditional,fresh,large,small,medium,mini,spicy,sweet,sour,tender,juicy,"
            + "light,hearty,warm,hot,cold,kids,marinated,pickled,smoked,main,portion*,side,sides,"
            + "piece*,slice*,cm,pcs,new,mix,red,white,green,black,brown,wild,style,homestyle,fruit*,seared,"
            + "pan-seared,charred,smoky,dried,cured,crushed,chopped,shredded,seasonal,organic,free-range,young,baby,cooked,prepared,"
            + "choice,contains,allergen*,ingredient*,our,own,chef,chef's,basmati,jasmine,mixed,assorted,soft", .filler),
        ("ukraińsk*,domow*,włosk*,japońsk*,chińsk*,koreańsk*,tajsk*,azjatyck*,meksykańsk*,klasyczn*,tradycyjn*,śwież*,"
            + "duż*,mał*,ostr*,słodk*,kwaśn*,delikatn*,soczyst*,lekk*,ciepł*,zimn*,gorąc*,"
            + "marynowan*,wędzon*,porcj*,dodat*,plaster*,szt,biał*,czerwon*,zielon*,czarn*,"
            + "śmietanow*,owocow*,kiszon*,zasmażan*,suszon*,mielon*,siekan*,sezonow*,własn*,podawan*,podajem*,alergen*,składnik*,zawiera,"
            + "młod*,leśn*", .filler),
    ]

    /// Foods that usually hold more than they say. Nobody can rule it out without asking.
    static let hidden = PhraseTable<Set<FoodTag>>([
        ("соус*,заправк*,sauce*,dressing*,sos,sosu,sosem,sosie,sosy", [.soy, .gluten, .egg]),
        ("цезар*,caesar*,cezar*", [.fish, .egg]), ("том ям*,том-ям*,tom yum,tom yam,кімчі*,kimchi*", [.fish, .seafood]),
        ("панір*,паніров*,темпур*,кляр,клярі,нагетс*,нагетц*,шніцел*,відбивн*,котлет*,тефтел*,фрикадел*,breaded,batter*,nugget*,schnitzel*,"
            + "meatball*,panier*,kotlet*,klopsik*", [.egg, .gluten]),
        ("локшин*,рамен*,noodle*,ramen*,makaron*", [.egg, .gluten]),
        ("гранол*,мюсл*,баклав*,пахлав*,халв*,granola,muesli,musli,baklava", [.nuts]),
        ("суші,рол,роли,рола,ролом,sushi,роллс", [.soy, .fish]), ("фалафел*,falafel*", [.gluten]),
        ("ковбас*,сосиск*,сардельк*,sausage*,kiełbas*,parówk*", [.gluten, .soy]),
        ("десерт*,торт*,тістечк*,пиріг,пирог*,круасан*,вафл*,млинц*,оладк*,dessert*,cake*,croissant*,waffle*,pancake*",
         [.gluten, .egg, .nuts]),
    ])

    /// Whole kinds of food a person may want to avoid.
    static let categories = PhraseTable<Set<FoodTag>>([
        ("м'яс*,meat*,mięs*", [.meat]), ("птиц*,poultry,drób,drobi*", [.poultry]),
        ("морепродукт*,shellfish,owoc* morza", [.seafood]), ("seafood", [.seafood, .fish]),
        ("горіх*,nuts,nut,orzech*", [.nuts]), ("яйц*,яєць,egg*,jaj*", [.egg]), ("глютен*,gluten*,пшениц*,wheat,pszenic*", [.gluten]),
        ("молоч*,молоко,dairy,milk,nabiał*,mleko", [.dairy]),
        ("бобов*,legume*,strączkow*", [.legumes]), ("соя,сої,сою,соєв*,soy*,soj*", [.soy]),
        ("алкогол*,alcohol*,alkohol*", [.alcohol]),
    ])

    static let lactose = PhraseTable<Void>([("лактоз*,lactose,laktoz*", ())])

    /// The words among `connectives` that go on with a list.
    static let listing: Set<String> = ["та", "і", "й", "and", "i", "oraz"]

    /// Words that only join the ones around them.
    static let connectives: Set<String> = [
        "з", "із", "зі", "та", "і", "й", "в", "у", "на", "до", "по", "під", "для", "від", "за",
        "with", "and", "in", "on", "the", "a", "an", "of", "served", "z", "ze", "i", "w", "na", "do", "oraz",
    ]
}
