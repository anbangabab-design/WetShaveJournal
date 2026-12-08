import Foundation

enum GearMetadataField: String, CaseIterable, Identifiable, Hashable, Sendable {
    case soapBase
    case scentNotes

    var id: Self { self }

    var label: String {
        switch self {
        case .soapBase: L10n.t("皂基", "Soap Base")
        case .scentNotes: L10n.t("香调", "Scent Notes")
        }
    }

    func isAvailable(for category: GearCategory) -> Bool {
        switch self {
        case .soapBase: category == .soap
        case .scentNotes: category == .soap || category == .afterShave
        }
    }

    func isMissing(in rule: GearOverride) -> Bool {
        switch self {
        case .soapBase: Self.trimmed(rule.soapBase) == nil && rule.soapBaseCleared != true
        case .scentNotes: Self.trimmed(rule.scentNotes) == nil && rule.scentNotesCleared != true
        }
    }

    func fill(_ value: String, in rule: inout GearOverride) {
        switch self {
        case .soapBase: rule.soapBase = value
        case .scentNotes: rule.scentNotes = value
        }
    }

    static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

struct GearMetadataTarget: Sendable {
    let item: GearItem
    let fields: Set<GearMetadataField>

    init?(item: GearItem, in database: JournalDatabase, requesting fields: Set<GearMetadataField>) {
        let existingRules = Self.keys(for: item).compactMap { database.overrides[$0] }
        let aggregate = GearOverride.from(item: item)
        let eligible = fields.filter { field in
            field.isAvailable(for: item.category) && field.isMissing(in: aggregate)
                && existingRules.allSatisfy { field.isMissing(in: $0) }
        }
        guard !eligible.isEmpty else { return nil }
        self.item = item
        self.fields = eligible
    }

    static func keys(for item: GearItem) -> [String] {
        item.rawKeys.isEmpty ? [item.canonicalKey] : item.rawKeys.sorted()
    }
}

struct GearMetadataProposal: Identifiable, Sendable {
    let item: GearItem
    let field: GearMetadataField
    let value: String
    let original: String
    let excerpt: String?
    let sourceURL: URL?
    let unsupportedTerms: [String]

