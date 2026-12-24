import Foundation

/// One primary family, one optional traditional shaving style, and unmodified notes.
/// Keep the original scentFamilies storage key so old exports and undo snapshots remain readable.
enum ScentTaxonomy {
    struct Group: Identifiable {
        let id: String
        let english: String
        let choices: [(String, String)]
        var label: String { L10n.t(id, english) }
    }

    static let groups = [
        Group(id: "清新与草本", english: "Fresh & Herbal", choices: [
            ("柑橘调", "Citrus"), ("芳香草本调", "Aromatic / Herbal"), ("绿叶调", "Green"), ("水生调", "Aquatic")
        ]),
        Group(id: "花果与甜香", english: "Floral, Fruity & Sweet", choices: [
            ("花香调", "Floral"), ("果香调", "Fruity"), ("美食调", "Gourmand")
        ]),
        Group(id: "木质与暖香", english: "Woods & Warm Scents", choices: [
            ("木质调", "Woody"), ("辛香调", "Spicy"), ("琥珀调", "Amber"), ("皮革调", "Leather"), ("烟草调", "Tobacco")
        ]),
        Group(id: "经典香调", english: "Classic Families", choices: [
            ("馥奇调", "Fougère"), ("西普调", "Chypre")
        ])
    ]
    static let families = groups.flatMap(\.choices) + [("无香", "Unscented")]
    static let styles = [("理发店", "Barbershop"), ("月桂朗姆", "Bay Rum"), ("古龙", "Cologne")]

    static func style(_ raw: String) -> String? {
        switch ReferenceProduct.key(raw) {
        case "barbershop", "barbershopstyle", "理发店", "理发店风格": "理发店"
        case "bayrum", "月桂朗姆": "月桂朗姆"
        case "cologne", "colognestyle", "古龙", "古龙风格": "古龙"
        default: nil
        }
    }

    /// A mixed category is not itself evidence for either scent. Use one explicit, unambiguous note.
    static func leatherOrTobacco(_ notes: String?) -> String? {
        guard let notes = notes?.lowercased() else { return nil }
        let leather = ["皮革", "麂皮", "leather", "suede"].contains(where: notes.contains)
        let tobacco = ["烟草", "烟叶", "雪茄", "烟斗", "tobacco", "cigar"].contains(where: notes.contains)
        guard leather != tobacco else { return nil }
        return leather ? "皮革调" : "烟草调"
    }

    static func primary(_ values: [String], notes: String? = nil) -> String? {
        if values.contains("无香") { return "无香" }
        for value in values {
            switch value {
            case "东方调": return "琥珀调"
            case "水生/清新":
                let evidence = notes?.lowercased() ?? ""
                if ["海洋", "海水", "水生", "海风", "marine", "aquatic", "ocean"].contains(where: evidence.contains) {
                    return "水生调"
                }
            case "皮革/烟草":
                if let label = leatherOrTobacco(notes) { return label }
            default:
                if families.contains(where: { $0.0 == value }) { return value }
            }
        }
        return nil
    }

    /// Adapt legacy records for display and editing without rewriting the database on launch.
    static func current(_ raw: GearProductAttributes?, notes: String?) -> GearProductAttributes? {
        guard var result = raw, let old = result["scentFamilies"], !old.isEmpty else { return raw }
        let primary = primary(old, notes: notes)
        result["scentFamilies"] = primary.map { [$0] }
        if primary == "无香" {
            if result["shavingStyle"] != [] { result.removeValue(forKey: "shavingStyle") }
        } else if result["shavingStyle"] == nil, let style = old.compactMap(Self.style).first {
            result["shavingStyle"] = [style]
        }
        return result
    }
}

extension GearMetadataTarget {
    var nameStyleProposal: GearMetadataProposal? {
        guard fields.contains(.shavingStyle), let style = ScentTaxonomy.style(item.model), style != "古龙" else { return nil }
        return GearMetadataProposal(item: item, field: .shavingStyle, value: style,
                                    original: L10n.t("来自品名 \(item.model)", "From name · \(item.model)"))
    }
}
