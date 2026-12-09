import Foundation

// MARK: - 可注入 AI 传输协议、类型化通信信封与统一通信客户端（R05 / S07）

protocol AIClientTransport: Sendable {
    func data(for request: URLRequest, timeout: TimeInterval, resourceTimeout: TimeInterval) async throws -> (Data, URLResponse)
}

/// Never forward a credential-bearing request or its private prompt to another origin on redirect.
final class AIRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func allows(original: URLRequest?, proposed: URLRequest) -> Bool {
        guard let original else { return false }
        guard original.value(forHTTPHeaderField: "Authorization") != nil else { return true }
        guard let from = original.url, let to = proposed.url,
              let origin = AIEndpointOrigin(from.absoluteString) else { return false }
        return AIEndpointOrigin(to.absoluteString) == origin
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allows(original: task.originalRequest, proposed: request) ? request : nil)
    }
}

final class URLSessionAIClientTransport: AIClientTransport, @unchecked Sendable {
    private let standardSession: URLSession
    private let auditSession: URLSession

    init() {
        let std = URLSessionConfiguration.ephemeral
        std.urlCredentialStorage = nil; std.httpShouldSetCookies = false
        std.timeoutIntervalForRequest = 90
        std.timeoutIntervalForResource = 180
        self.standardSession = URLSession(configuration: std, delegate: AIRedirectPolicy(), delegateQueue: nil)

        let aud = URLSessionConfiguration.ephemeral
        aud.urlCredentialStorage = nil; aud.httpShouldSetCookies = false
        aud.timeoutIntervalForRequest = 180
        aud.timeoutIntervalForResource = 300
        self.auditSession = URLSession(configuration: aud, delegate: AIRedirectPolicy(), delegateQueue: nil)
    }

    func data(for request: URLRequest, timeout: TimeInterval, resourceTimeout: TimeInterval) async throws -> (Data, URLResponse) {
        let session = timeout >= 150 ? auditSession : standardSession
        var req = request
        req.timeoutInterval = timeout
        return try await session.data(for: req)
    }
}

enum AIWebSearchEvidence: Equatable, Sendable {
    case notRequested
    case downgradedToPlain
    case toolAcceptedUnverified
    case verifiedWithSources
}

struct AIChatCompletionResult: Sendable {
    let content: String
    let actualModel: String
    let webSearchEvidence: AIWebSearchEvidence
    var citationURLs: Set<URL> = []
    var citationHosts: [URL: String] = [:]

    static func citationURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

enum AIClientError: LocalizedError {
    case missingAPIKey
    case missingModel
    case searchUnavailable
    case apiNotEnabled
    case visionNotSupported
    case invalidResponse
    case cancelled
    case httpError(statusCode: Int, message: String, retryAfterSeconds: TimeInterval? = nil)
    case transportError(code: Int, message: String)

    var isTimeoutError: Bool {
        switch self {
        case .transportError(let code, _):
            return code == URLError.timedOut.rawValue || code == NSURLErrorTimedOut
        case .httpError(let statusCode, _, _):
            return statusCode == 408 || statusCode == 504
        default:
            return false
        }
    }

    var isRateLimitError: Bool {
        if case .httpError(let statusCode, _, _) = self {
            return statusCode == 429
        }
        return false
    }

    var retryAfterDelay: TimeInterval? {
        guard case .httpError(let statusCode, let message, let headerSeconds) = self, statusCode == 429 else {
            return nil
        }
        if let headerSeconds, headerSeconds > 0 {
            return headerSeconds
        }
        return AIClient.parseRetryDelayHint(from: message)
    }

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return L10n.t("未填写 API Key", "API key is empty")
        case .searchUnavailable:
            return L10n.t("当前通道无法使用联网搜索，未发送普通对话请求。", "Web search is unavailable; no plain-chat request was sent.")
        case .missingModel:
            return L10n.t("未填写模型名称", "Model name is empty")
        case .apiNotEnabled:
            return L10n.t("请先在设置页启用并配置 AI 接口", "Please enable and configure AI API in Settings first")
        case .visionNotSupported:
            return L10n.t(
                "当前模型不支持图片识别，请在设置中切换至支持视觉的模型（如 Gemini / GPT）",
                "The current model does not support image recognition. Please switch to a vision-capable model (e.g. Gemini / GPT) in Settings."
            )
        case .invalidResponse:
            return L10n.t("AI 接口返回了无法解析的响应", "AI API returned an unparseable response")
        case .cancelled:
            return L10n.t("AI 请求已取消", "AI request cancelled")
        case .httpError(let code, let message, _):
            return message.isEmpty ? "HTTP \(code)" : message
        case .transportError(_, let message):
            return message
        }
    }
}