    var id: String { "\(item.category.rawValue)|\(item.id)|\(field.rawValue)" }
    var hasCitation: Bool { sourceURL != nil }
}

struct GearMetadataReview: Sendable {
    var proposals: [GearMetadataProposal] = []
    var failedProducts: [String] = []
    var unavailableFields = 0
    var unusedFields = 0
    var searchWasUnavailable = false
    var stopReason: String?
}

extension WebGearRecognizer {
    func supplementGearMetadata(
        targets: [GearMetadataTarget], config: AIConfig,
        progress: @Sendable (Int) async -> Void
    ) async throws -> GearMetadataReview {
        guard config.isReady else { throw AIClientError.apiNotEnabled }
        var review = GearMetadataReview()
        for start in stride(from: 0, to: targets.count, by: 4) {
            try Task.checkCancellation()
            let chunk = Array(targets[start..<min(start + 4, targets.count)])
            let requests = chunk.enumerated().map { index, target in
                GearMetadataRequest(
                    id: index, category: target.item.category.rawValue, brand: target.item.brand,
                    model: target.item.model, name: target.item.name, isSample: target.item.isSample,
                    fields: target.fields.map(\.rawValue).sorted()
                )
            }
            let payload = String(decoding: try JSONEncoder().encode(requests), as: UTF8.self)
            do {
                let result = try await chatCompletion(system: Self.metadataPrompt, user: payload, config: config,
                                                      useWebSearch: true, temperature: 0.1)
                if result.webSearchEvidence == .notRequested || result.webSearchEvidence == .downgradedToPlain {
                    review.searchWasUnavailable = true
                    review.unavailableFields += chunk.reduce(0) { $0 + $1.fields.count }
                } else {
                    let json = AIClient.extractJSONObjectString(from: result.content)
                    let response = try JSONDecoder().decode(GearMetadataResponse.self, from: Data(json.utf8))
                    let byID = Dictionary(grouping: response.items, by: \.id)
                    for (id, target) in chunk.enumerated() {
                        guard let matching = byID[id], matching.count == 1,
                              let entry = matching.first, entry.name.compare(target.item.name, options: .caseInsensitive) == .orderedSame
                        else {
                            review.unusedFields += target.fields.count
                            continue
                        }
                        let proposals = entry.proposals(for: target, completion: result)
                        review.proposals.append(contentsOf: proposals)
                        review.unusedFields += target.fields.count - proposals.count
                    }
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if case .cancelled? = error as? AIClientError { throw CancellationError() }
                review.failedProducts.append(contentsOf: chunk.map { $0.item.canonicalDisplayName })
                if let clientError = error as? AIClientError, case .httpError(let code, _, _) = clientError,
                   [401, 403, 429].contains(code) {
                    review.stopReason = KeychainStore.redactSecret(config.apiKey, in: clientError.localizedDescription)
                    break
                }
            }
            await progress(min(start + chunk.count, targets.count))
        }
        return review
    }

    private static let metadataPrompt = """
    Use web search to supplement missing product metadata for the exact wet-shaving products in the JSON input.
    Match maker, product name, category, scent and formula version. If the exact formula or scent cannot be identified
    or sources disagree, return null for that field. Do not infer a soap base from ingredients or a scent from its name.
    Prefer a maker's exact product page, then a reputable retailer. Only return requested fields.
    Keep the maker's original soap base name and version, with no translation.
    For scent notes, return distinct original terms with faithful short Simplified Chinese translations.
    Preserve compound notes and do not add accords or ingredients that are not reported as scent notes.
    Attach a verbatim original excerpt covering the terms and one exact product source URL where available.
    When there is no excerpt or URL, use null for it. Do not invent either. Do not invent unsupported suggestions.
    Return only JSON in this shape, with the exact input id and name repeated and exactly one result per input:
    {"items":[{"id":0,"name":"exact input name","soapBase":{"original":"maker formula name","excerpt":"verbatim text","sourceURL":"https://example.com/product"},"scentNotes":{"notes":[{"original":"Cedar","chinese":"雪松"}],"excerpt":"verbatim text","sourceURL":"https://example.com/product"}}]}
    """
}

extension GearMutationService {
    static func planMetadataFill(
        _ proposals: [GearMetadataProposal], in database: JournalDatabase
    ) -> (database: JournalDatabase, applied: Int, skipped: Int) {
        var candidate = database
        let categories = Set(proposals.map(\.item.category))
        let catalog = Dictionary(uniqueKeysWithValues: categories.map {
            ($0, GearCatalogService.gearItems(for: $0, in: database))
        })
        let now = SyncTimestamp.nowISO8601()
        var applied = 0
        for proposal in proposals {
            let previous = proposal.item
            guard let value = GearMetadataField.trimmed(proposal.value),
                  let live = catalog[previous.category]?.first(where: { $0.id == previous.id }),
                  GearIdentity(item: live) == GearIdentity(item: previous),
                  live.model == previous.model,
                  GearMetadataTarget.keys(for: live) == GearMetadataTarget.keys(for: previous),
                  GearMetadataTarget(item: live, in: candidate, requesting: [proposal.field]) != nil
            else { continue }

            let keys = GearMetadataTarget.keys(for: live)
            let existingKeys = keys.filter { candidate.overrides[$0] != nil }
            // Keep each alias's own metadata. An inferred product needs one matching override to persist its first supplement.
            let destinationKeys = existingKeys.isEmpty ? Array(keys.prefix(1)) : existingKeys
            for key in destinationKeys {
                var rule = candidate.overrides[key] ?? GearOverride.from(item: live)
                proposal.field.fill(value, in: &rule)
                rule.updatedAt = now
                candidate.overrides[key] = rule
            }
            applied += 1
        }
        if applied > 0 {
            pushHistory(into: &candidate, overrides: database.overrides, pending: database.pending)
        }
        return (candidate, applied, proposals.count - applied)
    }
}

private struct GearMetadataRequest: Encodable {
    let id: Int
    let category: String
    let brand: String
    let model: String
    let name: String
    let isSample: Bool
    let fields: [String]
}

private struct GearMetadataResponse: Decodable {
    let items: [Item]

