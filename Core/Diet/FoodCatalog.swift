import Foundation

/// Ein Lebensmittel mit typischen Werten je 100 g oder 100 ml.
public struct FoodItem: Hashable, Identifiable, Sendable {
    public let id: String
    public let english: String
    public let german: String
    public let per100: Nutrients
    /// Übliche Portion in Gramm oder Milliliter.
    public let portion: Double
    let keywords: String

    init(_ id: String, _ english: String, _ german: String, _ kcal: Double, _ protein: Double, _ sugar: Double,
         portion: Double, also keywords: String = "") {
        self.id = id
        self.english = english
        self.german = german
        per100 = Nutrients(kcal: kcal, protein: protein, sugar: sugar)
        self.portion = portion
        self.keywords = FoodCatalog.normalized([english, german, keywords].joined(separator: " "))
    }

    public func name(_ language: PulseLanguage) -> String { language == .de ? german : english }

    public func entry(grams: Double, day: String, time: String?, language: PulseLanguage, loggedAt: Date = Date()) -> FoodEntry {
        FoodEntry(day: day, time: time, name: name(language), grams: grams, nutrients: per100 * (grams / 100), loggedAt: loggedAt)
    }
}

/// Kleine Liste üblicher Lebensmittel, damit Eintragen offline und ohne Konto
/// geht. Gerundete Durchschnittswerte; die Packung ist genauer.
public enum FoodCatalog {
    /// Klein geschrieben, ohne Akzente, „ß“ als „ss“.
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ß", with: "ss")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Jedes Wort der Suche muss am Anfang eines Wortes oder darin vorkommen;
    /// Treffer am Namensanfang zuerst.
    public static func search(_ text: String, language: PulseLanguage) -> [FoodItem] {
        let query = normalized(text)
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        func rank(_ item: FoodItem) -> Int {
            if normalized(item.name(language)).hasPrefix(query) { return 0 }
            return item.keywords.split(whereSeparator: { " ,".contains($0) }).contains { $0.hasPrefix(words[0]) } ? 1 : 2
        }
        let hits: [FoodItem] = all.filter { item in words.allSatisfy { item.keywords.contains($0) } }
        let ranked: [(rank: Int, name: String, item: FoodItem)] = hits.map { (rank($0), $0.name(language), $0) }
        return ranked.sorted { a, b in a.rank != b.rank ? a.rank < b.rank : a.name < b.name }.map(\.item)
    }

