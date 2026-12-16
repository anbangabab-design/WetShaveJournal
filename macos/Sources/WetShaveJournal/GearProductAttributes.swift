import Foundation

enum GearProductField: String, CaseIterable, Identifiable, Sendable {
    case soapFormula, scentFamilies, ingredients, alcohol, bowlType, preShaveTexture, linkedSoap

    var id: Self { self }

    var label: String {
        switch self {
        case .soapFormula: L10n.t("荤 / 素", "Soap Formula")
        case .scentFamilies: L10n.t("香型大类", "Scent Families")
        case .ingredients: L10n.t("特色成分", "Key Ingredients")
        case .alcohol: L10n.t("酒精", "Alcohol")
        case .bowlType: L10n.t("材质 / 类型", "Material / Type")
        case .preShaveTexture: L10n.t("质地类型", "Texture")
        case .linkedSoap: L10n.t("关联同款剃须皂", "Link Matching Soap")
        }
    }

    private var choices: [(String, String)] {
        switch self {
        case .soapFormula: [("荤皂", "Animal-Based"), ("素皂", "Vegan")]
        case .scentFamilies: [
            ("理发店", "Barbershop"), ("美食调", "Gourmand"), ("东方调", "Amber / Oriental"),
            ("古龙", "Cologne"), ("馥奇调", "Fougère"), ("木质调", "Woody"), ("柑橘调", "Citrus"),
            ("皮革/烟草", "Leather / Tobacco"), ("水生/清新", "Aquatic / Fresh"),
            ("花香调", "Floral"), ("无香", "Unscented")
        ]
        case .alcohol: [("含酒精", "Contains Alcohol"), ("无酒精", "Alcohol-Free")]
        case .bowlType: [
            ("陶瓷", "Ceramic"), ("树脂", "Resin"), ("3D打印", "3D-Printed"), ("不锈钢", "Stainless Steel"),
            ("铝合金", "Aluminum Alloy"), ("黄铜", "Brass"), ("紫铜", "Copper"), ("木质", "Wood"), ("其他", "Other")
        ]
        case .preShaveTexture: [
            ("须前油", "Oil"), ("须前霜", "Cream"), ("须前凝胶", "Gel"), ("须前皂", "Soap"), ("其他", "Other")
        ]
        case .ingredients, .linkedSoap: []
        }
    }

    var options: [String] { choices.map(\.0) }

    func display(_ value: String) -> String {
        guard let choice = choices.first(where: { $0.0 == value }) else { return value }
        return L10n.t(choice.0, choice.1)
    }

    static func fields(for category: GearCategory) -> [Self] {
        switch category {
        case .soap: [.soapFormula, .scentFamilies, .ingredients]
        case .afterShave: [.alcohol, .scentFamilies, .linkedSoap]
        case .bowl: [.bowlType]
        case .preShave: [.preShaveTexture]
        default: []
        }
    }

    func normalized(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let unique = trimmed.filter { !$0.isEmpty && seen.insert($0).inserted }
        switch self {
        case .ingredients: return Array(unique.filter { $0.count <= 30 }.prefix(8))
        case .linkedSoap: return Array(unique.filter { $0.hasPrefix("剃须皂|") }.prefix(1))
        case .scentFamilies:
            let valid = unique.filter { options.contains($0) }
            return valid.contains("无香") ? ["无香"] : Array(valid.prefix(2))
        default: return Array(unique.filter { options.contains($0) }.prefix(1))
        }
    }

    static func ingredientList(_ text: String) -> [String] {
        GearProductField.ingredients.normalized(text.components(separatedBy: CharacterSet(charactersIn: "、，,；;\n")))
    }
}

typealias GearProductAttributes = [String: [String]]

extension GearOverride {
    mutating func inheritProductAttributes(from other: GearProductAttributes?) {
        if let other { productAttributes = (productAttributes ?? [:]).merging(other) { current, _ in current } }
    }
}

extension GearItem {
    func productValues(_ field: GearProductField) -> [String] {
        if let saved = productAttributes?[field.rawValue] { return saved }
        if category == .bowl, field == .bowlType, let material {
            return field.normalized([material])
        }
        return []
    }

    var linkedSoapKey: String? { productValues(.linkedSoap).first }
}

enum SoapBaseDisplay {
    static func shortName(_ original: String) -> String {
        switch GearKnowledgeBase.normalizeKey(original).replacingOccurrences(of: "-", with: "") {
        case "ck6", "ck6formula", "ultrapremiumformulack6", "ultrapremiumck6formula": "CK-6"
        default: original
        }
    }
}
