import Foundation

/// Community data is only ever proposed for review. AI is an independent, opt-in path.
enum MetadataLookup: Sendable {
    case catalog
    case catalogThenAI
    case ai

    func lookup(_ targets: [GearMetadataTarget], config: AIConfig, recognizer: WebGearRecognizer = .shared,
                catalog: GearReferenceService = .shared,
                progress: @escaping @Sendable (Int) async -> Void) async throws -> GearMetadataReview {
        switch self {
        case .catalog: return try await catalog.lookup(targets, progress: progress)
        case .catalogThenAI:
            // Keep this a review-only lookup. Catalog and AI results are never silently mixed into saved data.
            var report = try await catalog.lookup(targets) { await progress($0 / 2) }
            try Task.checkCancellation()
            let answered = Dictionary(grouping: report.proposals, by: { $0.item.id })
            let remaining = targets.compactMap { target -> GearMetadataTarget? in
                var fields = Set((answered[target.item.id] ?? []).map(\.field))
                // A proposed recipe has not been accepted yet. Don't spend a request on a different formula.
                if fields.contains(.soapBase) { fields.formUnion([.soapFormula, .ingredients]) }
                if fields.contains(.afterShaveType) { fields.insert(.alcohol) }
                if report.ambiguousAftershaves.contains(target.item.id) {
                    fields.formUnion([.afterShaveType, .alcohol])
                }
                return target.excluding(fields)
            }
            if !remaining.isEmpty {
                let extra = try await recognizer.supplementGearMetadata(targets: remaining, config: config) { done in
                    await progress((targets.count + done * targets.count / remaining.count) / 2)
                }
                try Task.checkCancellation()
                report.usedAIFallback = true
                for var proposal in extra.proposals {
                    proposal.isAIFallback = true
                    proposal.highConfidence = false
                    report.proposals.append(proposal)
                }
                let failed = Set(report.failedProducts)
                report.failedProducts += extra.failedProducts.filter { !failed.contains($0) }
                report.searchWasUnavailable = extra.searchWasUnavailable
                report.unavailableFields = extra.unavailableFields
                report.stopReason = extra.stopReason
                report.unusedFields -= Set(extra.proposals.filter { $0.field != .shavingStyle }.map(\.fieldID)).count
                let found = Set(extra.proposals.map { $0.item.canonicalDisplayName })
                report.noMatch.removeAll(where: found.contains)
            } else {
                await progress(targets.count)
            }
            return report
        case .ai:
            return try await recognizer.supplementGearMetadata(targets: targets, config: config, progress: progress)
        }
    }
}