    public static let all: [FoodItem] = [
        FoodItem("apple", "Apple", "Apfel", 52, 0.3, 10.4, portion: 180),
        FoodItem("banana", "Banana", "Banane", 89, 1.1, 12.2, portion: 120),
        FoodItem("orange", "Orange", "Orange", 47, 0.9, 9.4, portion: 150),
        FoodItem("mandarin", "Mandarin", "Mandarine", 53, 0.8, 10.6, portion: 75, also: "clementine"),
        FoodItem("pear", "Pear", "Birne", 57, 0.4, 9.8, portion: 180),
        FoodItem("grapes", "Grapes", "Trauben", 69, 0.7, 15.5, portion: 150),
        FoodItem("strawberries", "Strawberries", "Erdbeeren", 32, 0.7, 4.9, portion: 150),
        FoodItem("blueberries", "Blueberries", "Heidelbeeren", 57, 0.7, 10, portion: 100, also: "blaubeeren"),
        FoodItem("raspberries", "Raspberries", "Himbeeren", 52, 1.2, 4.4, portion: 100),
        FoodItem("kiwi", "Kiwi", "Kiwi", 61, 1.1, 9, portion: 75),
        FoodItem("mango", "Mango", "Mango", 60, 0.8, 13.7, portion: 150),
        FoodItem("pineapple", "Pineapple", "Ananas", 50, 0.5, 9.9, portion: 150),
        FoodItem("watermelon", "Watermelon", "Wassermelone", 30, 0.6, 6.2, portion: 300),
        FoodItem("peach", "Peach", "Pfirsich", 39, 0.9, 8.4, portion: 150, also: "nectarine nektarine"),
        FoodItem("avocado", "Avocado", "Avocado", 160, 2, 0.7, portion: 100),
        FoodItem("dates", "Dates, dried", "Datteln, getrocknet", 282, 2.5, 63, portion: 30),
        FoodItem("raisins", "Raisins", "Rosinen", 299, 3.1, 59, portion: 30),
        FoodItem("tomato", "Tomato", "Tomate", 18, 0.9, 2.6, portion: 100),
        FoodItem("cucumber", "Cucumber", "Gurke", 15, 0.7, 1.7, portion: 150),
        FoodItem("pepper", "Bell pepper", "Paprika", 31, 1, 4.2, portion: 150),
        FoodItem("carrot", "Carrot", "Karotte", 41, 0.9, 4.7, portion: 80, also: "möhre"),
        FoodItem("broccoli", "Broccoli", "Brokkoli", 34, 2.8, 1.7, portion: 200),
        FoodItem("spinach", "Spinach", "Spinat", 23, 2.9, 0.4, portion: 150),
        FoodItem("salad", "Mixed salad, no dressing", "Gemischter Salat ohne Dressing", 17, 1.3, 1.5, portion: 150, also: "lettuce"),
        FoodItem("mushrooms", "Mushrooms", "Champignons", 22, 3.1, 2, portion: 100, also: "pilze"),
        FoodItem("corn", "Sweetcorn", "Mais", 86, 3.3, 6.3, portion: 100),
        FoodItem("peas", "Peas", "Erbsen", 81, 5.4, 5.7, portion: 100),
        FoodItem("potatoes", "Potatoes, boiled", "Kartoffeln, gekocht", 87, 1.9, 0.9, portion: 250),
        FoodItem("sweet_potato", "Sweet potato, baked", "Süßkartoffel, gebacken", 90, 2, 6.5, portion: 200),
        FoodItem("fries", "French fries", "Pommes", 312, 3.4, 0.3, portion: 150, also: "chips"),
        FoodItem("rice", "Rice, cooked", "Reis, gekocht", 130, 2.7, 0.1, portion: 200),
        FoodItem("pasta", "Pasta, cooked", "Nudeln, gekocht", 158, 5.8, 0.6, portion: 250, also: "spaghetti"),
        FoodItem("couscous", "Couscous, cooked", "Couscous, gekocht", 112, 3.8, 0.1, portion: 200),
        FoodItem("quinoa", "Quinoa, cooked", "Quinoa, gekocht", 120, 4.4, 0.9, portion: 200),
        FoodItem("bread_wholegrain", "Wholegrain bread", "Vollkornbrot", 230, 8, 3, portion: 50, also: "toast slice scheibe"),
        FoodItem("bread_white", "White bread", "Weißbrot", 265, 9, 5, portion: 40, also: "toast slice scheibe"),
        FoodItem("bread_roll", "Bread roll", "Brötchen", 275, 9, 3, portion: 60, also: "semmel"),
        FoodItem("croissant", "Croissant", "Croissant", 406, 8.2, 11.3, portion: 60, also: "gipfeli"),
        FoodItem("bagel", "Bagel", "Bagel", 257, 10, 5.1, portion: 100),
        FoodItem("pretzel", "Soft pretzel", "Brezel", 300, 8.5, 2, portion: 85, also: "breze"),
        FoodItem("tortilla", "Wheat tortilla", "Weizentortilla", 310, 8, 3, portion: 60, also: "wrap"),
        FoodItem("oats", "Oats, dry", "Haferflocken", 375, 13, 1, portion: 60, also: "porridge oatmeal"),
        FoodItem("granola", "Granola", "Knuspermüsli", 450, 9, 22, portion: 60, also: "muesli"),
        FoodItem("muesli", "Muesli, no added sugar", "Müsli, ohne Zuckerzusatz", 360, 11, 12, portion: 60),
        FoodItem("cornflakes", "Cornflakes", "Cornflakes", 378, 7, 8, portion: 40, also: "cereal"),
        FoodItem("egg", "Egg", "Ei", 143, 12.6, 0.4, portion: 60, also: "eier eggs"),
        FoodItem("chicken_breast", "Chicken breast, cooked", "Hähnchenbrust, gebraten", 165, 31, 0, portion: 150, also: "poulet huhn"),
        FoodItem("chicken_nuggets", "Chicken nuggets", "Chicken Nuggets", 290, 15, 0.5, portion: 120),
        FoodItem("turkey", "Turkey breast, cooked", "Putenbrust, gebraten", 147, 30, 0, portion: 150, also: "truthahn"),
        FoodItem("beef_steak", "Beef steak, cooked", "Rindersteak, gebraten", 217, 27, 0, portion: 200),
        FoodItem("minced_beef", "Minced beef, cooked", "Rinderhack, gebraten", 250, 26, 0, portion: 150, also: "ground hackfleisch"),
        FoodItem("pork", "Pork chop, cooked", "Schweinekotelett, gebraten", 231, 26, 0, portion: 150),
        FoodItem("schnitzel", "Schnitzel, breaded", "Schnitzel, paniert", 260, 19, 1, portion: 180),
        FoodItem("ham", "Cooked ham", "Kochschinken", 110, 19, 1, portion: 30),
        FoodItem("salami", "Salami", "Salami", 400, 22, 1, portion: 30),
        FoodItem("sausage", "Bratwurst", "Bratwurst", 300, 13, 0.5, portion: 120, also: "sausage wurst"),
        FoodItem("salmon", "Salmon, cooked", "Lachs, gebraten", 206, 22, 0, portion: 150),
        FoodItem("tuna", "Tuna, canned in water", "Thunfisch, in Wasser", 116, 26, 0, portion: 120),
        FoodItem("shrimp", "Prawns, cooked", "Garnelen, gekocht", 99, 24, 0.2, portion: 120, also: "shrimp crevetten"),
        FoodItem("white_fish", "White fish, cooked", "Weißfisch, gegart", 105, 23, 0, portion: 150, also: "cod kabeljau"),
        FoodItem("tofu", "Tofu", "Tofu", 130, 14, 0.6, portion: 125),
        FoodItem("lentils", "Lentils, cooked", "Linsen, gekocht", 116, 9, 1.8, portion: 200),
        FoodItem("chickpeas", "Chickpeas, cooked", "Kichererbsen, gekocht", 164, 8.9, 4.8, portion: 150),
        FoodItem("kidney_beans", "Kidney beans, cooked", "Kidneybohnen, gekocht", 127, 8.7, 0.3, portion: 150),
        FoodItem("hummus", "Hummus", "Hummus", 240, 7.5, 0.5, portion: 50),
        FoodItem("milk", "Milk, 3.5% fat", "Milch, 3,5 % Fett", 64, 3.4, 4.8, portion: 200),
        FoodItem("milk_low", "Milk, 1.5% fat", "Milch, 1,5 % Fett", 47, 3.5, 4.9, portion: 200),
        FoodItem("oat_milk", "Oat milk", "Hafermilch", 45, 0.8, 4, portion: 200, also: "haferdrink"),
        FoodItem("soy_milk", "Soy milk, unsweetened", "Sojamilch, ungesüßt", 33, 3.3, 0.2, portion: 200),
        FoodItem("yogurt", "Plain yogurt", "Naturjoghurt", 61, 3.5, 4.7, portion: 200, also: "yoghurt"),
        FoodItem("yogurt_greek", "Greek yogurt", "Griechischer Joghurt", 120, 6, 3.8, portion: 200),
        FoodItem("yogurt_fruit", "Fruit yogurt", "Fruchtjoghurt", 95, 3.5, 13, portion: 150),
        FoodItem("skyr", "Skyr, plain", "Skyr, natur", 63, 11, 4, portion: 200),
        FoodItem("quark", "Low-fat quark", "Magerquark", 67, 12, 4, portion: 250),
        FoodItem("cottage_cheese", "Cottage cheese", "Hüttenkäse", 98, 12, 2.7, portion: 150, also: "körniger frischkäse"),
        FoodItem("mozzarella", "Mozzarella", "Mozzarella", 250, 18, 1, portion: 60),
        FoodItem("gouda", "Gouda", "Gouda", 356, 25, 0.1, portion: 30, also: "cheese käse"),
        FoodItem("feta", "Feta", "Feta", 265, 14, 1, portion: 50),
        FoodItem("parmesan", "Parmesan", "Parmesan", 400, 36, 0.1, portion: 15),
        FoodItem("cream_cheese", "Cream cheese", "Frischkäse", 250, 6, 3.5, portion: 30),
        FoodItem("butter", "Butter", "Butter", 740, 0.7, 0.6, portion: 10),
        FoodItem("olive_oil", "Olive oil", "Olivenöl", 884, 0, 0, portion: 10, also: "oil öl"),
        FoodItem("mayonnaise", "Mayonnaise", "Mayonnaise", 690, 1, 1.5, portion: 15),
        FoodItem("ketchup", "Ketchup", "Ketchup", 105, 1.2, 22, portion: 20),
        FoodItem("honey", "Honey", "Honig", 304, 0.3, 82, portion: 15),
        FoodItem("sugar", "Sugar", "Zucker", 400, 0, 100, portion: 5),
        FoodItem("jam", "Jam", "Marmelade", 250, 0.4, 58, portion: 20, also: "konfitüre"),
        FoodItem("nutella", "Hazelnut spread", "Nuss-Nougat-Creme", 539, 6.3, 56.3, portion: 20, also: "nutella"),
        FoodItem("peanut_butter", "Peanut butter", "Erdnussbutter", 600, 25, 7, portion: 20, also: "erdnussmus"),
        FoodItem("almonds", "Almonds", "Mandeln", 579, 21, 4.4, portion: 30),
        FoodItem("walnuts", "Walnuts", "Walnüsse", 654, 15, 2.6, portion: 30),
        FoodItem("cashews", "Cashews", "Cashews", 553, 18, 5.9, portion: 30),
        FoodItem("peanuts", "Peanuts", "Erdnüsse", 585, 25, 4.5, portion: 30),
        FoodItem("nuts_mixed", "Mixed nuts", "Nussmischung", 600, 18, 4.5, portion: 30, also: "studentenfutter"),
        FoodItem("chocolate_milk", "Milk chocolate", "Milchschokolade", 535, 7.5, 52, portion: 25, also: "schokolade"),
        FoodItem("chocolate_dark", "Dark chocolate, 70%", "Zartbitterschokolade, 70 %", 580, 8, 29, portion: 25, also: "schokolade"),
        FoodItem("chocolate_bar", "Chocolate bar", "Schokoriegel", 490, 7, 50, portion: 50, also: "snickers mars"),
        FoodItem("gummy_bears", "Gummy bears", "Gummibärchen", 343, 6.9, 46, portion: 50, also: "haribo sweets candy"),
        FoodItem("biscuits", "Biscuits", "Kekse", 480, 6.5, 28, portion: 30, also: "cookies cookie"),
        FoodItem("cake", "Cake", "Kuchen", 370, 5, 28, portion: 100),
        FoodItem("donut", "Doughnut", "Donut", 420, 5, 22, portion: 60, also: "berliner krapfen"),
        FoodItem("muffin", "Muffin", "Muffin", 390, 5, 30, portion: 100),
        FoodItem("ice_cream", "Ice cream", "Eis", 205, 3.5, 21, portion: 100, also: "glace"),
        FoodItem("crisps", "Potato crisps", "Kartoffelchips", 536, 7, 1.5, portion: 40, also: "chips"),
        FoodItem("popcorn", "Popcorn, salted", "Popcorn, salzig", 500, 9, 1, portion: 40),
        FoodItem("protein_bar", "Protein bar", "Proteinriegel", 360, 33, 5, portion: 55),
        FoodItem("whey", "Whey protein powder", "Whey-Proteinpulver", 390, 78, 6, portion: 30, also: "eiweißpulver shake"),
        FoodItem("pizza_margherita", "Pizza margherita", "Pizza Margherita", 250, 10.5, 3.5, portion: 350),
        FoodItem("pizza_salami", "Pizza salami", "Pizza Salami", 270, 11.5, 3, portion: 370, also: "pepperoni"),
        FoodItem("burger", "Cheeseburger", "Cheeseburger", 255, 13.5, 5, portion: 220, also: "hamburger"),
        FoodItem("doner", "Doner kebab", "Döner Kebab", 215, 12, 2.5, portion: 380),
        FoodItem("falafel", "Falafel", "Falafel", 330, 13, 2, portion: 120),
        FoodItem("burrito", "Burrito", "Burrito", 190, 9, 2, portion: 350),
        FoodItem("sushi", "Sushi", "Sushi", 145, 5.5, 4, portion: 250, also: "maki nigiri"),
        FoodItem("pasta_bolognese", "Pasta bolognese", "Spaghetti Bolognese", 140, 7.5, 2.5, portion: 400),
        FoodItem("pasta_carbonara", "Pasta carbonara", "Spaghetti Carbonara", 210, 9, 1, portion: 350),
        FoodItem("lasagne", "Lasagne", "Lasagne", 150, 8.5, 3, portion: 350, also: "lasagna"),
        FoodItem("curry_chicken", "Chicken curry with rice", "Hähnchencurry mit Reis", 140, 8, 2, portion: 400),
        FoodItem("soup_vegetable", "Vegetable soup", "Gemüsesuppe", 40, 1.5, 2, portion: 350),
        FoodItem("pancakes", "Pancakes", "Pfannkuchen", 227, 6.4, 6, portion: 150, also: "crepe"),
        FoodItem("coffee", "Coffee, black", "Kaffee, schwarz", 2, 0.2, 0, portion: 200, also: "espresso"),
        FoodItem("cappuccino", "Cappuccino", "Cappuccino", 38, 2.1, 3, portion: 200),
        FoodItem("latte", "Latte macchiato", "Latte Macchiato", 50, 2.8, 4, portion: 300, also: "milchkaffee"),
        FoodItem("cola", "Cola", "Cola", 42, 0, 10.6, portion: 330, also: "coke"),
        FoodItem("cola_zero", "Cola, sugar-free", "Cola, zuckerfrei", 0.3, 0, 0, portion: 330, also: "coke zero light"),
        FoodItem("lemonade", "Lemonade", "Limonade", 40, 0, 9.5, portion: 330, also: "fanta sprite soda"),
        FoodItem("iced_tea", "Iced tea", "Eistee", 28, 0, 6.8, portion: 330),
        FoodItem("energy_drink", "Energy drink", "Energydrink", 45, 0, 11, portion: 250, also: "red bull"),
        FoodItem("orange_juice", "Orange juice", "Orangensaft", 45, 0.7, 8.4, portion: 200),
        FoodItem("apple_juice", "Apple juice", "Apfelsaft", 46, 0.1, 10, portion: 200),
        FoodItem("apple_spritzer", "Apple spritzer", "Apfelschorle", 25, 0, 5.6, portion: 330),
        FoodItem("smoothie", "Fruit smoothie", "Smoothie", 55, 0.6, 11, portion: 250),
        FoodItem("beer", "Beer", "Bier", 43, 0.5, 0, portion: 500),
        FoodItem("beer_free", "Beer, alcohol-free", "Bier, alkoholfrei", 25, 0.4, 3, portion: 500),
        FoodItem("wine_red", "Red wine", "Rotwein", 85, 0.1, 0.6, portion: 150),
        FoodItem("wine_white", "White wine", "Weißwein", 82, 0.1, 1, portion: 150),
        FoodItem("spritz", "Aperol spritz", "Aperol Spritz", 95, 0, 9, portion: 200),
    ]
}
