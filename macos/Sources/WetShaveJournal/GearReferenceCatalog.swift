import Foundation

/// Only public product URLs are requested. Never build a request from a raw journal name.
enum GearReferenceCatalog: String, CaseIterable, Sendable {
    case wsdb = "WSDB"
    case shaveIndex = "ShaveIndex"
    case scents = "ShaveIndex · Scents"

    var sitemap: URL {
        switch self {
        case .wsdb: URL(string: "https://wetshavingdatabase.com/sitemap.xml")!
        case .shaveIndex: URL(string: "https://shaveindex.com/sitemap-produkte.xml")!
        case .scents: URL(string: "https://shaveindex.com/sitemap-duefte.xml")!
        }
    }

    private var productPath: String {
        switch self {
        case .wsdb: #"<loc>\s*https://(?:wsdb\.pages\.dev|(?:www\.)?wetshavingdatabase\.com)/software/([a-z0-9-]+)/?\s*</loc>"#
        case .shaveIndex: #"<loc>\s*https://shaveindex\.com/en/product/([a-z0-9-]+/[a-z0-9-]+)/?\s*</loc>"#
        case .scents: #"<loc>\s*https://shaveindex\.com/en/scent/([a-z0-9-]+/[a-z0-9-]+)/?\s*</loc>"#
        }
    }

    /// WSDB puts the maker in the slug. ShaveIndex groups products in separate maker directories.
    struct Index: Sendable {
        var wsdb: [String: [URL]] = [:]
        var byMaker: [String: [String]] = [:]
        var scents: [String: [URL]] = [:]

        func links(for item: GearItem) -> [URL] {
            let maker = ReferenceProduct.maker(item.brand)
            let models = ReferenceProduct.models(for: item)
            guard !maker.isEmpty, !models.isEmpty else { return [] }
            if !scents.isEmpty {
                guard item.category.supportsSample else { return [] }
                let urls = models.flatMap { scents[maker + "/" + $0] ?? [] }
                return urls.count == 1 ? urls : []
            }
            let types: [String]
            switch item.category {
            case .soap: types = ["soap", "cream"]
            case .preShave: types = ["preshave"]
            case .afterShave: types = ["aftershave", "balm"]
            default: return []
            }
            if !wsdb.isEmpty {
                let keys = Set([ReferenceProduct.key(item.brand), maker])
                return keys.sorted().flatMap { brand in
                    models.sorted().flatMap { model in
                        types.flatMap { wsdb[brand + model + $0] ?? [] }
                    }
                }
            }
            let candidates = (byMaker[maker] ?? []).filter { path in
                let slug = String(path.split(separator: "/").last ?? "")
                let key = slug.replacingOccurrences(of: "-", with: "")
                // A partial match like "II" inside "III" must not consume the candidate limit.
                guard models.contains(where: { model in
                    guard let range = key.range(of: model) else { return false }
                    if model.last?.isNumber == true { return key[range.upperBound...].first?.isNumber != true }
                    if model.hasSuffix("ii") { return !key[range.upperBound...].hasPrefix("i") }
                    return true
                }), !key.contains("bundle"), !key.contains("giftset"),
                      !slug.contains("-starter-kit-"), !slug.hasSuffix("-set") else { return false }
                let pre = key.contains("preshave") || key.contains("preandpostshave")
                let post = ["aftershave", "splash", "balm", "rasierwasser", "lotiondubarbier"].contains(where: key.contains)
                let soap = ["soap", "cream", "rasierseife", "rasiercreme", "savondubarbier",
                            "savonaraser", "saponedabarba", "cremadabarba"].contains(where: key.contains)
                switch item.category {
                case .soap: return !pre && !post && soap
                case .preShave: return pre
                case .afterShave: return !pre && post
                default: return false
                }
            }
            // Broad names must not turn a single lookup into a crawl or pick an arbitrary version.
            guard candidates.count <= 4 else { return [] }
            return candidates.compactMap { URL(string: "https://shaveindex.com/en/product/" + $0) }
        }
    }

