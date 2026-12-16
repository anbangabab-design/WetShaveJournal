import Foundation

/// Presentation only. Never use these labels as storage keys or rewrite imported text.
extension GearCatalogSnapshot {
    func modelLabel(for item: GearItem) -> String {
        let model = item.model
        let key = GearKnowledgeBase.normalizeKey(item.canonicalDisplayName)
        guard let group = itemsByDisplayName[item.category]?[key], group.count > 1 else { return model }
        let siblings = group.filter { $0.id != item.id }
        let candidates: [KeyPath<GearItem, String?>]
        switch item.category {
        case .razor: candidates = [\.material, \.plateType?.rawValue, \.gapOrSpec]
        case .brush: candidates = [\.knotSize, \.handleBrand, \.knotShape?.rawValue, \.brushMaterial?.rawValue]
        case .soap, .afterShave: candidates = [\.soapBase]
        default: candidates = []
        }
        var differences = candidates.compactMap { path -> String? in
            guard let value = item[keyPath: path], !value.isEmpty,
                siblings.contains(where: { $0[keyPath: path] != value })
            else { return nil }
            return value
        }
        if item.isSample && siblings.contains(where: { !$0.isSample }) {
            differences.append(L10n.t("小样", "Sample"))
        }
        return ([model] + differences).joined(separator: " · ")
    }
}

enum ScentEstimate {
    /// A conservative display hint, never a product attribute or an input to future lookups.
    static func family(notes: String) -> String? {
        let groups = [
            ("木质调", ["雪松", "檀香", "松木", "乌木", "沉香"]),
            ("柑橘调", ["佛手柑", "香柠檬", "柠檬", "橘", "青柠", "葡萄柚", "血橙"]),
            ("花香调", ["玫瑰", "茉莉", "鸢尾", "橙花", "铃兰", "牡丹"]),
            ("皮革/烟草", ["皮革", "烟草", "烟叶", "雪茄"]),
            ("美食调", ["巧克力", "焦糖", "饼干", "咖啡", "蛋糕"]),
        ]
        let terms = notes.components(separatedBy: CharacterSet(charactersIn: "、，,；;"))
        let scores = groups.map { label, keywords in
            (label, terms.filter { term in keywords.contains(where: { term.contains($0) }) }.count)
        }
        guard let best = scores.max(by: { $0.1 < $1.1 }), best.1 > 0,
            scores.filter({ $0.1 == best.1 }).count == 1
        else { return nil }
        return best.0
    }
}
