import Foundation

struct GearMetadataResponse: Decodable {
    let items: [Item]

    struct Item: Decodable {
        let id: Int
        let name: String
        let suggestions: [Suggestion]

        func proposals(for target: GearMetadataTarget, fields: Set<String>, completion: AIChatCompletionResult)
            -> [GearMetadataProposal]
        {
            guard completion.webSearchEvidence == .verifiedWithSources else { return [] }
            let grouped = Dictionary(grouping: suggestions, by: \.field)
            let ambiguousBase = (grouped["soapBase"]?.count ?? 0) > 1
            return GearMetadataField.allCases.flatMap { field -> [GearMetadataProposal] in
                guard fields.contains(field.rawValue), let entries = grouped[field.rawValue],
                    entries.count == 1 || field == .soapBase
                else { return [] }
                var seen = Set<String>()
                return entries.compactMap { suggestion in
                    guard
                        var proposal = suggestion.proposal(for: target.item, field: field, completion: completion),
                        seen.insert(proposal.value).inserted
                    else { return nil }
                    if field == .soapFormula, proposal.value == SoapFatRule.withoutFat {
                        guard SoapFatRule.firstFat(in: target.item.productValues(.ingredients)) == nil else { return nil }
                        // Complete INCI evidence needs review because an excerpt may be shortened.
                        if !SoapFatRule.fatFreeClaim(proposal.original) { proposal.highConfidence = false }
                    }
                    if field == .alcohol || field == .afterShaveType {
                        let known = target.item.productValues(.afterShaveType).first
                            ?? ReferenceProduct.afterShaveForm(target.item.name + " " + target.item.model)
                        let forms = Set(proposal.sourceLinks.filter { !$0.contradicts }.compactMap {
                            ReferenceProduct.afterShaveForm($0.url.lastPathComponent + " " + $0.excerpt)
                        })
                        guard forms.count <= 1, let form = forms.first ?? known,
                              known == nil || known == form else { return nil }
                        if field == .afterShaveType {
                            guard proposal.value == form, !forms.isEmpty else { return nil }
                        } else {
                            // A reference to a different or unspecified version cannot establish ethanol content.
                            guard !forms.isEmpty, (grouped["afterShaveType"]?.count ?? 0) <= 1 else { return nil }
                            if let proposed = grouped["afterShaveType"]?.first?.terms.first?.value, form != proposed { return nil }
                            if known == nil { proposal.highConfidence = false }
                        }
                    }
                    if ambiguousBase || suggestion.versionHint != nil {
                        proposal.highConfidence = false
                        if field == .soapBase {
                            proposal.versionHint =
                                suggestion.versionHint.map { String($0.prefix(120)) }
                                ?? L10n.t("请核对包装版本", "Check packaging version")
                        }
                    }
                    return proposal
                }
            }
        }
    }

    struct Suggestion: Decodable {
        let field: String
        let terms: [Term]
        let sources: [Evidence]
        let versionHint: String?

        func proposal(for item: GearItem, field: GearMetadataField, completion: AIChatCompletionResult)
            -> GearMetadataProposal?
        {
            if (field == .scentFamilies || field == .shavingStyle) && terms.count != 1 { return nil }
            let citations = sources.prefix(8).compactMap { evidence -> GearMetadataSource? in
                guard let url = AIChatCompletionResult.citationURL(evidence.url),
                    completion.citationURLs.contains(url), !url.path.split(separator: "/").isEmpty,
                    let excerpt = GearMetadataField.trimmed(evidence.excerpt), excerpt.count <= 650
                else { return nil }
                return GearMetadataSource(url: url, excerpt: excerpt, contradicts: !evidence.supports)
            }
            let supporting = citations.filter { !$0.contradicts }
            guard !supporting.isEmpty else { return nil }

            var seen: Set<String> = []
            var accepted: [Term] = []
            var unsupported: [String] = []
            for term in terms.prefix(24) {
                guard let original = GearMetadataField.trimmed(term.original),
                    let value = GearMetadataField.trimmed(term.value), seen.insert(value).inserted,
                    Self.isValid(value, original: original, for: field)
                else { continue }
                if supporting.contains(where: { Self.contains(original, in: $0.excerpt) }) {
                    accepted.append(Term(original: original, value: value))
                } else {
                    unsupported.append(value)
                }
            }
            if let productField = field.productField {
                let values = productField.normalized(accepted.map(\.value))
                accepted = accepted.filter { values.contains($0.value) }
            }
            guard !accepted.isEmpty, field != .soapBase || accepted.count == 1 else { return nil }

            func publisher(_ source: GearMetadataSource) -> String? {
                let host = source.url.host?.lowercased()
                if host == "vertexaisearch.cloud.google.com" {
                    return completion.citationHosts[source.url].flatMap(Self.publisher)
                }
                return host.flatMap(Self.publisher)
            }

            let completeSupport = supporting.filter { source in
                accepted.allSatisfy { Self.contains($0.original, in: source.excerpt) }
            }
            let hasConflict = citations.contains(where: \.contradicts)
            // Model-generated excerpts alone cannot establish the product identity.
            let model = item.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasProductPage = model.count >= 3 && completeSupport.contains { source in
                let slug = source.url.lastPathComponent.removingPercentEncoding ?? source.url.lastPathComponent
                return publisher(source).map { Self.isPrimary($0, for: item.brand) } == true
                    && Self.contains(model, in: slug) && Self.contains(model, in: source.excerpt)
            }
            var seenURLs: Set<URL> = []
            let sourceLinks = citations.sorted {
                let lhs = publisher($0).map { Self.isPrimary($0, for: item.brand) } ?? false
                let rhs = publisher($1).map { Self.isPrimary($0, for: item.brand) } ?? false
                if $0.contradicts != $1.contradicts { return !$0.contradicts }
                if lhs != rhs { return lhs }
                return $0.url.absoluteString < $1.url.absoluteString
            }.filter { seenURLs.insert($0.url).inserted }
            return GearMetadataProposal(
                item: item, field: field, value: accepted.map(\.value).joined(separator: "、"),
                original: accepted.map(\.original).joined(separator: " · "),
                unsupportedTerms: unsupported, sourceLinks: sourceLinks,
                highConfidence: citations.count == sources.count && accepted.count == terms.count && !hasConflict
                    && hasProductPage
            )
        }