    func index(_ data: Data) throws -> Index {
        guard let xml = String(data: data, encoding: .utf8), xml.contains("</urlset>") else {
            throw URLError(.cannotParseResponse)
        }
        var result = Index()
        let regex = try NSRegularExpression(pattern: productPath)
        let text = xml as NSString
        var seen = Set<String>()
        for match in regex.matches(in: xml, range: NSRange(location: 0, length: text.length)) {
            let slug = text.substring(with: match.range(at: 1))
            guard slug.utf8.count < 320, seen.insert(slug).inserted else { continue }
            switch self {
            case .wsdb:
                if let url = URL(string: "https://wetshavingdatabase.com/software/" + slug + "/") {
                    result.wsdb[slug.replacingOccurrences(of: "-", with: ""), default: []].append(url)
                }
            case .shaveIndex:
                let maker = String(slug.prefix { $0 != "/" })
                result.byMaker[ReferenceProduct.maker(maker), default: []].append(slug)
            case .scents:
                let maker = ReferenceProduct.maker(String(slug.prefix { $0 != "/" }))
                let scent = ReferenceProduct.key(String(slug.split(separator: "/").last ?? ""))
                if let url = URL(string: "https://shaveindex.com/en/scent/" + slug) {
                    result.scents[maker + "/" + scent, default: []].append(url)
                }
            }
        }
        guard !seen.isEmpty else { throw URLError(.cannotParseResponse) }
        return result
    }
}

/// Both sites expose schema.org product data. Do not infer attributes from ads, reviews or related items.
struct ReferenceProduct: Sendable {
    let url: URL
    let brand: String
    let name: String
    let category: String
    let properties: [String: String]