    struct Item: Decodable {
        let id: Int
        let name: String
        let soapBase: Base?
        let scentNotes: Notes?

        func proposals(for target: GearMetadataTarget, completion: AIChatCompletionResult) -> [GearMetadataProposal] {
            var proposals: [GearMetadataProposal] = []
            if target.fields.contains(.soapBase), let soapBase,
               let original = GearMetadataField.trimmed(soapBase.original),
               original.count <= 160,
               original.rangeOfCharacter(from: .newlines) == nil {
                let excerpt = GearMetadataField.trimmed(soapBase.excerpt)
                if excerpt == nil || Self.containsTerm(original, in: excerpt) {
                    proposals.append(GearMetadataProposal(
                        item: target.item, field: .soapBase, value: original, original: original, excerpt: excerpt,
                        sourceURL: excerpt.flatMap { _ in Self.citedURL(soapBase.sourceURL, completion: completion) },
                        unsupportedTerms: []
                    ))
                }
            }

            if target.fields.contains(.scentNotes), let scentNotes {
                let excerpt = GearMetadataField.trimmed(scentNotes.excerpt)
                var originals: [String] = []
                var translated: [String] = []
                var unsupported: [String] = []
                for note in scentNotes.notes.prefix(24) {
                    guard let original = GearMetadataField.trimmed(note.original),
                          let chinese = GearMetadataField.trimmed(note.chinese),
                          chinese.count <= 28,
                          chinese.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                          chinese.range(of: #"[A-Za-z、，,；;+/|\r\n]"#, options: .regularExpression) == nil,
                          !translated.contains(chinese)
                    else { continue }
                    if excerpt == nil || Self.containsTerm(original, in: excerpt) {
                        originals.append(original)
                        translated.append(chinese)
                    } else {
                        unsupported.append(chinese)
                    }
                }
                if !translated.isEmpty {
                    proposals.append(GearMetadataProposal(
                        item: target.item, field: .scentNotes, value: translated.joined(separator: "、"),
                        original: originals.joined(separator: " · "), excerpt: excerpt,
                        sourceURL: excerpt.flatMap { _ in Self.citedURL(scentNotes.sourceURL, completion: completion) },
                        unsupportedTerms: unsupported
                    ))
                }
            }
            return proposals
        }

        private static func citedURL(_ input: String?, completion: AIChatCompletionResult) -> URL? {
            guard completion.webSearchEvidence == .verifiedWithSources,
                  let url = AIChatCompletionResult.citationURL(input),
                  completion.citationURLs.contains(url) else { return nil }
            return url
        }

        private static func containsTerm(_ term: String, in excerpt: String?) -> Bool {
            func normalized(_ text: String) -> String {
                text.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            guard let excerpt else { return false }
            let needle = normalized(term)
            guard !needle.isEmpty else { return false }
            let haystack = normalized(excerpt)
            if needle.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
                return haystack.contains(needle)
            }
            return " \(haystack) ".contains(" \(needle) ")
        }
    }

    struct Base: Decodable {
        let original: String?
        let excerpt: String?
        let sourceURL: String?
    }

    struct Notes: Decodable {
        struct Term: Decodable {
            let original: String?
            let chinese: String?
        }
        let notes: [Term]
        let excerpt: String?
        let sourceURL: String?
    }
}