private struct ChatImageURLPayload: Encodable {
    let url: String
}

private struct ChatContentPartPayload: Encodable {
    let type: String
    let text: String?
    let imageURL: ChatImageURLPayload?

    enum CodingKeys: String, CodingKey {
        case type, text
        case imageURL = "image_url"
    }

    static func textPart(_ text: String) -> ChatContentPartPayload {
        ChatContentPartPayload(type: "text", text: text, imageURL: nil)
    }

    static func imageURLPart(_ dataURL: String) -> ChatContentPartPayload {
        ChatContentPartPayload(type: "image_url", text: nil, imageURL: ChatImageURLPayload(url: dataURL))
    }
}

private enum ChatMessageContentPayload: Encodable {
    case text(String)
    case parts([ChatContentPartPayload])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let str):
            try container.encode(str)
        case .parts(let parts):
            try container.encode(parts)
        }
    }
}

private struct ChatMessagePayload: Encodable {
    let role: String
    let content: ChatMessageContentPayload
}

private struct ChatToolPayload: Encodable {
    let type: String?
    let googleSearch: [String: String]?

    enum CodingKeys: String, CodingKey {
        case type
        case googleSearch = "google_search"
    }

    static let deepSeekWebSearch = ChatToolPayload(type: "deepseek_web_search", googleSearch: nil)
    static let googleWebSearch = ChatToolPayload(type: nil, googleSearch: [:])
}

private struct ChatCompletionRequestBody: Encodable {
    let model: String
    let temperature: Double
    let messages: [ChatMessagePayload]
    let maxTokens: Int?
    let tools: [ChatToolPayload]?

    enum CodingKeys: String, CodingKey {
        case model, temperature, messages, tools
        case maxTokens = "max_tokens"
    }
}

private struct ChatCompletionResponseEnvelope: Decodable {
    struct Choice: Decodable {
        struct ContentPart: Decodable {
            let type: String?
            let text: String?
        }
        struct Message: Decodable {
            let content: String?
            let annotations: [Annotation]?

            enum CodingKeys: String, CodingKey {
                case content, annotations
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                annotations = try c.decodeIfPresent([Annotation].self, forKey: .annotations)
                if let str = try? c.decodeIfPresent(String.self, forKey: .content) {
                    content = str
                } else if let parts = try? c.decodeIfPresent([ContentPart].self, forKey: .content) {
                    let joined = parts.compactMap(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    content = joined.isEmpty ? nil : joined
                } else {
                    content = nil
                }
            }
        }
        struct Annotation: Decodable {
            struct Citation: Decodable { let url: String? }
            let type: String?
            let url: String?
            let url_citation: Citation?
        }
        let message: Message?
    }
    let model: String?
    let choices: [Choice]?
    let citations: [String]?
}

private struct APIErrorEnvelope: Decodable {
    struct Inner: Decodable {
        let message: String?
        let type: String?
        let code: String?
    }
    let error: Inner?
    let message: String?
}

/// OpenAI 兼容通信客户端（R05 / S07）：统一负责端点校验、认证头、超时策略、联网工具精准降级重试与密钥脱敏
struct AIClient: Sendable {
    let transport: AIClientTransport

