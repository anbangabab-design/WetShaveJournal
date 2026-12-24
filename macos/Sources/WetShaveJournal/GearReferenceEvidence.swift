import Foundation

extension GearMetadataProposal {
    var catalogsAgree: Bool {
        guard !isAIFallback, versionHint == nil, !sourceLinks.contains(where: \.contradicts) else { return false }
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
        "whisky": "威士忌", "whiteflowers": "白花", "woodsunspecified": "木香", "wormwood": "苦艾",
        "coconut": "椰子", "talc": "爽身粉", "spearmint": "留兰香", "sichuanpepper": "花椒",
        "coumarin": "香豆素", "pimento": "多香果", "barbershop": "理发店皂香", "greenfig": "青无花果", "honey": "蜂蜜"
    ]
    private static let families = [
        "gourmand": "美食调", "amberresinous": "琥珀调", "amber": "琥珀调",
        "fougere": "馥奇调", "woody": "木质调", "citrus": "柑橘调", "leather": "皮革调",
        "aquatic": "水生调", "tobacco": "烟草调", "floral": "花香调", "unscented": "无香",
        "aquaticmarine": "水生调", "marine": "水生调", "coniferous": "木质调",
        "spicy": "辛香调", "green": "绿叶调", "aromaticherbal": "芳香草本调", "fruity": "果香调",
        "chypremossy": "西普调", "chypre": "西普调",
        "oriental": "琥珀调", "aromatic": "芳香草本调", "herbal": "芳香草本调",
        "woods": "木质调", "fragrancefree": "无香", "unfragranced": "无香",
        "东方调": "琥珀调", "无香型": "无香", "无香精": "无香"
    ]

    static func primaryFamily(_ raw: String) -> String? {
        if GearProductField.scentFamilies.options.contains(raw) { return raw }
        return families[key(raw)]
    }

