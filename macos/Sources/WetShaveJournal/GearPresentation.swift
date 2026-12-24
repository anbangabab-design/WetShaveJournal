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
            ("木质调", ["雪松", "檀香", "松木", "乌木", "沉香", "桧木", "香根草", "玫瑰木", "cedar", "sandalwood", "vetiver", "rosewood"]),
            ("柑橘调", ["佛手柑", "柠檬", "橘", "青柠", "葡萄柚", "血橙", "甜橙", "bergamot", "lemon", "grapefruit"]),
            ("芳香草本调", ["薰衣草", "薄荷", "迷迭香", "鼠尾草", "柠檬草", "lavender", "rosemary", "lemongrass"]),
            ("花香调", ["玫瑰", "茉莉", "鸢尾", "橙花", "铃兰", "牡丹", "rose", "jasmine"]),
            ("皮革调", ["皮革", "麂皮", "leather", "suede"]),
            ("烟草调", ["烟草", "烟叶", "雪茄", "tobacco", "cigar"]),
            ("美食调", ["巧克力", "焦糖", "饼干", "咖啡", "蛋糕", "chocolate", "caramel", "coffee"]),
            ("辛香调", ["肉桂", "生姜", "肉豆蔻", "胡椒", "丁香", "cinnamon", "ginger", "nutmeg"]),
            ("水生调", ["海洋", "海水", "海风", "marine", "aquatic"]),
            ("果香调", ["苹果", "蜜桃", "菠萝", "覆盆子", "草莓", "peach", "pineapple"]),
            ("琥珀调", ["琥珀", "安息香", "劳丹脂", "amber", "benzoin"]),
            ("绿叶调", ["绿叶", "青草", "紫罗兰叶", "green leaves", "cut grass"]),
        ]
        let terms = Set(notes.lowercased().components(separatedBy: CharacterSet(charactersIn: "、，,；;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        var scores: [String: Int] = [:]
        for term in terms {
            // Count a term once, preferring 柠檬草 over 柠檬 and rosewood over rose.
            let matches = groups.compactMap { label, words -> (String, Int)? in
                guard let length = words.filter(term.contains).map(\.count).max() else { return nil }
                return (label, length)
            }
            if let winner = matches.max(by: { $0.1 < $1.1 }), matches.filter({ $0.1 == winner.1 }).count == 1 {
                scores[winner.0, default: 0] += 1
            }
        }
        guard let best = scores.max(by: { $0.1 < $1.1 }), best.1 >= min(terms.count, 2),
            scores.filter({ $0.1 == best.1 }).count == 1
        else { return nil }
        return best.0
    }
}