        private static func isValid(_ value: String, original: String, for field: GearMetadataField) -> Bool {
            switch field {
            case .soapBase: value == original && value.count <= 160 && !value.contains(where: \.isNewline)
            case .shavingStyle: ScentTaxonomy.style(original) == value
            case .scentFamilies: ReferenceProduct.primaryFamily(original) == value
            case .soapFormula:
                value == SoapFatRule.withFat ? SoapFatRule.fatName(original) != nil
                    : value == SoapFatRule.withoutFat && SoapFatRule.classify(original) == SoapFatRule.withoutFat
            case .alcohol:
                value == "含酒精" ? ReferenceProduct.isEthanol(original)
                    : value == "无酒精" && ["alcoholfree", "noalcohol", "withoutalcohol", "ethanolfree",
                                           "无酒精", "不含酒精", "不含乙醇"].contains(ReferenceProduct.key(original))
            case .scentNotes, .ingredients:
                value.count <= 30 && value.range(of: #"\p{Han}"#, options: .regularExpression) != nil
                    && value.range(of: #"[、，,；;|\r\n]"#, options: .regularExpression) == nil
            default: field.productField?.options.contains(value) == true
            }
        }

        fileprivate static func contains(_ term: String, in excerpt: String) -> Bool {
            func words(_ text: String) -> String {
                text.folding(
                    options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")
                )
                .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            }
            let term = words(term)
            let excerpt = words(excerpt)
            guard !term.isEmpty else { return false }
            if term.range(of: #"\p{Han}"#, options: .regularExpression) != nil { return excerpt.contains(term) }
            return " \(excerpt) ".contains(" \(term) ")
        }

        private static func publisher(_ host: String) -> String? {
            let labels = host.split(separator: ".")
            guard labels.count >= 2 else { return nil }
            let suffix = labels.suffix(2).joined(separator: ".")
            let multiPartSuffixes = ["co.uk", "org.uk", "com.au", "co.nz", "co.jp", "com.br", "com.cn"]
            return multiPartSuffixes.contains(suffix) ? labels.suffix(3).joined(separator: ".") : suffix
        }

        private static func isPrimary(_ domain: String, for brand: String) -> Bool {
            let priority = [
                "wetshavingdatabase.com", "shaveindex.com", "maggardrazors.com", "therazorcompany.com",
                "razorbladesclub.com", "westcoastshaving.com", "topofthechain.ca", "slickboys.co.uk",
            ]
            if priority.contains(domain) { return true }
            if ["reddit.com", "redd.it", "damnfineshave.com"].contains(domain) { return false }

            let makerName = brand.replacingOccurrences(
                of: #"(?i)\b(?:company|co|inc|ltd)\.?\s*$"#, with: "", options: .regularExpression
            )
            let normalizedBrand = GearKnowledgeBase.normalizeKey(makerName)
            let domainLabel = GearKnowledgeBase.normalizeKey(String(domain.prefix { $0 != "." }))
            return normalizedBrand.count >= 3 && domainLabel == normalizedBrand
        }
    }

    struct Term: Decodable {
        let original: String
        let value: String
    }

    struct Evidence: Decodable {
        let url: String
        let excerpt: String
        let supports: Bool
    }
}

extension GearMetadataProposal {
    var canAutoApply: Bool {
        guard highConfidence, versionHint == nil, unsupportedTerms.isEmpty,
            !sourceLinks.contains(where: \.contradicts)
        else { return false }
        if matchingSoapKey != nil { return true }
        let model = item.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.count >= 3 else { return false }
        return sourceLinks.contains { link in
            let slug = link.url.lastPathComponent.removingPercentEncoding ?? link.url.lastPathComponent
            return [slug, link.excerpt].contains { GearMetadataResponse.Suggestion.contains(model, in: $0) }
        }
    }
}