    private static let additives = [
        "goatsmilk": "山羊奶", "goatmilk": "山羊奶", "donkeymilk": "驴奶", "yogurt": "酸奶", "buttermilk": "酪乳",
        "eggwhites": "蛋清", "honey": "蜂蜜", "beeswax": "蜂蜡", "sheepmilk": "绵羊奶",
        "camelmilk": "骆驼奶", "ceraalba": "蜂蜡", "ceraalbabeeswax": "蜂蜡",
        "hydrolyzedsilk": "水解蚕丝", "tussahsilk": "柞蚕丝"
    ]
    private static let oils = [
        "sheabutter": "乳木果脂", "mangobutter": "芒果脂", "castoroil": "蓖麻油", "coconutoil": "椰子油",
        "cocosnuciferaoil": "椰子油", "coconutmilk": "椰奶", "jojobaoil": "霍霍巴油", "arganoil": "摩洛哥坚果油",
        "kokumbutter": "印度藤黄籽脂", "almondoil": "杏仁油", "oliveoil": "橄榄油", "avocadooil": "牛油果油",
        "menthol": "薄荷醇", "babassuoil": "巴巴苏油", "murumurubutter": "木鲁星果棕脂", "cocoabutter": "可可脂",
        "cocosnuciferacoconutoil": "椰子油", "ricinuscommunisoil": "蓖麻油", "cupuacubutter": "古布阿苏脂",
        "butyrospermumparkiisheabutter": "乳木果脂", "butyrospermumparkiibutter": "乳木果脂",
        "simmondsiachinensisjojobaseedoil": "霍霍巴油", "macadamiaoil": "澳洲坚果油",
        "macadamiaternifoliaseedoil": "澳洲坚果油", "prunusamygdalusdulcissweetalmondoil": "甜杏仁油",
        "grapeseedoil": "葡萄籽油", "vitisviniferagrapeseedoil": "葡萄籽油", "sunfloweroil": "葵花籽油",
        "crambeabyssinicaseedoil": "深海两节荠籽油", "squalane": "角鲨烷", "aloevera": "芦荟",
        "kaolin": "高岭土", "kaolinclay": "高岭土", "hyaluronicacid": "透明质酸", "bacuributter": "巴库里脂"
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

    static func afterShaveForm(_ text: String) -> String? {
        let tokens = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let forms = [("splash", "须后水"), ("balm", "须后乳"), ("gel", "须后凝胶"), ("wax", "须后膏")]
        let matches = forms.filter { tokens.contains($0.0) || text.contains($0.1) }
        return matches.count == 1 ? matches[0].1 : nil
    }

    var afterShaveForm: String? { Self.afterShaveForm(category + " " + name) }

    private var namedBase: String? {
        guard let base = properties["base"], base.count <= 100, !base.contains(where: \.isNewline),
              !Self.key(base).contains("shavingsoap"), !Self.key(base).contains("shavingcream"),
              !["tallow", "vegan", "unknown", "unspecified"].contains(Self.key(base)) else { return nil }
        return base
    }

    static func baseKey(_ raw: String) -> String {
        let short = SoapBaseDisplay.shortName(raw)
        let label = short.replacingOccurrences(of: #"(?i)\s+(?:soap\s+)?base$"#, with: "", options: .regularExpression)
        // C4 and C4+ are different recipes even though punctuation is normally ignored.
        return label.components(separatedBy: "+").map(key).joined(separator: "+")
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
        if let family = properties["scent family"] {
            let tag = Self.key(family)
            if let style = ScentTaxonomy.style(family) {
                add(.shavingStyle, style, family)
            } else if let label = Self.primaryFamily(family) {
                add(.scentFamilies, label, family)
            } else if ["leathertobacco", "leathertobaccosmoky"].contains(tag),
                      let notes = properties["scent notes"], let label = ScentTaxonomy.leatherOrTobacco(notes) {
                add(.scentFamilies, label, family + " · " + notes)
            }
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
        guard category != "Scent" else { return result }
        let ingredients = Self.terms(properties["ingredient list"] ?? "")
        if target.item.category == .afterShave {
            if let form = afterShaveForm { add(.afterShaveType, form, category) }
            if let alcohol = alcoholEvidence, acceptsAlcoholEvidence(for: target.item) {
                add(.alcohol, alcohol.value, alcohol.term)
            }
            return result
        }
        if let base = namedBase { add(.soapBase, base, base) }
        if let known = GearMetadataField.trimmed(target.item.soapBase),
           Self.baseKey(known) != Self.baseKey(namedBase ?? "") {
            return result
        }
        let terms = ingredients + ["fats & oils", "milk", "animal ingredients"].flatMap { Self.terms(properties[$0] ?? "") }
        let fat = SoapFatRule.firstFat(in: terms)
        let base = properties["base"] ?? ""
        let claim = SoapFatRule.fatFreeClaim(base)
        let list = properties["ingredient list"] ?? ""
        let saved = target.item.productValues(.soapFormula).first
        if let fat {
            guard saved != SoapFatRule.withoutFat, !claim else { return result }
            add(.soapFormula, SoapFatRule.withFat, fat)
        } else if claim || SoapFatRule.classify(list) == SoapFatRule.withoutFat {
            guard saved != SoapFatRule.withFat,
                  SoapFatRule.firstFat(in: target.item.productValues(.ingredients)) == nil else { return result }
            add(.soapFormula, SoapFatRule.withoutFat, claim ? base : list)
        }
        var seen = Set<String>()
        let pairs = terms.compactMap { raw -> (String, String)? in
            let key = Self.key(raw)
            guard let value = SoapFatRule.fatName(raw) ?? Self.additives[key] ?? Self.oils[key],
                  seen.insert(value).inserted else { return nil }
            return (value, raw)
        }.prefix(8)
        add(.ingredients, pairs.map(\.0).joined(separator: "、"), pairs.map(\.1).joined(separator: ", "))
        return result
    }

    private func acceptsAlcoholEvidence(for item: GearItem) -> Bool {
        let known = item.productValues(.afterShaveType).first ?? Self.afterShaveForm(item.name + " " + item.model)
        return known == nil || known == afterShaveForm
    }

    // Neither fatty alcohols nor "No alcohol listed" establish the presence or absence of ethanol.
    static func isEthanol(_ term: String) -> Bool {
        ["alcohol", "ethanol", "ethylalcohol", "alcoholdenat", "denaturedalcohol", "sdalcohol40",
         "sdalcohol40b", "alcoholdenatured", "grainalcohol", "organicgrainalcohol", "vodka",
         "ethylalcoholdenat", "酒精", "乙醇", "变性乙醇", "变性酒精", "含酒精"].contains(key(term))
    }

    private var alcoholEvidence: (value: String, term: String)? {
        let alcohol = Self.terms(properties["ingredient list"] ?? "").first(where: Self.isEthanol)
        let free = Self.key(properties["alcohol"] ?? "") == "alcoholfree"
        if let alcohol, !free { return ("含酒精", alcohol) }
        if free, alcohol == nil { return ("无酒精", properties["alcohol"] ?? "") }
        return nil
    }

    /// The warning is not a proposal. An existing value can never be selected for replacement here.
    func warning(for item: GearItem) -> GearMetadataSource? {
        let detail: String
        if item.category == .afterShave, acceptsAlcoholEvidence(for: item), let saved = item.productValues(.alcohol).first,
           let evidence = alcoholEvidence, saved != evidence.value {
            detail = "\(GearProductField.alcohol.display(saved)) ↔ \(evidence.term)"
        } else if item.category == .soap, let saved = GearMetadataField.trimmed(item.soapBase),
                  let base = namedBase, Self.baseKey(saved) != Self.baseKey(base) {
            detail = "\(saved) ↔ \(base)"
        } else { return nil }
        return GearMetadataSource(url: url, excerpt: "\(item.canonicalDisplayName) · \(detail)", contradicts: true)
    }

    private static func terms(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",;，；、\n")).compactMap {
            guard let word = GearMetadataField.trimmed($0), word.count <= 50,
                  !word.contains(where: \.isNewline), !word.contains("<"), !word.contains("://") else { return nil }
            return word
        }
    }

    static func mixedForms(_ matches: [Self]) -> Bool {
        let forms = Set(matches.compactMap(\.afterShaveForm))
        return forms.count > 1 || matches.contains { product in
            let category = afterShaveForm(product.category)
            let title = afterShaveForm(product.name)
            return category != nil && title != nil && category != title
        }
    }

    /// Never let a disagreement silently become a default selection.
    static func review(_ products: [Self], for target: GearMetadataTarget) -> [GearMetadataProposal] {
        let matches = products.filter { $0.category != "Scent" && $0.matches(target.item) }
        let bases = Set(matches.compactMap(\.namedBase).map(baseKey))
        let mixedForms = mixedForms(matches)
        // A generic aftershave page could describe a splash while the other source describes a balm.
        let hasSpecificForm = matches.contains { $0.afterShaveForm != nil }
        var proposals = [GearMetadataProposal]()
        for product in matches {
            for proposal in product.suggestions(for: target) {
                if bases.count > 1 && [.soapFormula, .ingredients].contains(proposal.field) { continue }
                if mixedForms && [.afterShaveType, .alcohol].contains(proposal.field) { continue }
                if hasSpecificForm && product.afterShaveForm == nil && proposal.field == .alcohol { continue }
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
        if let scent = products.first(where: { $0.category == "Scent" && $0.matches(target.item) }) {
            let answered = Set(proposals.map(\.field))
            for var proposal in scent.suggestions(for: target) where !answered.contains(proposal.field) {
                proposal.versionHint = L10n.t("同品牌同名香型，请核对这款产品的版本", "Same maker and scent. Check the product version.")
                proposals.append(proposal)
            }
        }
        if let local = SoapFatRule.localProposal(for: target), !proposals.contains(where: { $0.field == .soapFormula }) {
            proposals.append(local)
        }
        if let style = target.nameStyleProposal, !proposals.contains(where: { $0.field == .shavingStyle }) {
            proposals.append(style)
        }
        if bases.allSatisfy({ $0 == target.item.soapBase.map(baseKey) }) {
            proposals += GearFormulaReference.suggestions(for: target, alongside: proposals)
        }
        if target.fields.contains(.soapFormula), bases.count < 2,
           !proposals.contains(where: { $0.field == .soapFormula }),
           SoapFatRule.classify(target.item.productValues(.ingredients).joined(separator: "、")) == SoapFatRule.withoutFat {
            let hint = L10n.t("仅按已存特色成分推测，请核对完整配方。",
                              "Estimated from saved highlights. Check the full ingredient list.")
            proposals.append(GearMetadataProposal(item: target.item, field: .soapFormula, value: SoapFatRule.withoutFat,
                original: target.item.productValues(.ingredients).joined(separator: "、"), versionHint: hint))
        }
        let names = [target.item.name, target.item.model] + target.item.rawKeys.map {
            String($0.split(separator: "|").last ?? "")
        }
        let pre = target.item.category == .preShave
        let field: GearMetadataField = pre ? .preShaveTexture : .afterShaveType
        if target.fields.contains(field), !proposals.contains(where: { $0.field == field }),
           let form = pre ? texture(names.joined(separator: " ")) : afterShaveForm(names.joined(separator: " ")) {
            let label = L10n.t("来自现有品名，请核对包装", "From the saved name. Check the label.")
            proposals.append(GearMetadataProposal(item: target.item, field: field, value: form, original: label))
        }
        let counts = Dictionary(grouping: proposals, by: \.fieldID)
        for index in proposals.indices where (counts[proposals[index].fieldID]?.count ?? 0) > 1 {
            proposals[index].versionHint = L10n.t("资料库记录有差异，请选一项或留空", "Sources differ. Choose one or leave blank.")
        }
        return proposals
    }
}
