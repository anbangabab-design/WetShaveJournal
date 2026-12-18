import Foundation

extension GearMetadataProposal {
    var catalogsAgree: Bool {
        guard versionHint == nil, !sourceLinks.contains(where: \.contradicts) else { return false }
        let hosts = Set(sourceLinks.compactMap { $0.url.host })
        return hosts.contains("wetshavingdatabase.com") && hosts.contains("shaveindex.com")
    }
}

extension ReferenceProduct {
    // These are display translations of explicitly listed terms. Unknown perfume notes keep their spelling.
    private static let notes = [
        "almond": "杏仁", "amber": "琥珀", "ambergris": "龙涎香", "apple": "苹果", "basil": "罗勒", "bayrum": "月桂朗姆",
        "bergamot": "佛手柑", "blackpepper": "黑胡椒", "cardamom": "小豆蔻", "cedar": "雪松", "cedarwood": "雪松",
        "cherry": "樱桃", "cinnamon": "肉桂", "citrus": "柑橘", "clove": "丁香", "cloves": "丁香", "cocoa": "可可",
        "coffee": "咖啡", "cognac": "干邑", "cypriol": "香附子", "eucalyptus": "尤加利", "fig": "无花果",
        "frankincense": "乳香", "fruit": "果香", "ginger": "姜", "grapefruit": "葡萄柚", "incense": "焚香",
        "jasmine": "茉莉", "juniper": "杜松", "labdanum": "劳丹脂", "lavender": "薰衣草", "leather": "皮革",
        "lemon": "柠檬", "lime": "青柠", "mandarin": "橘子", "menthol": "薄荷醇", "mint": "薄荷", "musk": "麝香",
        "neroli": "橙花", "nutmeg": "肉豆蔻", "oakmoss": "橡苔", "orange": "甜橙", "orangeblossom": "橙花",
        "osmanthus": "桂花", "oud": "沉香", "patchouli": "广藿香", "peach": "桃", "pepper": "胡椒",
        "pepperwood": "胡椒木", "petrichor": "雨后泥土", "pine": "松木", "pineapple": "菠萝", "rose": "玫瑰",
        "rosemary": "迷迭香", "rum": "朗姆酒", "sage": "鼠尾草", "sandalwood": "檀香", "spices": "香辛料",
        "thyme": "百里香", "tobacco": "烟草", "tobaccoleaf": "烟叶", "tonkabean": "零陵香豆", "vanilla": "香草",
        "vetiver": "香根草", "whitepepper": "白胡椒", "woods": "木香", "unscented": "无香",
        "aldehydes": "醛香", "amberaccord": "琥珀香", "ambroxan": "降龙涎香醚", "amyris": "西印度檀香",
        "anise": "茴芹", "aquaticfreshaccord": "清新水生调", "bay": "月桂", "baylaurel": "月桂叶",
        "benzoin": "安息香", "blacktea": "红茶", "blackvolcanicseasalt": "黑色火山海盐", "blackcurrant": "黑加仑",
        "bloodorange": "血橙", "boozyunspecified": "酒香", "bourbon": "波本威士忌", "butter": "黄油",
        "camphor": "樟脑", "cannabis": "大麻", "caramel": "焦糖", "carnation": "康乃馨", "cashmerewood": "羊绒木",
        "champaca": "黄兰", "champagne": "香槟", "cherrywood": "樱桃木", "chocolate": "巧克力", "chypre": "西普调",
        "citrusunspecified": "柑橘", "clarysage": "快乐鼠尾草", "coastaldriftwood": "海岸浮木", "cognacbrandy": "干邑白兰地",
        "cypress": "柏木", "dogwood": "山茱萸", "dragonsblood": "龙血树脂", "driedfruit": "干果", "driedfruits": "干果",
        "driftwood": "浮木", "eaudecologne": "古龙水", "elemi": "榄香脂", "fennel": "小茴香", "fenugreek": "葫芦巴",
        "fern": "蕨类", "fir": "冷杉", "floralunspecified": "花香", "fougere": "馥奇调", "geranium": "天竺葵",
        "greenapple": "青苹果", "greenleaves": "绿叶", "greentea": "绿茶", "guaiacwood": "愈创木", "hay": "干草",
        "heliotrope": "天芥菜", "hemp": "大麻", "hibawood": "罗汉柏", "iris": "鸢尾", "isoesuper": "Iso E Super",
        "italianbergamot": "意大利佛手柑", "lavandin": "杂交薰衣草", "licoricecandy": "甘草糖", "lilyofthevalley": "铃兰",
        "magnolia": "木兰", "marjoramoregano": "马郁兰 / 牛至", "mimosa": "含羞草", "moss": "苔藓", "myrrh": "没药",
        "oak": "橡木", "oriental": "东方调", "pastrybakedgoods": "烘焙点心", "petitgrain": "苦橙叶", "plum": "李子",
        "praline": "果仁糖", "raspberry": "覆盆子", "resinsunspecified": "树脂", "saffron": "藏红花", "seasalt": "海盐",
        "smoke": "烟熏", "smokedvanillabean": "烟熏香草豆", "spice": "香辛料", "spicesunspecified": "香辛料",
        "spruce": "云杉", "staranise": "八角", "tangerine": "橘子", "tonka": "零陵香豆", "violet": "紫罗兰",
        "violetleaf": "紫罗兰叶", "virginiatobacco": "弗吉尼亚烟草", "westindianbay": "西印度月桂",
        "whisky": "威士忌", "whiteflowers": "白花", "woodsunspecified": "木香", "wormwood": "苦艾"
    ]
    private static let families = [
        "barbershop": "理发店", "gourmand": "美食调", "amberresinous": "东方调", "cologne": "古龙",
        "fougere": "馥奇调", "woody": "木质调", "citrus": "柑橘调", "leathertobacco": "皮革/烟草",
        "aquatic": "水生/清新", "fresh": "水生/清新", "floral": "花香调", "unscented": "无香"
    ]
    private static let animal = [
        "beeftallow": "牛脂", "bisontallow": "野牛脂", "tallow": "动物脂", "duckfat": "鸭脂", "lanolin": "羊毛脂",
        "goatsmilk": "山羊奶", "goatmilk": "山羊奶", "donkeymilk": "驴奶", "yogurt": "酸奶", "buttermilk": "酪乳",
        "eggwhites": "蛋清", "honey": "蜂蜜", "beeswax": "蜂蜡", "potassiumtallowate": "动物脂肪酸钾",
        "sodiumtallowate": "动物脂肪酸钠"
    ]
    private static let oils = [
        "sheabutter": "乳木果脂", "mangobutter": "芒果脂", "castoroil": "蓖麻油", "coconutoil": "椰子油",
        "cocosnuciferaoil": "椰子油", "coconutmilk": "椰奶", "jojobaoil": "霍霍巴油", "arganoil": "摩洛哥坚果油",
        "kokumbutter": "印度藤黄籽脂", "almondoil": "杏仁油", "oliveoil": "橄榄油", "avocadooil": "牛油果油",
        "menthol": "薄荷醇", "babassuoil": "巴巴苏油", "murumurubutter": "木鲁星果棕脂", "cocoabutter": "可可脂"
    ]

