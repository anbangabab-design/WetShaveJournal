import Foundation

/// Community data is only ever proposed for review. AI is an independent, opt-in path.
enum MetadataLookup: Sendable {
    case catalog
    case ai

    func lookup(_ targets: [GearMetadataTarget], config: AIConfig, recognizer: WebGearRecognizer = .shared,
                catalog: GearReferenceService = .shared,
                progress: @escaping @Sendable (Int) async -> Void) async throws -> GearMetadataReview {
        switch self {
        case .catalog: return try await catalog.lookup(targets, progress: progress)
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
        let sources = await withTaskGroup(of: (GearReferenceCatalog, GearReferenceCatalog.Index?).self) { group in
            for source in catalogs {
                group.addTask { (source, try? await self.index(source)) }
            }
            var results = [GearReferenceCatalog: GearReferenceCatalog.Index]()
            for await (source, index) in group { results[source] = index }
            return results
        }
        try Task.checkCancellation()
        var unavailable = Set(catalogs.filter { sources[$0] == nil })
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
            let proposals = ReferenceProduct.review(matches, for: target)
            if let warning = matches.lazy.compactMap({ $0.warning(for: target.item) }).first {
                report.catalogWarnings.append(warning)
            }
            report.proposals += proposals
            if failed { report.failedProducts.append(target.item.canonicalDisplayName) }
            if matches.isEmpty && proposals.isEmpty && !failed && unavailable.isEmpty {
                report.noMatch.append(target.item.canonicalDisplayName)
            }
            report.unusedFields += target.fields.count - Set(proposals.map(\.field)).count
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
