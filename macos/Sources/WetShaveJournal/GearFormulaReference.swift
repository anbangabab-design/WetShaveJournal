import Foundation

/// A base describes a recipe family, not a specific batch. Only offer common ingredients for review.
enum GearFormulaReference {
    private struct Recipe {
        let formula: String
        let ingredients: String
        let reference: String
    }

    private static let recipes: [String: Recipe] = [
        "laxo|velvet": Recipe(
            formula: "荤皂", ingredients: "鹅油、山茶花油、乳木果脂、蓖麻油、蚕丝蛋白",
            reference: "https://mall.iopenmall.tw/074841/index.php?action=product_detail&prod_no=P7484112427123"),
        "ethos|fbase": Recipe(
            formula: "荤皂", ingredients: "牛脂、鸭脂、野牛脂、乳木果脂、蓖麻油、绵羊奶",
            reference: "https://shaveindex.com/en/base/ethos-grooming-essentials/f-base"),
        "phoenixartisanaccoutrements|ck6": Recipe(
            formula: "素皂", ingredients: "霍霍巴油、古布阿苏脂、木鲁星果棕脂、巴库里脂",
            reference: "https://phoenixshaving.com/collections/ultra-premium-formula-ck-6/products/chocolate-bourbon-artisan-shaving-soap-ultra-premium-ck-6-formula-5-oz"),
        "houseofmammoth|tusk": Recipe(
            formula: "荤皂", ingredients: "鸭脂、牛脂、巴巴苏油、摩洛哥坚果油、木鲁星果棕脂、羊毛脂",
            reference: "https://houseofmammoth.com/pages/product-ingredients"),
        "declarationgrooming|milksteak": Recipe(
            formula: "荤皂", ingredients: "野牛脂、蓖麻油、芒果脂、牛油果油、乳木果脂、羊毛脂、酸奶、酪乳",
            reference: "https://www.declarationgrooming.com/products/unscented-shaving-soap-premium-bison-tallow-base-4oz"),
        "zingariman|sego": Recipe(
            formula: "荤皂", ingredients: "牛脂、山羊奶、乳木果脂、蓖麻油",
            reference: "https://www.zingariman.com/products/unscented-sego")
    ]

    static func suggestions(for target: GearMetadataTarget, alongside proposals: [GearMetadataProposal]) -> [GearMetadataProposal] {
        let item = target.item
        guard item.category == .soap, let base = GearMetadataField.trimmed(item.soapBase),
              !base.contains("+") else { return [] }
        let identifier = ReferenceProduct.maker(item.brand) + "|" + ReferenceProduct.key(SoapBaseDisplay.shortName(base))
        guard let recipe = recipes[identifier], let url = URL(string: recipe.reference),
              item.productValues(.soapFormula).allSatisfy({ $0 == recipe.formula }),
              !proposals.contains(where: { $0.field == .soapFormula && $0.value != recipe.formula }) else { return [] }
        let hint = L10n.t("同皂基参考，逐项核对包装后再选", "Base reference only. Check the package before selecting.")
        let source = GearMetadataSource(url: url, excerpt: "\(item.brand) · \(base) · \(recipe.ingredients)", contradicts: false)
        return [GearMetadataField.soapFormula, .ingredients].compactMap { field in
            guard target.fields.contains(field), !proposals.contains(where: { $0.field == field }) else { return nil }
            let value = field == .soapFormula ? recipe.formula : recipe.ingredients
            return GearMetadataProposal(item: item, field: field, value: value, original: value,
                                        sourceLinks: [source], versionHint: hint)
        }
    }
}