    static func texture(_ text: String) -> String? {
        let title = key(text).replacingOccurrences(of: "preandpostshave", with: "preshave")
        let options = [
            ("须前油", ["preshaveoil", "须前油"]), ("须前霜", ["preshavecream", "须前霜", "须前膏"]),
            ("须前凝胶", ["preshavegel", "须前凝胶"]), ("须前皂", ["preshavesoap", "须前皂"])
        ]
        let matches = options.filter { $0.1.contains(where: title.contains) }
        return matches.count == 1 ? matches[0].0 : nil
    }

    private var namedBase: String? {
        guard let base = properties["base"], base.count <= 100, !base.contains(where: \.isNewline),
              !Self.key(base).contains("shavingsoap"), !Self.key(base).contains("shavingcream"),
              !["tallow", "vegan", "unknown", "unspecified"].contains(Self.key(base)) else { return nil }
        return base
    }

    private static func baseKey(_ raw: String) -> String {
        let short = SoapBaseDisplay.shortName(raw)
        return key(short.replacingOccurrences(of: #"(?i)\s+(?:soap\s+)?base$"#, with: "", options: .regularExpression))
    }

    private func suggestions(for target: GearMetadataTarget) -> [GearMetadataProposal] {
        var result: [GearMetadataProposal] = []
        func add(_ field: GearMetadataField, _ value: String, _ evidence: String) {
            guard target.fields.contains(field), !value.isEmpty else { return }
            let source = GearMetadataSource(url: url, excerpt: String("\(name) · \(evidence)".prefix(280)), contradicts: false)
            result.append(GearMetadataProposal(item: target.item, field: field, value: value, original: value,
                                               sourceLinks: [source]))
        }
        if target.item.category == .preShave {
            if let texture = Self.texture(name) { add(.preShaveTexture, texture, category) }
            return result
        }
        if let family = properties["scent family"], let label = Self.families[Self.key(family)] {
            add(.scentFamilies, label, family)
        }
        if let notes = properties["scent notes"] {
            let terms = Self.terms(notes).filter {
                !["unknown", "none", "na", "noscentnotes"].contains(Self.key($0))
            }
            var seen = Set<String>()
            let values = terms.map { Self.notes[Self.key($0)] ?? $0 }.filter { seen.insert($0).inserted }
            if values.count <= 32 && terms.contains(where: { Self.notes[Self.key($0)] != nil }) {
                add(.scentNotes, values.joined(separator: "、"), notes)
            }
        }
        let ingredients = Self.terms(properties["ingredient list"] ?? "")
        if target.item.category == .afterShave {
            if let alcohol = alcoholEvidence { add(.alcohol, alcohol.value, alcohol.term) }
            return result
        }
        if let base = namedBase { add(.soapBase, base, base) }
        if let known = GearMetadataField.trimmed(target.item.soapBase),
           Self.baseKey(known) != Self.baseKey(namedBase ?? "") {
            return result
        }
        let terms = ingredients + Self.terms(properties["fats & oils"] ?? "") + Self.terms(properties["milk"] ?? "")
        let animal = terms.first { Self.animal[Self.key($0)] != nil }
        let vegan = properties["base"]?.lowercased().split(whereSeparator: { !$0.isLetter }).contains("vegan") == true
        if let animal, !vegan { add(.soapFormula, "荤皂", animal) }
        if vegan, animal == nil { add(.soapFormula, "素皂", properties["base"] ?? "") }
        var seen = Set<String>()
        let pairs = terms.compactMap { raw -> (String, String)? in
            let key = Self.key(raw)
            guard let value = Self.animal[key] ?? Self.oils[key], seen.insert(value).inserted else { return nil }
            return (value, raw)
        }.prefix(8)
        add(.ingredients, pairs.map(\.0).joined(separator: "、"), pairs.map(\.1).joined(separator: ", "))
        return result
    }

    // Neither fatty alcohols nor "No alcohol listed" establish the presence or absence of ethanol.
    private var alcoholEvidence: (value: String, term: String)? {
        let alcohol = Self.terms(properties["ingredient list"] ?? "").first {
            ["alcohol", "ethanol", "ethylalcohol", "alcoholdenat", "denaturedalcohol", "sdalcohol40",
             "sdalcohol40b", "alcoholdenatured"].contains(Self.key($0))
        }
        let free = Self.key(properties["alcohol"] ?? "") == "alcoholfree"
        if let alcohol, !free { return ("含酒精", alcohol) }
        if free, alcohol == nil { return ("无酒精", properties["alcohol"] ?? "") }
        return nil
    }

    /// The warning is not a proposal. An existing value can never be selected for replacement here.
    func warning(for item: GearItem) -> GearMetadataSource? {
        let detail: String
        if item.category == .afterShave, let saved = item.productValues(.alcohol).first,
           let evidence = alcoholEvidence, saved != evidence.value {
            detail = "\(GearProductField.alcohol.display(saved)) ↔ \(evidence.term)"
        } else if item.category == .soap, let saved = GearMetadataField.trimmed(item.soapBase),
                  let base = namedBase, Self.baseKey(saved) != Self.baseKey(base) {
            detail = "\(saved) ↔ \(base)"
        } else { return nil }
        return GearMetadataSource(url: url, excerpt: "\(item.canonicalDisplayName) · \(detail)", contradicts: true)
    }

    private static func terms(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",;")).compactMap {
            guard let word = GearMetadataField.trimmed($0), word.count <= 50,
                  !word.contains(where: \.isNewline), !word.contains("<"), !word.contains("://") else { return nil }
            return word
        }
    }

