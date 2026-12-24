import Foundation

/// The journal classifies the fat in the soap, independently of other animal-derived additives.
enum SoapFatRule {
    static let withFat = "荤皂"
    static let withoutFat = "素皂"

    private static let names = [
        "beeftallow": "牛脂", "bisontallow": "野牛脂", "tallow": "动物脂", "duckfat": "鸭脂",
        "tallowunspecified": "动物脂", "tallowbeef": "牛脂", "tallowbison": "野牛脂",
        "grassfedbeeftallow": "牛脂", "grassfedbisontallow": "野牛脂", "wagyubeeftallow": "和牛牛脂",
        "beeffat": "牛脂", "beefsuet": "牛脂", "suet": "动物脂", "muttontallow": "羊脂",
        "sheeptallow": "羊脂", "deertallow": "鹿脂", "venisontallow": "鹿脂", "goattallow": "山羊脂",
        "lard": "猪油", "porkfat": "猪油", "porklard": "猪油", "goosefat": "鹅油", "gooseoil": "鹅油",
        "duckoil": "鸭脂", "horseoil": "马油", "horsefat": "马油", "emuoil": "鸸鹋油",
        "ostrichoil": "鸵鸟油", "badgerfat": "獾脂", "badgeroil": "獾脂", "minkoil": "水貂油",
        "animalfat": "动物脂", "animalfats": "动物脂", "animaloil": "动物油",
        "fishoil": "鱼油", "camelfat": "驼脂", "camelmilkfat": "驼乳脂", "boarfat": "野猪油",
        "buffalotallow": "水牛脂", "bearfat": "熊脂", "chickenfat": "鸡油", "tallowate": "动物脂肪酸盐",
        "potassiumtallowate": "动物脂肪酸钾", "sodiumtallowate": "动物脂肪酸钠",
        "sodiumlardate": "猪油脂肪酸钠", "potassiumlardate": "猪油脂肪酸钾",
        "milkfat": "乳脂", "butterfat": "乳脂",
        "lanolin": "羊毛脂", "lanolinanhydrous": "羊毛脂", "anhydrouslanolin": "羊毛脂",
        "lanolinoil": "羊毛脂油", "woolfat": "羊毛脂", "woolwax": "羊毛脂", "adepslanae": "羊毛脂",
        "hydrogenatedlanolin": "氢化羊毛脂", "lanolinwax": "羊毛脂蜡", "lanolinalcohol": "羊毛脂醇",
        "lanolinwoolwax": "羊毛脂", "lanolinwoolfat": "羊毛脂", "lanolincera": "羊毛脂",
        "potassiumlanolate": "羊毛脂酸钾", "sodiumlanolate": "羊毛脂酸钠"
    ]
    private static let chinese = Set(names.values).union([
        "牛油", "牛油脂", "牛脂肪", "牛脂肪酸钾", "牛脂肪酸钠", "野牛油", "和牛油", "羊油", "羊脂肪",
        "猪脂", "鸭油", "马脂", "鹅脂", "驼脂", "鹿油", "獾油", "鱼油", "动物油脂", "动物脂肪",
        "无水羊毛脂", "羊毛蜡", "羊毛油", "羊毛脂肪酸钾", "羊毛脂肪酸钠", "鵝油", "鴨油", "馬油", "鴨脂"
    ])

    static func fatName(_ raw: String) -> String? {
        // Exact ingredient names avoid matches inside avocado oil (牛油果油), shea butter or tallow-free claims.
        let token = raw.replacingOccurrences(of: #"(?i)^\s*(?:ingredients?|inci|成分)\s*[:：]\s*"#,
                                             with: "", options: .regularExpression)
        var key = ReferenceProduct.key(token)
        if key.hasPrefix("saponified") { key.removeFirst("saponified".count) }
        if chinese.contains(key) { return key }
        if let name = names[key] { return name }
        // INCI labels often include a second-language name, e.g. Lanolin (羊毛脂).
        if let opening = token.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            let base = ReferenceProduct.key(String(token[..<opening]))
            return chinese.contains(base) ? base : names[base]
        }
        return nil
    }

    static func firstFat(in terms: [String]) -> String? {
        terms.first { fatName($0) != nil }
    }

    static func fatFreeClaim(_ raw: String) -> Bool {
        let key = ReferenceProduct.key(raw)
        return ["vegan", "veganbase", "veganformula", "vegansoapbase", "100vegan",
                "plantbased", "plantbasedbase", "vegetablebase", "100vegetable", "noanimalfats",
                "noanimalfat", "animalfatfree", "纯植物皂基", "无动物油脂", "不含动物油脂", "纯素"].contains(key)
    }

    static func classify(_ raw: String) -> String? {
        let terms = raw.components(separatedBy: CharacterSet(charactersIn: ",;，；、\n"))
        if firstFat(in: terms) != nil { return withFat }
        if fatFreeClaim(raw) { return withoutFat }
        // Inspect the entire input before the editor limits displayed highlights to eight.
        let lower = raw.lowercased()
        guard !["...", "…", "etc.", "key ingredients", "highlights", "partial list", "特色成分", "部分成分"]
            .contains(where: lower.contains) else { return nil }
        let fields = terms.map(ReferenceProduct.key).filter { !$0.isEmpty }
        guard fields.count > 1 else { return nil }
        let indicators = ["oil", "butter", "stearate", "stearicacid", "cocoate", "potassiumpalmate",
                          "油", "果脂", "籽脂", "酸钾", "酸钠", "硬脂酸", "棕榈酸"]
        return fields.contains { term in indicators.contains(where: term.hasSuffix) } ? withoutFat : nil
    }

    static func localProposal(for target: GearMetadataTarget) -> GearMetadataProposal? {
        guard target.item.category == .soap, target.fields.contains(.soapFormula),
              let fat = firstFat(in: target.item.productValues(.ingredients)) else { return nil }
        return GearMetadataProposal(item: target.item, field: .soapFormula, value: withFat,
            original: L10n.t("已有成分含 \(fat)", "Saved ingredient · \(fat)"))
    }
}