    private static let jsonFencePrefixRegex = try! NSRegularExpression(pattern: #"^```(?:json)?\s*"#)
    private static let jsonFenceSuffixRegex = try! NSRegularExpression(pattern: #"\s*```$"#)

    init(transport: AIClientTransport = URLSessionAIClientTransport()) {
        self.transport = transport
    }

    func chatCompletion(
        system: String,
        user: String,
        imageDataURL: String? = nil,
        config: AIConfig,
        useWebSearch: Bool = false,
        requireWebSearch: Bool = false,
        useAuditTimeout: Bool = false,
        maxTokens: Int? = nil,
        temperature: Double = 0.15
    ) async throws -> AIChatCompletionResult {
        try Task.checkCancellation()

        let validatedBase = try EndpointSecurityValidator.validatedURL(
            config.baseURL,
            allowLocalHTTP: true,
            contextLabel: "Base URL"
        )
        let endpoint = Self.chatCompletionsURL(from: validatedBase.absoluteString)
        let url = try EndpointSecurityValidator.validatedURL(
            endpoint,
            allowLocalHTTP: true,
            contextLabel: "Base URL"
        )

        guard let key = config.key(for: url) else { throw AIClientError.missingAPIKey }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw AIClientError.missingModel }

        let cleanedImageURL = imageDataURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImage = (cleanedImageURL?.isEmpty == false)

        enum WebSearchToolMode {
            case none
            case deepseek
            case googleSearch
        }

        let requestTimeout: TimeInterval = useAuditTimeout ? 180 : 90
        let resourceTimeout: TimeInterval = useAuditTimeout ? 300 : 180

        func perform(toolMode: WebSearchToolMode) async throws -> (Data, HTTPURLResponse) {
            try Task.checkCancellation()
            var request = URLRequest(url: url, timeoutInterval: requestTimeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

            let tools: [ChatToolPayload]?
            switch toolMode {
            case .none: tools = nil
            case .deepseek: tools = [.deepSeekWebSearch]
            case .googleSearch: tools = [.googleWebSearch]
            }

            let userContent: ChatMessageContentPayload
            if let imgURL = cleanedImageURL, !imgURL.isEmpty {
                userContent = .parts([
                    .textPart(user),
                    .imageURLPart(imgURL)
                ])
            } else {
                userContent = .text(user)
            }

            let body = ChatCompletionRequestBody(
                model: model,
                temperature: temperature,
                messages: [
                    ChatMessagePayload(role: "system", content: .text(system)),
                    ChatMessagePayload(role: "user", content: userContent)
                ],
                maxTokens: maxTokens,
                tools: tools
            )
            request.httpBody = try JSONEncoder().encode(body)

            do {
                let (data, resp) = try await transport.data(for: request, timeout: requestTimeout, resourceTimeout: resourceTimeout)
                guard let http = resp as? HTTPURLResponse else {
                    throw AIClientError.invalidResponse
                }
                return (data, http)
            } catch is CancellationError {
                throw AIClientError.cancelled
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw AIClientError.cancelled
            } catch let clientErr as AIClientError {
                throw clientErr
            } catch {
                let safeMsg = KeychainStore.redactSecret(key, in: error.localizedDescription)
                throw AIClientError.transportError(code: (error as NSError).code, message: safeMsg)
            }
        }

        let initialToolMode: WebSearchToolMode = {
            guard useWebSearch || requireWebSearch, !hasImage else { return .none }
            if config.shouldUseDeepSeekWebSearch { return .deepseek }
            if config.shouldUseGoogleSearch { return .googleSearch }
            return .none
        }()

        if requireWebSearch && initialToolMode == .none { throw AIClientError.searchUnavailable }
        var (data, http) = try await perform(toolMode: initialToolMode)
        var didDowngrade = false

        // S07：仅在明确的参数/工具不兼容错误（HTTP 400/422 且不属于认证/限流/服务端错误）时降级重试一次
        if initialToolMode != .none && Self.shouldDowngradeWebSearchTool(statusCode: http.statusCode, responseData: data) {
            if requireWebSearch { throw AIClientError.searchUnavailable }
            didDowngrade = true
            (data, http) = try await perform(toolMode: .none)
        }

        guard (200...299).contains(http.statusCode) else {
            if hasImage && Self.isVisionUnsupportedError(statusCode: http.statusCode, responseData: data) {
                throw AIClientError.visionNotSupported
            }
            let rawMsg = Self.extractAPIErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            let safeMsg = KeychainStore.redactSecret(key, in: rawMsg)
            let retryAfter = Self.parseRetryAfterHeader(http.value(forHTTPHeaderField: "Retry-After"))
            throw AIClientError.httpError(statusCode: http.statusCode, message: safeMsg, retryAfterSeconds: retryAfter)
        }

        guard let envelope = try? JSONDecoder().decode(ChatCompletionResponseEnvelope.self, from: data),
              let content = envelope.choices?.first?.message?.content else {
            throw AIClientError.invalidResponse
        }

        let returnedModel = envelope.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let actualModel = (returnedModel?.isEmpty == false ? returnedModel! : model)

        let annotations = envelope.choices?.first?.message?.annotations ?? []
        let citationStrings = (envelope.citations ?? []) + annotations.compactMap { annotation in
            guard annotation.type?.lowercased().contains("citation") == true else { return nil }
            return annotation.url_citation?.url ?? annotation.url
        }
        var citations = Set(citationStrings.compactMap(AIChatCompletionResult.citationURL))
        var citationHosts: [URL: String] = [:]
        if initialToolMode != .none && !didDowngrade {
            for source in Self.groundedSources(in: data) {
                citations.insert(source.url)
                if let host = source.host { citationHosts[source.url] = host }
            }
        }
        let evidence: AIWebSearchEvidence
        if initialToolMode == .none { evidence = .notRequested }
        else if didDowngrade { evidence = .downgradedToPlain }
        else { evidence = citations.isEmpty ? .toolAcceptedUnverified : .verifiedWithSources }

        return AIChatCompletionResult(
            content: content, actualModel: actualModel, webSearchEvidence: evidence,
            citationURLs: citations, citationHosts: citationHosts
        )
    }

    static func shouldDowngradeWebSearchTool(statusCode: Int, responseData: Data) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let msg = (extractAPIErrorMessage(from: responseData) ?? String(data: responseData, encoding: .utf8) ?? "").lowercased()
        if msg.contains("context_length") || msg.contains("maximum context") || msg.contains("insufficient_quota") || msg.contains("billing") {
            return false
        }
        // Invalid input unrelated to tools must not trigger a second, billable request.
        let mentionsTool = ["tool", "google_search", "web_search", "google search", "web search", "grounding", "联网", "工具"].contains(where: msg.contains)
        let unsupported = ["unsupported", "not supported", "does not support", "not available", "not enabled", "unknown",
                           "unrecognized", "invalid", "not allowed", "unexpected", "无法", "不支持"].contains(where: msg.contains)
        return mentionsTool && unsupported
    }

    static func isVisionUnsupportedError(statusCode: Int, responseData: Data) -> Bool {
        guard statusCode == 400 || statusCode == 404 || statusCode == 415 || statusCode == 422 else {
            return false
        }
        let msg = (extractAPIErrorMessage(from: responseData) ?? String(data: responseData, encoding: .utf8) ?? "").lowercased()
        let indicators = [
            "image_url",
            "image input",
            "images are not supported",
            "does not support image",
            "doesn't support image",
            "not support image",
            "does not support vision",
            "vision is not supported",
            "multimodal",
            "multi-modal",
            "unsupported content type",
            "invalid content type",
            "content must be a string",
            "expected a string",
            "expected string",
            "unknown variant `image_url`",
            "image not supported",
            "cannot read image",
            "no vision",
            "unsupported modality",
            "image modality"
        ]
        return indicators.contains { msg.contains($0) }
    }

    private static func groundedSources(in data: Data) -> [(url: URL, host: String?)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let choice = (root["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        let candidate = (root["candidates"] as? [[String: Any]])?.first
        let scopes = [root, choice, message, candidate].compactMap { $0 }

        var sources: [(URL, String?)] = []
        for scope in scopes {
            let results = scope["search_results"] as? [[String: Any]] ?? []
            let urls = (scope["citations"] as? [String] ?? []) + results.compactMap { $0["url"] as? String }
            sources.append(contentsOf: urls.compactMap { raw in
                AIChatCompletionResult.citationURL(raw).map { ($0, nil) }
            })
            let grounding = (scope["groundingMetadata"] ?? scope["grounding_metadata"]) as? [String: Any]
            let chunks = (grounding?["groundingChunks"] ?? grounding?["grounding_chunks"]) as? [[String: Any]] ?? []
            for chunk in chunks {
                guard let web = chunk["web"] as? [String: Any],
                      let url = AIChatCompletionResult.citationURL(web["uri"] as? String) else { continue }
                let title = (web["title"] as? String)?.lowercased()
                let host = title.flatMap {
                    $0.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}$"#, options: .regularExpression) == nil ? nil : $0
                }
                sources.append((url, host))
            }
        }
        return sources
    }

    static func chatCompletionsURL(from baseURL: String) -> String {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") { return trimmed }
        return "\(trimmed)/chat/completions"
    }

    static func extractJSONObjectString(from text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let r1 = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = jsonFencePrefixRegex.stringByReplacingMatches(in: cleaned, range: r1, withTemplate: "")
            let r2 = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = jsonFenceSuffixRegex.stringByReplacingMatches(in: cleaned, range: r2, withTemplate: "")
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            return String(cleaned[start...end])
        }
        return cleaned
    }

    static func extractAPIErrorMessage(from data: Data) -> String? {
        if let decoded = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) {
            if let m = decoded.error?.message, !m.isEmpty { return String(m.prefix(160)) }
            if let m = decoded.message, !m.isEmpty { return String(m.prefix(160)) }
        }
        return nil
    }

    static func parseRetryAfterHeader(_ headerValue: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = Double(raw), seconds > 0 {
            return min(120, max(1, seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let targetDate = formatter.date(from: raw) {
                let delta = targetDate.timeIntervalSince(now)
                if delta > 0 { return min(120, max(1, delta)) }
            }
        }
        return nil
    }

    static func parseRetryDelayHint(from message: String) -> TimeInterval? {
        let pattern = #"(?:retry|try again)[^0-9]{0,20}(\d+(?:\.\d+)?)\s*(?:s|sec|seconds|秒)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(message.startIndex..., in: message)
        guard let match = regex.firstMatch(in: message, range: range),
              let numRange = Range(match.range(at: 1), in: message),
              let seconds = Double(message[numRange]),
              seconds > 0 else {
            return nil
        }
        return min(120, max(1, seconds))
    }
}