actor GearReferenceService {
    static let shared = GearReferenceService()
    typealias Fetch = @Sendable (URL) async throws -> Data
    private let fetch: Fetch
    private let catalogs: [GearReferenceCatalog]
    private var indexes: [GearReferenceCatalog: (Date, GearReferenceCatalog.Index)] = [:]
    private var products: [URL: (Date, ReferenceProduct)] = [:]

    init(catalogs: [GearReferenceCatalog] = GearReferenceCatalog.allCases,
         fetch: @escaping Fetch = { try await ReferenceHTTP.shared.fetch($0) }) {
        self.catalogs = catalogs
        self.fetch = fetch
    }

    private func index(_ source: GearReferenceCatalog) async throws -> GearReferenceCatalog.Index {
        if let (until, index) = indexes[source], until > Date() { return index }
        let data = try await fetch(source.sitemap)
        try Task.checkCancellation()
        let index = try source.index(data)
        indexes[source] = (Date().addingTimeInterval(86400), index)
        return index
    }

    private func product(_ url: URL) async throws -> ReferenceProduct {
        if let (until, product) = products[url], until > Date() { return product }
        let data = try await fetch(url)
        try Task.checkCancellation()
        let product = try ReferenceProduct(data: data, url: url)
        if products.count >= 256, let oldest = products.min(by: { $0.value.0 < $1.value.0 }) {
            products.removeValue(forKey: oldest.key)
        }
        products[url] = (Date().addingTimeInterval(86400), product)
        return product
    }

    func lookup(_ targets: [GearMetadataTarget],
                progress: @Sendable (Int) async -> Void) async throws -> GearMetadataReview {
        var report = GearMetadataReview(isCatalog: true)
        guard !targets.isEmpty else { return report }
        let productCatalogs = catalogs.filter { $0 != .scents }
        let sources = await withTaskGroup(of: (GearReferenceCatalog, GearReferenceCatalog.Index?).self) { group in
            for source in productCatalogs {
                group.addTask { (source, try? await self.index(source)) }
            }
            var results = [GearReferenceCatalog: GearReferenceCatalog.Index]()
            for await (source, index) in group { results[source] = index }
            return results
        }
        try Task.checkCancellation()
        var unavailable = Set(productCatalogs.filter { sources[$0] == nil })
        for (offset, target) in targets.enumerated() {
            try Task.checkCancellation()
            var matches: [ReferenceProduct] = []
            var failed = false
            for source in catalogs where !unavailable.contains(source) {
                guard let index = sources[source] else { continue }
                for url in index.links(for: target.item) {
                    do {
                        try Task.checkCancellation()
                        let record = try await product(url)
                        if record.matches(target.item) { matches.append(record) }
                    } catch {
                        try Task.checkCancellation()
                        failed = true
                        if let error = error as? URLError,
                           [.resourceUnavailable, .timedOut, .cannotConnectToHost, .notConnectedToInternet,
                            .cannotFindHost].contains(error.code) {
                            unavailable.insert(source)
                            break
                        }
                    }
                }
            }
            var proposals = ReferenceProduct.review(matches, for: target)
            let answered = Set(proposals.map(\.field))
            for var local in WebGearRecognizer.matchingSoapSuggestions(for: target) where !answered.contains(local.field) {
                local.highConfidence = false
                proposals.append(local)
            }
            // Request the separate scent index only if both product pages and an explicit local link left gaps.
            let scentGaps = target.fields.intersection([.scentFamilies, .scentNotes]).subtracting(proposals.map(\.field))
            if !scentGaps.isEmpty, catalogs.contains(.scents),
               !unavailable.contains(.shaveIndex), !unavailable.contains(.scents) {
                do {
                    let scents = try await index(.scents)
                    if let url = scents.links(for: target.item).first {
                        let scent = try await product(url)
                        let hasStyle = proposals.contains { $0.field == .shavingStyle }
                        proposals += ReferenceProduct.review([scent], for: target).filter {
                            scentGaps.contains($0.field) || ($0.field == .shavingStyle && !hasStyle)
                        }
                    }
                } catch {
                    try Task.checkCancellation()
                    if (indexes[.scents]?.0 ?? .distantPast) <= Date() || (error as? URLError)?.code == .resourceUnavailable {
                        unavailable.insert(.scents)
                    } else {
                        failed = true
                    }
                }
            }
            if target.item.category == .afterShave, ReferenceProduct.mixedForms(matches) {
                report.ambiguousAftershaves.insert(target.item.id)
                if let source = matches.first {
                    let label = L10n.t("须后类型有差异，请确认水或乳后再查酒精", "Check splash or balm before looking up alcohol.")
                    report.catalogWarnings.append(GearMetadataSource(url: source.url,
                        excerpt: "\(target.item.canonicalDisplayName) · \(label)", contradicts: true))
                }
            } else if let warning = matches.lazy.compactMap({ $0.warning(for: target.item) }).first {
                report.catalogWarnings.append(warning)
            }
            report.proposals += proposals
            if failed { report.failedProducts.append(target.item.canonicalDisplayName) }
            if matches.isEmpty && proposals.isEmpty && !failed && unavailable.isEmpty {
                report.noMatch.append(target.item.canonicalDisplayName)
            }
            report.unusedFields += target.fields.subtracting(proposals.map(\.field)).subtracting([.shavingStyle]).count
            await progress(offset + 1)
        }
        report.unavailableCatalogs = catalogs.filter(unavailable.contains).map(\.rawValue)
        try Task.checkCancellation()
        return report
    }
}

private final class ReferenceHTTP: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = ReferenceHTTP()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 50
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: url), delegate: self)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200: break
        case 403, 429, 500...599: throw URLError(.resourceUnavailable)
        default: throw URLError(.badServerResponse)
        }
        guard data.count <= (url.pathExtension == "xml" ? 24_000_000 : 1_000_000) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return data
    }
}