    static func key(_ input: String) -> String {
        input.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: "and")
            .filter { $0.isLetter || $0.isNumber }
    }

    static func maker(_ brand: String) -> String {
        switch key(brand) {
        case "simpson": return "simpsons"
        case "ethosgroomingessentials": return "ethos"
        case "cellamilano": return "cella"
        case "elysiansoapshop", "elysiansoapworks": return "elysian"
        case "terryssoap": return "hwayeonsoapco"
        case "phoenixshaving", "paa": return "phoenixartisanaccoutrements"
        case "martindecandre", "mdc": return "martindecandre"
        case "sv1945": return "saponificiovaresino"
        case "stirlingsoapcompany": return "stirlingsoapco"
        default: return key(brand)
        }
    }

    /// Only expand verified synonyms within one maker. Never discard edition numbers or colors.
    static func models(for item: GearItem) -> Set<String> {
        let model = model(item.model, category: item.category)
        guard model.count >= 2 else { return [] }
        switch (maker(item.brand), model) {
        case ("martindecandre", "nature"), ("martindecandre", "naturel"):
            return ["nature", "naturel"]
        case ("saponificiovaresino", "felcearomatica"), ("saponificiovaresino", "aromaticfern"):
            return ["felcearomatica", "aromaticfern"]
        case ("razorock", "thedeadsea"), ("razorock", "deadsea"):
            return ["thedeadsea", "deadsea"]
        case ("proraso", "redsandalwood"):
            return ["redsandalwood", "sandalwood"]
        case ("phoenixartisanaccoutrements", _) where model.hasPrefix("doppelganger"):
            return [model, model.replacingOccurrences(of: "doppelganger", with: "doppelgaenger")]
        case ("hags", _) where model.hasPrefix("returnofthemeanone") && !model.hasSuffix("christmasspecialedition"):
            return [model, model + "christmasspecialedition"]
        default: return [model]
        }
    }

    static func model(_ text: String, category: GearCategory) -> String {
        let suffix: String
        switch category {
        case .preShave: suffix = #"\s+pre[- ]?shave (oil|cream|gel|soap)$"#
        case .soap: suffix = #"\s+(shave|shaving) (cream|soap)$"#
        case .afterShave: suffix = #"\s+after[- ]?shave( splash| lotion| balm| gel| wax)?$"#
        default: return key(text)
        }
        return key(text.replacingOccurrences(of: suffix, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    func matches(_ item: GearItem) -> Bool {
        guard Self.maker(brand) == Self.maker(item.brand) else { return false }
        if category == "Scent" {
            return item.category.supportsSample && Self.models(for: item).contains(Self.key(name))
        }
        let type = Self.key(category)
        switch item.category {
        case .soap:
            guard ["soap", "cream", "shavingsoap", "shavingcream", "shavesoap", "shavestick"].contains(type),
                  !Self.key(name).contains("preshave") else { return false }
        case .preShave:
            guard type.hasPrefix("preshave") || Self.key(name).contains("preshave")
                || Self.key(name).contains("preandpostshave") else { return false }
        case .afterShave:
            guard ["aftershave", "aftershavesplash", "aftershavebalm", "aftershavelotion", "aftershavegel",
                   "aftershavewax", "balm"].contains(type)
                else { return false }
            if let saved = item.productValues(.afterShaveType).first ?? Self.afterShaveForm(item.name + " " + item.model),
               let form = afterShaveForm, saved != form { return false }
        default: return false
        }
        let models = Self.models(for: item)
        var unversioned = name
        if let base = properties["base"], let open = name.lastIndex(of: "("), name.last == ")" {
            let label = String(name[name.index(after: open)..<name.index(before: name.endIndex)])
            if Self.baseKey(base) == Self.baseKey(label) || base.hasPrefix(label + " (") {
                unversioned = String(name[..<open]).trimmingCharacters(in: .whitespaces)
            }
        }
        let title = Self.model(unversioned, category: item.category)
        if let scent = properties["scent"], !models.contains(Self.key(scent)) {
            return false
        }
        guard unversioned == name || properties["scent"] != nil else { return false }
        return models.contains(title) || models.contains { title == Self.key(brand) + $0 }
    }

    private static func decoded(_ text: String) -> String {
        text.replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    init(data: Data, url: URL) throws {
        guard let html = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        let scripts = try NSRegularExpression(
            pattern: #"<script\b[^>]*\btype\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators])
        for match in scripts.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html),
                  let root = try? JSONSerialization.jsonObject(with: Data(html[range].utf8)) as? [String: Any]
            else { continue }
            let product = root["mainEntity"] as? [String: Any] ?? root
            guard let name = product["name"] as? String, let type = product["category"] as? String,
                  let brand = (product["brand"] as? [String: Any])?["name"] as? String else { continue }
            if type == "Scent" {
                guard url.host == "shaveindex.com", url.path.hasPrefix("/en/scent/"),
                      product["url"] as? String == url.absoluteString else { continue }
            } else {
                guard product["@type"] as? String == "Product" || product["additionalType"] as? String == "https://schema.org/Product",
                      !url.path.hasPrefix("/en/scent/") else { continue }
            }
            self.url = url
            self.brand = Self.decoded(brand)
            self.name = Self.decoded(name)
            self.category = type
            var fields = [String: String]()
            for entry in product["additionalProperty"] as? [[String: Any]] ?? [] {
                if let field = entry["name"] as? String, let value = entry["value"] as? String,
                   let text = GearMetadataField.trimmed(value), text.count <= 4096 {
                    fields[field.lowercased()] = Self.decoded(text)
                }
            }
            if url.host == "wetshavingdatabase.com",
               let range = html.range(of: #"(?is)<div\s+class="ing-body">\s*<p[^>]*>[^<]+"#, options: .regularExpression) {
                fields["ingredient list"] = html[range].split(separator: ">").last.map(String.init)
            }
            self.properties = fields
            return
        }
        throw URLError(.cannotParseResponse)
    }
}