    /// Never let a disagreement silently become a default selection.
    static func review(_ products: [Self], for target: GearMetadataTarget) -> [GearMetadataProposal] {
        let matches = products.filter { $0.matches(target.item) }
        let bases = Set(matches.compactMap(\.namedBase).map(baseKey))
        let types = Set(matches.map { key($0.category) })
        let differentForms = types.contains(where: { $0.contains("balm") }) && types.count > 1
        var proposals = [GearMetadataProposal]()
        for product in matches {
            for proposal in product.suggestions(for: target) {
                if bases.count > 1 && [.soapFormula, .ingredients].contains(proposal.field) { continue }
                if differentForms && proposal.field == .alcohol { continue }
                if let i = proposals.firstIndex(where: {
                    if $0.id == proposal.id { return true }
                    guard $0.field == proposal.field, [.ingredients, .scentNotes].contains(proposal.field) else {
                        return false
                    }
                    return Set($0.value.split(separator: "、")) == Set(proposal.value.split(separator: "、"))
                }) {
                    if !proposals[i].sourceLinks.contains(where: { $0.url == product.url }) {
                        proposals[i].sourceLinks += proposal.sourceLinks
                    }
                } else {
                    proposals.append(proposal)
                }
            }
        }
        if target.fields.contains(.preShaveTexture), proposals.isEmpty,
           let texture = texture(target.item.name + " " + target.item.model) {
            let label = L10n.t("来自现有品名，请核对包装", "From the saved name. Check the label.")
            proposals.append(GearMetadataProposal(item: target.item, field: .preShaveTexture,
                                                  value: texture, original: label))
        }
        let counts = Dictionary(grouping: proposals, by: \.fieldID)
        for index in proposals.indices where (counts[proposals[index].fieldID]?.count ?? 0) > 1 {
            proposals[index].versionHint = L10n.t("资料库记录有差异，请选一项或留空", "Sources differ. Choose one or leave blank.")
        }
        return proposals
    }
}
