import Foundation

/// Only public product URLs are requested. Never build a request from a raw journal name.
enum GearReferenceCatalog: String, CaseIterable, Sendable {
    case wsdb = "WSDB"
    case shaveIndex = "ShaveIndex"

    var sitemap: URL {
        switch self {
        case .wsdb: URL(string: "https://wetshavingdatabase.com/sitemap.xml")!
        case .shaveIndex: URL(string: "https://shaveindex.com/sitemap-produkte.xml")!
        }
    }

    private var productPath: String {
        switch self {
        case .wsdb: #"<loc>\s*https://(?:wsdb\.pages\.dev|(?:www\.)?wetshavingdatabase\.com)/software/([a-z0-9-]+)/?\s*</loc>"#
        case .shaveIndex: #"<loc>\s*https://shaveindex\.com/en/product/([a-z0-9-]+/[a-z0-9-]+)/?\s*</loc>"#
        }
    }

    /// WSDB puts the maker in the slug. ShaveIndex groups products in separate maker directories.
    struct Index: Sendable {
        var wsdb: [String: [URL]] = [:]
        var byMaker: [String: [String]] = [:]

        func links(for item: GearItem) -> [URL] {
            let maker = ReferenceProduct.maker(item.brand)
            let model = ReferenceProduct.model(item.model, category: item.category)
            guard !maker.isEmpty, model.count >= 2 else { return [] }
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
                    types.flatMap { wsdb[brand + model + $0] ?? [] }
                }
            }
            let candidates = (byMaker[maker] ?? []).filter { path in
                let slug = String(path.split(separator: "/").last ?? "")
                let key = slug.replacingOccurrences(of: "-", with: "")
                guard key.contains(model), !key.contains("bundle"), !key.contains("giftset") else { return false }
                let pre = key.contains("preshave") || key.contains("preandpostshave")
                let post = key.contains("aftershave") || key.contains("splash") || key.contains("balm")
                switch item.category {
                case .soap: return !pre && !post && (key.contains("soap") || key.contains("cream"))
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
        default: return key(brand)
        }
    }

    static func model(_ text: String, category: GearCategory) -> String {
        let suffix: String
        switch category {
        case .preShave: suffix = #"\s+pre[- ]?shave (oil|cream|gel|soap)$"#
        case .soap: suffix = #"\s+(shave|shaving) (cream|soap)$"#
        case .afterShave: suffix = #"\s+after[- ]?shave( splash| lotion| balm)?$"#
        default: return key(text)
        }
        return key(text.replacingOccurrences(of: suffix, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    func matches(_ item: GearItem) -> Bool {
        guard Self.maker(brand) == Self.maker(item.brand) else { return false }
        let type = Self.key(category)
        let detail = Self.key(item.name + " " + item.model)
        switch item.category {
        case .soap:
            guard ["soap", "cream", "shavingsoap", "shavingcream", "shavesoap", "shavestick"].contains(type),
                  !Self.key(name).contains("preshave") else { return false }
        case .preShave:
            guard type.hasPrefix("preshave") || Self.key(name).contains("preshave")
                || Self.key(name).contains("preandpostshave") else { return false }
        case .afterShave:
            guard ["aftershave", "aftershavesplash", "aftershavebalm", "aftershavelotion", "balm"].contains(type)
                else { return false }
            let balm = type.contains("balm") || Self.key(name).contains("balm")
            if (detail.contains("balm") && !balm) || (detail.contains("splash") && balm) { return false }
        default: return false
        }
        let model = Self.model(item.model, category: item.category)
        guard model.count >= 2 else { return false }
        let title = Self.model(name, category: item.category)
        return title == Self.key(brand) + model || title == model || Self.key(properties["scent"] ?? "") == model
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
            guard product["@type"] as? String == "Product" || product["additionalType"] as? String == "https://schema.org/Product",
                  let name = product["name"] as? String, let type = product["category"] as? String,
                  let brand = (product["brand"] as? [String: Any])?["name"] as? String else { continue }
            self.url = url
            self.brand = brand
            self.name = name
            self.category = type
            var fields = [String: String]()
            for entry in product["additionalProperty"] as? [[String: Any]] ?? [] {
                if let field = entry["name"] as? String, let value = entry["value"] as? String,
                   let text = GearMetadataField.trimmed(value), text.count <= 4096 {
                    fields[field.lowercased()] = text.replacingOccurrences(of: "&#39;", with: "'")
                        .replacingOccurrences(of: "&amp;", with: "&")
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
