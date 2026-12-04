import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - 1. 本地 Apple Vision OCR 初筛

struct LocalOCRMatchOutcome: Sendable {
    var uniqueMatch: (item: GearItem, evidence: String, confidence: Double)?
    var rankedRelevantIDs: [String]
    var inferredCategories: Set<GearCategory>
    var ocrSnippets: [String]
}

enum LocalGearOCRMatcher {
    private static let genericBrands: Set<String> = ["品牌未注明", "无品牌", "仿刀", "unknown", "unknown brand", "clone"]
    private static let stopTokens: Set<String> = [
        "the", "and", "for", "with", "from", "made", "in", "by", "de", "se", "sb", "oc", "ti", "ss",
        "shave", "shaving", "soap", "razor", "brush", "blade", "blades", "aftershave", "balm", "splash",
        "artisan", "edition", "series", "classic", "original", "pro", "plus", "new", "no"
    ]

    static func recognizeText(in imageData: Data) -> [String] {
        guard !imageData.isEmpty else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]

        let handler = VNImageRequestHandler(data: imageData, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }
        var lines: [String] = []
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append(trimmed)
            }
        }
        return lines
    }

    static func match(ocrLines: [String], against items: [GearItem]) -> LocalOCRMatchOutcome {
        let cleanedLines = ocrLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let topSnippets = Array(cleanedLines.prefix(8))

        guard !cleanedLines.isEmpty, !items.isEmpty else {
            return LocalOCRMatchOutcome(uniqueMatch: nil, rankedRelevantIDs: [], inferredCategories: [], ocrSnippets: topSnippets)
        }

        let joinedLower = cleanedLines.joined(separator: " ").lowercased()
        let normalizedText = normalizeForPhraseSearch(joinedLower)
        let compactText = GearKnowledgeBase.normalizeKey(joinedLower)
        let ocrTokens = Set(tokenize(normalizedText))
        let inferredCategories = detectCategories(in: joinedLower)

        struct ScoredCandidate {
            let item: GearItem
            let score: Double
            let matchedBrand: Bool
            let matchedModel: Bool
            let evidenceParts: [String]
        }

        var scored: [ScoredCandidate] = []

        for item in items {
            var score: Double = 0
            var matchedBrand = false
            var matchedModel = false
            var evidenceParts: [String] = []

            let brandLower = item.brand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !brandLower.isEmpty, !genericBrands.contains(brandLower) {
                let normBrand = normalizeForPhraseSearch(brandLower)
                let compactBrand = GearKnowledgeBase.normalizeKey(brandLower)
                if (normBrand.count >= 3 && containsPhrase(normBrand, in: normalizedText))
                    || (compactBrand.count >= 4 && compactText.contains(compactBrand))
                    || (isCJK(brandLower) && brandLower.count >= 2 && joinedLower.contains(brandLower)) {
                    score += 46
                    matchedBrand = true
                    evidenceParts.append(L10n.t("品牌「\(item.brand)」", "Brand \"\(item.brand)\""))
                }
            }

            let modelText = item.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let normModel = normalizeForPhraseSearch(modelText.lowercased())
            let compactModel = GearKnowledgeBase.normalizeKey(modelText)
            if !normModel.isEmpty {
                if (normModel.count >= 3 && containsPhrase(normModel, in: normalizedText))
                    || (compactModel.count >= 4 && compactText.contains(compactModel))
                    || (isCJK(modelText) && modelText.count >= 2 && joinedLower.contains(modelText.lowercased())) {
                    score += 58
                    matchedModel = true
                    evidenceParts.append(L10n.t("型号「\(modelText)」", "Model \"\(modelText)\""))
                } else {
                    let modelTokens = tokenize(normModel).filter { $0.count >= 2 && !stopTokens.contains($0) }
                    if !modelTokens.isEmpty {
                        let hits = modelTokens.filter { tok in
                            ocrTokens.contains(tok) || (tok.count >= 4 && compactText.contains(tok))
                        }
                        if !hits.isEmpty {
                            let coverage = Double(hits.count) / Double(modelTokens.count)
                            let tokenBonus = coverage * 44.0
                            score += tokenBonus
                            if coverage >= 0.65 || hits.count >= 2 {
                                matchedModel = true
                            }
                            evidenceParts.append(L10n.t("关键词「\(hits.prefix(3).joined(separator: " "))」", "Tokens \"\(hits.prefix(3).joined(separator: " "))\""))
                        }
                    }
                }
            }

            let fullNameNorm = normalizeForPhraseSearch(item.name.lowercased())
            if fullNameNorm.count >= 5 && containsPhrase(fullNameNorm, in: normalizedText) {
                score = max(score, 92)
                matchedModel = true
                if evidenceParts.isEmpty {
                    evidenceParts.append(L10n.t("名称「\(item.name)」", "Name \"\(item.name)\""))
                }
            }

            if let gap = item.gapOrSpec?.trimmingCharacters(in: .whitespacesAndNewlines),
               gap.count >= 2,
               joinedLower.contains(gap.lowercased()) {
                score += 18
                evidenceParts.append(L10n.t("规格「\(gap)」", "Spec \"\(gap)\""))
            }

            if let scent = item.scentNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
               !scent.isEmpty {
                let scentTokens = tokenize(normalizeForPhraseSearch(scent.lowercased())).filter { $0.count >= 4 }
                let scentHits = scentTokens.filter { ocrTokens.contains($0) }
                if !scentHits.isEmpty {
                    score += min(16, Double(scentHits.count) * 8)
                }
            }

            if score > 0, !inferredCategories.isEmpty {
                if inferredCategories.contains(item.category) {
                    score += 14
                } else {
                    score -= 12
                }
            }

            if score >= 25 {
                scored.append(ScoredCandidate(
                    item: item,
                    score: score,
                    matchedBrand: matchedBrand,
                    matchedModel: matchedModel,
                    evidenceParts: evidenceParts
                ))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.count > rhs.item.count
        }

        let rankedIDs = scored.prefix(12).map(\.item.id)

        guard let top = scored.first else {
            return LocalOCRMatchOutcome(uniqueMatch: nil, rankedRelevantIDs: rankedIDs, inferredCategories: inferredCategories, ocrSnippets: topSnippets)
        }

        let secondScore = scored.dropFirst().first?.score ?? 0
        let hasStrongEvidence = top.score >= 88 && top.matchedModel && (top.matchedBrand || top.score >= 96)
        let isDecisivelyUnique = (secondScore == 0) || ((top.score - secondScore) >= 24 && secondScore < top.score * 0.78)

        guard hasStrongEvidence && isDecisivelyUnique else {
            return LocalOCRMatchOutcome(uniqueMatch: nil, rankedRelevantIDs: rankedIDs, inferredCategories: inferredCategories, ocrSnippets: topSnippets)
        }

        let evidence = L10n.t(
            "本地文字识别唯一命中：\(top.evidenceParts.joined(separator: "、"))",
            "Unique local OCR match: \(top.evidenceParts.joined(separator: ", "))"
        )
        let normalizedConf = min(0.96, max(0.75, top.score / 120.0))
        return LocalOCRMatchOutcome(
            uniqueMatch: (top.item, evidence, normalizedConf),
            rankedRelevantIDs: rankedIDs,
            inferredCategories: inferredCategories,
            ocrSnippets: topSnippets
        )
    }

    private static func detectCategories(in lowerText: String) -> Set<GearCategory> {
        var result: Set<GearCategory> = []
        let rules: [(GearCategory, [String])] = [
            (.soap, ["shaving soap", "shave soap", "savon", "tallow", "shaving cream", "剃须皂", "须皂", "剃须膏"]),
            (.afterShave, ["aftershave", "after shave", "after-shave", "splash", "balm", "eau de", "须后水", "须后乳", "须后"]),
            (.preShave, ["pre-shave", "preshave", "pre shave", "须前油", "须前膏", "须前"]),
            (.blade, ["razor blades", "double edge blades", "stainless blades", "super platinum", "刀片", "双面刀片"]),
            (.brush, ["shaving brush", "silvertip", "badger", "boar", "synthetic knot", "剃须刷", "獾毛"]),
            (.razor, ["safety razor", "double edge razor", "straight razor", "slant", "剃须刀"]),
            (.bowl, ["shaving bowl", "lather bowl", "scuttle", "剃须碗", "起泡碗"])
        ]
        for (cat, keywords) in rules {
            if keywords.contains(where: { lowerText.contains($0) }) {
                result.insert(cat)
            }
        }
        return result
    }

    private static func normalizeForPhraseSearch(_ text: String) -> String {
        let mapped = text.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "+" {
                return Character(scalar)
            }
            return " "
        }
        return String(mapped)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func tokenize(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init)
    }

    private static func containsPhrase(_ phrase: String, in normalizedText: String) -> Bool {
        let paddedText = " \(normalizedText) "
        let paddedPhrase = " \(phrase) "
        return paddedText.contains(paddedPhrase)
    }

    private static func isCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}

// MARK: - 2. 2×3 编号联系表合成器

struct ContactSheetCellInput: Sendable {
    let cellNumber: Int
    let itemID: String
    let imageData: Data
}

struct RenderedContactSheet: Sendable {
    let jpegData: Data
    let dataURL: String
    let width: Int
    let height: Int
    let cellCount: Int
}

enum ContactSheetBuilder {
    static func render(cells: [ContactSheetCellInput]) throws -> RenderedContactSheet {
        guard !cells.isEmpty, cells.count <= 6 else {
            throw CocoaError(.fileWriteUnknown)
        }

        let count = cells.count
        let cols = count <= 3 ? count : 3
        let rows = count <= 3 ? 1 : 2
        let tileSize = count == 1 ? 768 : 480
        let padding = 20
        let gutter = 12

        let width = padding * 2 + cols * tileSize + (cols - 1) * gutter
        let height = padding * 2 + rows * tileSize + (rows - 1) * gutter

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        rep.size = NSSize(width: width, height: height)

        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw CocoaError(.fileWriteUnknown)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext
        cg.interpolationQuality = .high

        // 深灰底布
        cg.setFillColor(red: 0.08, green: 0.085, blue: 0.10, alpha: 1.0)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for (idx, cell) in cells.enumerated() {
            let row = idx / cols
            let col = idx % cols
            // CoreGraphics 原点在左下角，row 0 置于最上方
            let originX = CGFloat(padding + col * (tileSize + gutter))
            let originY = CGFloat(height - padding - (row + 1) * tileSize - row * gutter)
            let tileRect = CGRect(x: originX, y: originY, width: CGFloat(tileSize), height: CGFloat(tileSize))

            // 单元格背景与边框
            cg.setFillColor(red: 0.13, green: 0.14, blue: 0.165, alpha: 1.0)
            let tilePath = CGPath(roundedRect: tileRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            cg.addPath(tilePath)
            cg.fillPath()

            // 等比完整绘制图片（不裁切主体与边缘文字）
            if let decoded = PhotoStorageService.decodeImage(from: cell.imageData, maxPixels: tileSize) {
                let insetRect = tileRect.insetBy(dx: 8, dy: 8)
                let iw = CGFloat(max(1, decoded.width))
                let ih = CGFloat(max(1, decoded.height))
                let scale = min(insetRect.width / iw, insetRect.height / ih)
                let drawW = iw * scale
                let drawH = ih * scale
                let drawRect = CGRect(
                    x: insetRect.midX - drawW / 2,
                    y: insetRect.midY - drawH / 2,
                    width: drawW,
                    height: drawH
                )
                cg.saveGState()
                cg.addPath(tilePath)
                cg.clip()
                cg.draw(decoded, in: drawRect)
                cg.restoreGState()
            }

            // 细边框隔离格子
            cg.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.20)
            cg.setLineWidth(1.5)
            cg.addPath(tilePath)
            cg.strokePath()

            // 左上角醒目格号角标（#1 ~ #6）
            let badgeW: CGFloat = 68
            let badgeH: CGFloat = 44
            let badgeRect = CGRect(
                x: tileRect.minX + 10,
                y: tileRect.maxY - badgeH - 10,
                width: badgeW,
                height: badgeH
            )
            let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            cg.setFillColor(red: 0.12, green: 0.44, blue: 0.84, alpha: 0.94)
            cg.addPath(badgePath)
            cg.fillPath()
            cg.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.92)
            cg.setLineWidth(2.0)
            cg.addPath(badgePath)
            cg.strokePath()

            let label = "#\(cell.cellNumber)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 25, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let textSize = label.size(withAttributes: attrs)
            let textPoint = NSPoint(
                x: badgeRect.midX - textSize.width / 2,
                y: badgeRect.midY - textSize.height / 2
            )
            label.draw(at: textPoint, withAttributes: attrs)
        }

        nsCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let jpegData = rep.representation(
            using: .jpeg,
            properties: [.compressionFactor: NSNumber(value: 0.84)]
        ), !jpegData.isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }

        let dataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        return RenderedContactSheet(
            jpegData: jpegData,
            dataURL: dataURL,
            width: width,
            height: height,
            cellCount: count
        )
    }
}

// MARK: - 3. 相关候选短 ID 生成器

struct CandidateShortIDEntry: Sendable {
    let shortID: String
    let item: GearItem
}

enum CandidateShortListBuilder {
    static func build(
        allItems: [GearItem],
        prioritizedIDs: [String],
        preferredCategories: Set<GearCategory>,
        photoAttachments: PhotoAttachments?,
        limit: Int = 120
    ) -> [CandidateShortIDEntry] {
        guard !allItems.isEmpty else { return [] }
        let priorityRank: [String: Int] = Dictionary(
            prioritizedIDs.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        func hasNoPhoto(_ item: GearItem) -> Bool {
            let keys = item.rawKeys.isEmpty ? [item.canonicalKey] : item.rawKeys
            return photoAttachments?.gearPhotoSet(category: item.category, keys: keys).activeHashes.isEmpty ?? true
        }

        let ranked = allItems.sorted { lhs, rhs in
            let lp = priorityRank[lhs.id] ?? Int.max
            let rp = priorityRank[rhs.id] ?? Int.max
            if lp != rp { return lp < rp }

            let lCat = preferredCategories.contains(lhs.category)
            let rCat = preferredCategories.contains(rhs.category)
            if lCat != rCat { return lCat }

            let lUnphotographed = hasNoPhoto(lhs)
            let rUnphotographed = hasNoPhoto(rhs)
            if lUnphotographed != rUnphotographed { return lUnphotographed }

            if lhs.status.searchPriority != rhs.status.searchPriority {
                return lhs.status.searchPriority < rhs.status.searchPriority
            }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.canonicalDisplayName.localizedCaseInsensitiveCompare(rhs.canonicalDisplayName) == .orderedAscending
        }

        return Array(ranked.prefix(max(1, limit))).enumerated().map { idx, item in
            CandidateShortIDEntry(shortID: "G\(idx + 1)", item: item)
        }
    }

    static func formatPromptLines(_ entries: [CandidateShortIDEntry]) -> String {
        entries.map { entry in
            let item = entry.item
            var specs: [String] = []
            if let gap = item.gapOrSpec, !gap.isEmpty { specs.append(gap) }
            if let mat = item.material, !mat.isEmpty { specs.append(mat) }
            if let plate = item.plateType { specs.append(plate.rawValue) }
            if let hb = item.handleBrand, !hb.isEmpty { specs.append("\(hb)柄") }
            if let ks = item.knotSize, !ks.isEmpty { specs.append(ks) }
            if let base = item.soapBase, !base.isEmpty { specs.append(base) }
            if item.isSample { specs.append("小样") }
            let specTail = specs.isEmpty ? "" : " | \(specs.joined(separator: " · "))"
            return "\(entry.shortID) | \(item.category.rawValue) | \(item.brand) | \(item.model)\(specTail)"
        }.joined(separator: "\n")
    }
}

// MARK: - 4. 联系表与单图响应严格校验（重复格号 / 漏答 / 越界 ID / 弃权）

enum ContactSheetCellOutcome: Equatable, Sendable {
    case matched(candidateID: String, reason: String, confidence: Double?, needsSingleCheck: Bool)
    case abstained(reason: String, confidence: Double?, needsSingleCheck: Bool)
    case invalidDuplicateCell(cell: Int)
    case invalidMissingCell(cell: Int)
    case invalidOutOfBoundsID(cell: Int, rawID: String)
}

enum ContactSheetResponseParser {
    private struct ResponseEnvelope: Decodable {
        let matches: [RawMatch]?
    }

    private struct RawMatch: Decodable {
        let cell: Int?
        let candidateID: String?
        let abstain: Bool?
        let reason: String?
        let confidence: Double?
        let needsSingleCheck: Bool?

        enum CodingKeys: String, CodingKey {
            case cell
            case candidateID = "candidate_id"
            case candidateIdCamel = "candidateId"
            case abstain
            case reason
            case evidence
            case confidence
            case needsSingleCheck = "needs_single_check"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let intVal = try? c.decodeIfPresent(Int.self, forKey: .cell) {
                cell = intVal
            } else if let strVal = try? c.decodeIfPresent(String.self, forKey: .cell) {
                let digits = strVal.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
                cell = Int(digits)
            } else {
                cell = nil
            }
            candidateID = (try? c.decodeIfPresent(String.self, forKey: .candidateID))
                ?? (try? c.decodeIfPresent(String.self, forKey: .candidateIdCamel))
            abstain = try? c.decodeIfPresent(Bool.self, forKey: .abstain)
            reason = (try? c.decodeIfPresent(String.self, forKey: .reason))
                ?? (try? c.decodeIfPresent(String.self, forKey: .evidence))
            confidence = try? c.decodeIfPresent(Double.self, forKey: .confidence)
            needsSingleCheck = try? c.decodeIfPresent(Bool.self, forKey: .needsSingleCheck)
        }
    }

    static func parse(
        content: String,
        expectedCells: [Int],
        validCandidateIDs: Set<String>
    ) throws -> [Int: ContactSheetCellOutcome] {
        let jsonStr = AIClient.extractJSONObjectString(from: content)
        guard let data = jsonStr.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(ResponseEnvelope.self, from: data),
              let rawMatches = envelope.matches else {
            throw AIClientError.invalidResponse
        }

        let normalizedValidIDs = Set(validCandidateIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })
        var groupedByCell: [Int: [RawMatch]] = [:]
        for item in rawMatches {
            guard let cell = item.cell else { continue }
            groupedByCell[cell, default: []].append(item)
        }

        var outcomes: [Int: ContactSheetCellOutcome] = [:]
        for cell in expectedCells {
            let entries = groupedByCell[cell] ?? []
            if entries.isEmpty {
                outcomes[cell] = .invalidMissingCell(cell: cell)
                continue
            }
            if entries.count > 1 {
                outcomes[cell] = .invalidDuplicateCell(cell: cell)
                continue
            }
            outcomes[cell] = evaluateSingleMatch(entries[0], cell: cell, normalizedValidIDs: normalizedValidIDs)
        }
        return outcomes
    }

    static func parseSinglePhoto(
        content: String,
        validCandidateIDs: Set<String>
    ) throws -> ContactSheetCellOutcome {
        let jsonStr = AIClient.extractJSONObjectString(from: content)
        guard let data = jsonStr.data(using: .utf8) else {
            throw AIClientError.invalidResponse
        }
        let normalizedValidIDs = Set(validCandidateIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })

        if let envelope = try? JSONDecoder().decode(ResponseEnvelope.self, from: data),
           let matches = envelope.matches, !matches.isEmpty {
            if matches.count > 1 {
                return .invalidDuplicateCell(cell: 1)
            }
            return evaluateSingleMatch(matches[0], cell: 1, normalizedValidIDs: normalizedValidIDs)
        }

        guard let single = try? JSONDecoder().decode(RawMatch.self, from: data) else {
            throw AIClientError.invalidResponse
        }
        // 确保不是空对象 `{}`
        if single.candidateID == nil && single.abstain == nil && single.reason == nil {
            throw AIClientError.invalidResponse
        }
        return evaluateSingleMatch(single, cell: 1, normalizedValidIDs: normalizedValidIDs)
    }

    private static func evaluateSingleMatch(
        _ raw: RawMatch,
        cell: Int,
        normalizedValidIDs: Set<String>
    ) -> ContactSheetCellOutcome {
        let cleanReason = raw.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clampedConfidence: Double? = raw.confidence.map { min(1.0, max(0.0, $0)) }
        let needsSingle = raw.needsSingleCheck ?? false

        let rawIDTrimmed = raw.candidateID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let upperID = rawIDTrimmed.uppercased()
        let isEmptyOrAbstainToken = upperID.isEmpty || upperID == "NONE" || upperID == "ABSTAIN" || upperID == "NULL" || upperID == "N/A"

        if raw.abstain == true || isEmptyOrAbstainToken {
            let reason = cleanReason.isEmpty
                ? L10n.t("模型选择弃权（无法确认单品或存在多种可能）", "Model abstained (uncertain or multiple items)")
                : cleanReason
            return .abstained(reason: reason, confidence: clampedConfidence, needsSingleCheck: needsSingle)
        }

        guard normalizedValidIDs.contains(upperID) else {
            return .invalidOutOfBoundsID(cell: cell, rawID: rawIDTrimmed)
        }

        let reason = cleanReason.isEmpty
            ? L10n.t("命中候选 \(upperID)（请人工核对细节）", "Matched \(upperID) (please verify)")
            : cleanReason
        return .matched(candidateID: upperID, reason: reason, confidence: clampedConfidence, needsSingleCheck: needsSingle)
    }
}

// MARK: - 5. 队列调度引擎（并发固定 = 1、限流按服务端提示退避、超时拆小、支持暂停与重启续跑）

@MainActor
final class PhotoInboxMatcherEngine: ObservableObject {
    @Published var state: PhotoInboxState
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isSingleReevaluatingID: String? = nil
    @Published private(set) var liveStatusText: String = ""
    @Published private(set) var lastFatalErrorMessage: String? = nil

    let service: PhotoInboxService
    private let aiClient: AIClient
    private let sleepAction: @Sendable (TimeInterval) async throws -> Void
    private let ocrProvider: @Sendable (Data) async -> [String]

    let maxBatchSize: Int
    let maxRateLimitRetries: Int
    let maxTimeoutRetries: Int

    private var runTask: Task<Void, Never>? = nil
    private var sleepTask: Task<Void, Error>? = nil
    private var pauseRequested: Bool = false

    init(
        service: PhotoInboxService,
        aiClient: AIClient = AIClient(),
        maxBatchSize: Int = 6,
        maxRateLimitRetries: Int = 3,
        maxTimeoutRetries: Int = 3,
        sleepAction: (@Sendable (TimeInterval) async throws -> Void)? = nil,
        ocrProvider: (@Sendable (Data) async -> [String])? = nil
    ) {
        self.service = service
        self.aiClient = aiClient
        self.maxBatchSize = max(1, min(6, maxBatchSize))
        self.maxRateLimitRetries = max(0, maxRateLimitRetries)
        self.maxTimeoutRetries = max(0, maxTimeoutRetries)
        self.sleepAction = sleepAction ?? { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0.05, seconds) * 1_000_000_000))
        }
        self.ocrProvider = ocrProvider ?? { data in
            await Task.detached(priority: .utility) {
                LocalGearOCRMatcher.recognizeText(in: data)
            }.value
        }
        self.state = service.loadState()
    }

    func reloadFromDisk() {
        state = service.loadState()
    }

    func persistState() {
        try? service.saveState(state)
    }

    // MARK: - 队列操作

    @discardableResult
    func scanInbox() -> PhotoInboxScanSummary {
        do {
            let summary = try service.scanInboxDirectory(into: &state)
            return summary
        } catch {
            lastFatalErrorMessage = error.localizedDescription
            return PhotoInboxScanSummary()
        }
    }

    @discardableResult
    func enqueueFileURLs(_ urls: [URL], sourceKind: PhotoInboxSourceKind = .dropped) -> PhotoInboxScanSummary {
        do {
            return try service.enqueueFiles(urls, sourceKind: sourceKind, into: &state)
        } catch {
            lastFatalErrorMessage = error.localizedDescription
            return PhotoInboxScanSummary(failedCount: urls.count)
        }
    }

    @discardableResult
    func enqueueImageData(_ payloads: [(name: String, data: Data)]) -> PhotoInboxScanSummary {
        do {
            return try service.enqueueImageData(payloads, into: &state)
        } catch {
            lastFatalErrorMessage = error.localizedDescription
            return PhotoInboxScanSummary(failedCount: payloads.count)
        }
    }

    func selectGear(_ gear: GearItem, forItemID id: String, autoConfirm: Bool = true) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        state.items[idx].manualSelection = PhotoInboxTargetSelection.from(item: gear)
        state.items[idx].errorMessage = nil
        if autoConfirm && state.items[idx].status != .archived && state.items[idx].status != .boundPendingArchive {
            state.items[idx].status = .confirmed
        }
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
    }

    func confirmItem(id: String) -> Bool {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return false }
        guard state.items[idx].effectiveSelection != nil else { return false }
        guard state.items[idx].status != .archived && state.items[idx].status != .boundPendingArchive else { return false }
        state.items[idx].status = .confirmed
        state.items[idx].errorMessage = nil
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
        return true
    }

    func markSkipped(id: String) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        guard state.items[idx].status != .archived && state.items[idx].status != .boundPendingArchive else { return }
        state.items[idx].status = .skipped
        state.items[idx].errorMessage = nil
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
    }

    func restoreToReview(id: String) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        guard state.items[idx].status == .skipped || state.items[idx].status == .confirmed || state.items[idx].status == .failed else { return }
        state.items[idx].status = state.items[idx].suggestion == nil ? .pending : .needsReview
        state.items[idx].errorMessage = nil
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
    }

    func setReplaceExistingCover(_ replace: Bool, forItemID id: String) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        state.items[idx].replaceExistingCover = replace
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
    }

    func removeQueueItem(id: String) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        // 已绑定·待归档项不允许静默删除以免忘记归档（需显式确认保持原位或重试归档）
        guard state.items[idx].status != .boundPendingArchive else { return }
        state.items.remove(at: idx)
        persistState()
        service.cleanupUnusedStagedCopies(keepingActiveItems: state.items)
    }

    func clearFinishedItems() {
        state.items.removeAll { $0.status == .archived || $0.status == .skipped }
        persistState()
        service.cleanupUnusedStagedCopies(keepingActiveItems: state.items)
    }

    func acknowledgeArchiveSkipped(id: String) {
        guard let idx = state.items.firstIndex(where: { $0.id == id }),
              state.items[idx].status == .boundPendingArchive else { return }
        state.items[idx].status = .archived
        state.items[idx].errorMessage = nil
        state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
        persistState()
        service.cleanupUnusedStagedCopies(keepingActiveItems: state.items)
    }

    // MARK: - 暂停与终止

    func pause() {
        guard isRunning else { return }
        pauseRequested = true
        isPaused = true
        sleepTask?.cancel()
        liveStatusText = L10n.t("已暂停，停止派发新批次（已完成结果可直接核对）", "Paused — no new batches will be dispatched; completed results remain reviewable.")
    }

    func cancelAndResetInFlight() {
        pauseRequested = true
        sleepTask?.cancel()
        runTask?.cancel()
        runTask = nil
        isRunning = false
        var changed = false
        for idx in state.items.indices where state.items[idx].status == .recognizing {
            state.items[idx].status = .pending
            changed = true
        }
        if changed {
            persistState()
        }
    }

    // MARK: - 启动识别（并发固定 = 1）

    func startRecognition(
        allGearItems: [GearItem],
        photoAttachments: PhotoAttachments?,
        aiConfig: AIConfig,
        includeFailed: Bool = true
    ) {
        guard !isRunning else { return }
        pauseRequested = false
        isPaused = false
        lastFatalErrorMessage = nil

        if includeFailed {
            var resetAny = false
            for idx in state.items.indices where state.items[idx].status == .failed {
                state.items[idx].status = .pending
                state.items[idx].errorMessage = nil
                resetAny = true
            }
            if resetAny { persistState() }
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runRecognitionPipeline(
                allGearItems: allGearItems,
                photoAttachments: photoAttachments,
                aiConfig: aiConfig
            )
        }
        runTask = task
    }

    func waitUntilIdle() async {
        await runTask?.value
    }

    private func runRecognitionPipeline(
        allGearItems: [GearItem],
        photoAttachments: PhotoAttachments?,
        aiConfig: AIConfig
    ) async {
        isRunning = true
        defer {
            isRunning = false
            runTask = nil
            for idx in state.items.indices where state.items[idx].status == .recognizing {
                state.items[idx].status = .pending
            }
            persistState()
        }

        // 阶段 A：本地 Vision OCR 初筛（严格顺序执行）
        var ocrHintsByItemID: [String: LocalOCRMatchOutcome] = [:]
        let initialPendingIDs = state.items.filter { $0.status == .pending }.map(\.id)
        var remainingForAI: [String] = []

        for (offset, itemID) in initialPendingIDs.enumerated() {
            if pauseRequested || Task.isCancelled {
                isPaused = true
                liveStatusText = L10n.t("已暂停（已完成项可直接复核）", "Paused (completed items are ready for review)")
                return
            }
            guard let idx = state.items.firstIndex(where: { $0.id == itemID }),
                  state.items[idx].status == .pending else { continue }

            liveStatusText = L10n.t(
                "本地 OCR 初筛 (\(offset + 1)/\(initialPendingIDs.count))：\(state.items[idx].originalFilename)",
                "Local OCR (\(offset + 1)/\(initialPendingIDs.count)): \(state.items[idx].originalFilename)"
            )
            state.items[idx].status = .recognizing

            let hash = state.items[idx].managedPhotoHash
            guard let imageData = try? service.managedPhotoData(hash: hash) else {
                state.items[idx].status = .failed
                state.items[idx].errorMessage = L10n.t("受管照片副本缺失，请重新导入", "Managed photo copy missing")
                state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
                persistState()
                continue
            }

            let ocrLines = await ocrProvider(imageData)
            if pauseRequested || Task.isCancelled {
                state.items[idx].status = .pending
                isPaused = true
                persistState()
                return
            }

            let outcome = LocalGearOCRMatcher.match(ocrLines: ocrLines, against: allGearItems)
            ocrHintsByItemID[itemID] = outcome

            if let hit = outcome.uniqueMatch {
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: .localOCR,
                    target: PhotoInboxTargetSelection.from(item: hit.item),
                    reason: hit.evidence,
                    confidence: hit.confidence,
                    isAbstain: false,
                    needsSingleCheck: false,
                    ocrSnippets: outcome.ocrSnippets
                )
                state.items[idx].status = .needsReview
                state.items[idx].errorMessage = nil
                state.items[idx].updatedAt = SyncTimestamp.nowISO8601()
                persistState()
            } else {
                // 保存 OCR 片段供联系表排序参考，保持 `.pending` 进入 AI 批次
                if !outcome.ocrSnippets.isEmpty {
                    state.items[idx].suggestion = PhotoInboxSuggestion(
                        source: .localOCR,
                        target: nil,
                        reason: L10n.t("本地文字提取完成，待联系表识别", "Local OCR extracted; queued for contact sheet"),
                        confidence: nil,
                        isAbstain: true,
                        needsSingleCheck: false,
                        ocrSnippets: outcome.ocrSnippets
                    )
                }
                state.items[idx].status = .pending
                remainingForAI.append(itemID)
            }
        }

        guard !remainingForAI.isEmpty else {
            liveStatusText = L10n.t("本地初筛已完成，所有图片已就绪等待人工复核", "Local OCR complete — all items ready for review")
            return
        }

        // 若未配置 AI，无缝转入手工配图流程
        guard aiConfig.isReady else {
            let nowISO = SyncTimestamp.nowISO8601()
            for itemID in remainingForAI {
                guard let idx = state.items.firstIndex(where: { $0.id == itemID }),
                      state.items[idx].status == .pending else { continue }
                let snippets = ocrHintsByItemID[itemID]?.ocrSnippets ?? []
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: .localOCR,
                    target: nil,
                    reason: L10n.t("未配置 AI 视觉接口，请直接在右侧手动选择目标器材", "AI API not configured; select target gear manually on the right."),
                    confidence: nil,
                    isAbstain: true,
                    needsSingleCheck: false,
                    ocrSnippets: snippets
                )
                state.items[idx].status = .needsReview
                state.items[idx].updatedAt = nowISO
            }
            persistState()
            liveStatusText = L10n.t("未配置 AI 接口：已完成本地初筛，其余已转入人工配图", "AI not configured: local OCR done; remaining items ready for manual matching")
            return
        }

        // 阶段 B：2×3 编号联系表 AI 批次识别（并发严格为 1）
        struct BatchJob {
            var itemIDs: [String]
            var rateLimitRetries: Int = 0
            var timeoutRetries: Int = 0
            var parseRetries: Int = 0
        }

        var queue: [BatchJob] = []
        var cursor = 0
        while cursor < remainingForAI.count {
            let end = min(cursor + maxBatchSize, remainingForAI.count)
            queue.append(BatchJob(itemIDs: Array(remainingForAI[cursor..<end])))
            cursor = end
        }

        var completedBatches = 0

        while !queue.isEmpty {
            if pauseRequested || Task.isCancelled {
                isPaused = true
                liveStatusText = L10n.t("已暂停，停止派发新批次（已完成结果可直接核对）", "Paused — stopped dispatching new batches")
                persistState()
                return
            }

            let job = queue.removeFirst()
            let activeIDs = job.itemIDs.filter { id in
                state.items.first(where: { $0.id == id })?.status == .pending
            }
            guard !activeIDs.isEmpty else { continue }

            for id in activeIDs {
                if let idx = state.items.firstIndex(where: { $0.id == id }) {
                    state.items[idx].status = .recognizing
                }
            }

            liveStatusText = L10n.t(
                "正在识别联系表批次（\(activeIDs.count) 张，剩余队列 \(queue.count) 批）...",
                "Recognizing contact-sheet batch (\(activeIDs.count) photos, \(queue.count) batches left)..."
            )

            // 准备该批图片、OCR 线索与候选短 ID
            var cells: [ContactSheetCellInput] = []
            var cellToItemID: [Int: String] = [:]
            var prioritizedGearIDs: [String] = []
            var preferredCategories: Set<GearCategory> = []

            for id in activeIDs {
                guard let idx = state.items.firstIndex(where: { $0.id == id }) else { continue }
                do {
                    let data = try service.managedPhotoData(hash: state.items[idx].managedPhotoHash)
                    let cellNum = cells.count + 1
                    cells.append(ContactSheetCellInput(cellNumber: cellNum, itemID: id, imageData: data))
                    cellToItemID[cellNum] = id
                    if let hint = ocrHintsByItemID[id] {
                        prioritizedGearIDs.append(contentsOf: hint.rankedRelevantIDs)
                        preferredCategories.formUnion(hint.inferredCategories)
                    }
                } catch {
                    state.items[idx].status = .failed
                    state.items[idx].errorMessage = L10n.t("受管照片副本缺失", "Managed photo missing")
                }
            }

            guard !cells.isEmpty else {
                persistState()
                continue
            }

            let candidates = CandidateShortListBuilder.build(
                allItems: allGearItems,
                prioritizedIDs: prioritizedGearIDs,
                preferredCategories: preferredCategories,
                photoAttachments: photoAttachments
            )
            let candidateByShortID: [String: GearItem] = Dictionary(
                uniqueKeysWithValues: candidates.map { ($0.shortID.uppercased(), $0.item) }
            )

            let sheet: RenderedContactSheet
            do {
                sheet = try await Task.detached(priority: .userInitiated) {
                    try ContactSheetBuilder.render(cells: cells)
                }.value
            } catch {
                markBatchFailed(activeIDs, message: L10n.t("生成联系表失败：\(error.localizedDescription)", "Failed to render contact sheet: \(error.localizedDescription)"))
                continue
            }

            let (systemPrompt, userPrompt) = Self.buildContactSheetPrompts(
                cellCount: cells.count,
                candidatesText: CandidateShortListBuilder.formatPromptLines(candidates),
                ocrContextLines: cells.compactMap { cell in
                    let snippets = ocrHintsByItemID[cell.itemID]?.ocrSnippets ?? []
                    guard !snippets.isEmpty else { return nil }
                    return "#\(cell.cellNumber): \(snippets.prefix(4).joined(separator: " / "))"
                }
            )

            do {
                let response = try await aiClient.chatCompletion(
                    system: systemPrompt,
                    user: userPrompt,
                    imageDataURL: sheet.dataURL,
                    config: aiConfig,
                    useWebSearch: false,
                    useAuditTimeout: false,
                    maxTokens: 1200,
                    temperature: 0.1
                )

                let outcomes = try ContactSheetResponseParser.parse(
                    content: response.content,
                    expectedCells: cells.map(\.cellNumber),
                    validCandidateIDs: Set(candidateByShortID.keys)
                )

                applyOutcomes(
                    outcomes,
                    cellToItemID: cellToItemID,
                    candidateByShortID: candidateByShortID,
                    source: .aiContactSheet,
                    ocrHintsByItemID: ocrHintsByItemID
                )
                completedBatches += 1
                persistState()
            } catch let clientErr as AIClientError {
                switch clientErr {
                case .cancelled:
                    revertBatchToPending(activeIDs)
                    isPaused = true
                    persistState()
                    return

                case .visionNotSupported:
                    markBatchFailed(activeIDs, message: clientErr.localizedDescription)
                    lastFatalErrorMessage = clientErr.localizedDescription
                    liveStatusText = clientErr.localizedDescription
                    return

                case .httpError(let status, _, _) where status == 401 || status == 403:
                    markBatchFailed(activeIDs, message: clientErr.localizedDescription)
                    lastFatalErrorMessage = clientErr.localizedDescription
                    liveStatusText = clientErr.localizedDescription
                    return

                case .httpError(429, _, _):
                    revertBatchToPending(activeIDs)
                    if job.rateLimitRetries < maxRateLimitRetries {
                        let delay = clientErr.retryAfterDelay ?? pow(2.0, Double(job.rateLimitRetries + 1))
                        liveStatusText = L10n.t(
                            "触发限流 (429)，按服务端提示退避 \(Int(ceil(delay))) 秒后重试...",
                            "Rate limited (429) — backing off \(Int(ceil(delay)))s before retry..."
                        )
                        let slept = await interruptibleSleep(seconds: delay)
                        if !slept || pauseRequested || Task.isCancelled {
                            isPaused = true
                            persistState()
                            return
                        }
                        var retryJob = job
                        retryJob.itemIDs = activeIDs
                        retryJob.rateLimitRetries += 1
                        queue.insert(retryJob, at: 0)
                    } else {
                        markBatchFailed(activeIDs, message: L10n.t("连续触发限流达到重试上限：\(clientErr.localizedDescription)", "Rate limit retry cap reached: \(clientErr.localizedDescription)"))
                    }

                case _ where clientErr.isTimeoutError || isTransientServerError(clientErr):
                    revertBatchToPending(activeIDs)
                    if job.timeoutRetries < maxTimeoutRetries {
                        if activeIDs.count > 1 {
                            let mid = activeIDs.count / 2
                            let left = Array(activeIDs[..<mid])
                            let right = Array(activeIDs[mid...])
                            liveStatusText = L10n.t(
                                "批次超时，自动拆分为 \(left.count)+\(right.count) 张重试...",
                                "Batch timed out — splitting into \(left.count)+\(right.count) photos..."
                            )
                            queue.insert(BatchJob(itemIDs: right, rateLimitRetries: job.rateLimitRetries, timeoutRetries: job.timeoutRetries + 1, parseRetries: job.parseRetries), at: 0)
                            queue.insert(BatchJob(itemIDs: left, rateLimitRetries: job.rateLimitRetries, timeoutRetries: job.timeoutRetries + 1, parseRetries: job.parseRetries), at: 0)
                        } else {
                            let delay = Double(job.timeoutRetries + 1) * 1.5
                            let slept = await interruptibleSleep(seconds: delay)
                            if !slept || pauseRequested || Task.isCancelled {
                                isPaused = true
                                persistState()
                                return
                            }
                            var retryJob = job
                            retryJob.itemIDs = activeIDs
                            retryJob.timeoutRetries += 1
                            queue.insert(retryJob, at: 0)
                        }
                    } else {
                        markBatchFailed(activeIDs, message: L10n.t("批次识别超时且已达重试上限：\(clientErr.localizedDescription)", "Timed out after retry cap: \(clientErr.localizedDescription)"))
                    }

                case .invalidResponse:
                    revertBatchToPending(activeIDs)
                    if activeIDs.count > 1 && job.parseRetries < 1 {
                        let mid = activeIDs.count / 2
                        let left = Array(activeIDs[..<mid])
                        let right = Array(activeIDs[mid...])
                        queue.insert(BatchJob(itemIDs: right, rateLimitRetries: job.rateLimitRetries, timeoutRetries: job.timeoutRetries, parseRetries: job.parseRetries + 1), at: 0)
                        queue.insert(BatchJob(itemIDs: left, rateLimitRetries: job.rateLimitRetries, timeoutRetries: job.timeoutRetries, parseRetries: job.parseRetries + 1), at: 0)
                    } else {
                        markBatchFailed(activeIDs, message: clientErr.localizedDescription)
                    }

                default:
                    markBatchFailed(activeIDs, message: clientErr.localizedDescription)
                }
            } catch {
                markBatchFailed(activeIDs, message: error.localizedDescription)
            }
        }

        liveStatusText = L10n.t(
            "识别队列处理完成（共完成 \(completedBatches) 个联系表批次），请人工核对后提交",
            "Recognition finished (\(completedBatches) contact-sheet batch(es)) — review and commit."
        )
    }

    // MARK: - 按需单图复判

    func reevaluateSingleItem(
        id: String,
        allGearItems: [GearItem],
        photoAttachments: PhotoAttachments?,
        aiConfig: AIConfig
    ) async {
        guard isSingleReevaluatingID == nil else { return }
        guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return }
        guard aiConfig.isReady else {
            state.items[idx].errorMessage = AIClientError.apiNotEnabled.localizedDescription
            persistState()
            return
        }

        let previousStatus = state.items[idx].status
        isSingleReevaluatingID = id
        state.items[idx].status = .recognizing
        state.items[idx].errorMessage = nil
        defer {
            isSingleReevaluatingID = nil
            if let cur = state.items.firstIndex(where: { $0.id == id }),
               state.items[cur].status == .recognizing {
                state.items[cur].status = previousStatus == .pending ? .needsReview : previousStatus
            }
            persistState()
        }

        let hash = state.items[idx].managedPhotoHash
        guard let rawData = try? service.managedPhotoData(hash: hash),
              let nsImage = NSImage(data: rawData),
              let dataURL = SOTDPhotoCompressor.compressToJPEGDataURL(image: nsImage, maxLongEdge: 1280, quality: 0.84) else {
            state.items[idx].status = .failed
            state.items[idx].errorMessage = L10n.t("无法读取照片进行单图复判", "Could not load photo for single-image check")
            return
        }

        let existingTargetID = state.items[idx].effectiveSelection?.gearID
        let existingCategory = state.items[idx].effectiveSelection?.category
        let ocrSnippets = state.items[idx].suggestion?.ocrSnippets ?? []
        let ocrHint = LocalGearOCRMatcher.match(ocrLines: ocrSnippets, against: allGearItems)

        var prioritized = ocrHint.rankedRelevantIDs
        if let existingTargetID {
            prioritized.insert(existingTargetID, at: 0)
        }
        var prefCats = ocrHint.inferredCategories
        if let existingCategory { prefCats.insert(existingCategory) }

        let candidates = CandidateShortListBuilder.build(
            allItems: allGearItems,
            prioritizedIDs: prioritized,
            preferredCategories: prefCats,
            photoAttachments: photoAttachments
        )
        let candidateByShortID: [String: GearItem] = Dictionary(
            uniqueKeysWithValues: candidates.map { ($0.shortID.uppercased(), $0.item) }
        )

        let (systemPrompt, userPrompt) = Self.buildSinglePhotoPrompts(
            candidatesText: CandidateShortListBuilder.formatPromptLines(candidates),
            ocrSnippets: ocrSnippets
        )

        do {
            let response = try await aiClient.chatCompletion(
                system: systemPrompt,
                user: userPrompt,
                imageDataURL: dataURL,
                config: aiConfig,
                useWebSearch: false,
                useAuditTimeout: false,
                maxTokens: 600,
                temperature: 0.1
            )

            let outcome = try ContactSheetResponseParser.parseSinglePhoto(
                content: response.content,
                validCandidateIDs: Set(candidateByShortID.keys)
            )

            applyOutcomes(
                [1: outcome],
                cellToItemID: [1: id],
                candidateByShortID: candidateByShortID,
                source: .aiSingleImage,
                ocrHintsByItemID: [id: ocrHint]
            )
            // 单图复判刷新建议，清除旧的手动覆盖让用户重新确认
            if let cur = state.items.firstIndex(where: { $0.id == id }) {
                state.items[cur].manualSelection = nil
            }
        } catch {
            if let cur = state.items.firstIndex(where: { $0.id == id }) {
                state.items[cur].status = .needsReview
                state.items[cur].errorMessage = L10n.t("单图复判失败：\(error.localizedDescription)", "Single-photo check failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - 内部辅助方法

    private func applyOutcomes(
        _ outcomes: [Int: ContactSheetCellOutcome],
        cellToItemID: [Int: String],
        candidateByShortID: [String: GearItem],
        source: PhotoInboxMatchSource,
        ocrHintsByItemID: [String: LocalOCRMatchOutcome]
    ) {
        let nowISO = SyncTimestamp.nowISO8601()
        for (cellNum, itemID) in cellToItemID {
            guard let idx = state.items.firstIndex(where: { $0.id == itemID }) else { continue }
            let snippets = ocrHintsByItemID[itemID]?.ocrSnippets ?? state.items[idx].suggestion?.ocrSnippets ?? []
            let outcome = outcomes[cellNum] ?? .invalidMissingCell(cell: cellNum)

            switch outcome {
            case .matched(let candidateID, let reason, let confidence, let needsSingleCheck):
                if let gear = candidateByShortID[candidateID.uppercased()] {
                    state.items[idx].suggestion = PhotoInboxSuggestion(
                        source: source,
                        target: PhotoInboxTargetSelection.from(item: gear),
                        reason: reason,
                        confidence: confidence,
                        isAbstain: false,
                        needsSingleCheck: needsSingleCheck,
                        ocrSnippets: snippets
                    )
                    state.items[idx].errorMessage = nil
                } else {
                    state.items[idx].suggestion = PhotoInboxSuggestion(
                        source: source,
                        target: nil,
                        reason: L10n.t("模型返回越界候选 ID（\(candidateID)），已留待人工复核", "Model returned out-of-bounds candidate ID (\(candidateID)); review manually"),
                        confidence: nil,
                        isAbstain: true,
                        needsSingleCheck: true,
                        ocrSnippets: snippets
                    )
                    state.items[idx].errorMessage = L10n.t("越界候选 ID：\(candidateID)", "Out-of-bounds candidate ID: \(candidateID)")
                }

            case .abstained(let reason, let confidence, let needsSingleCheck):
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: source,
                    target: nil,
                    reason: reason,
                    confidence: confidence,
                    isAbstain: true,
                    needsSingleCheck: needsSingleCheck,
                    ocrSnippets: snippets
                )
                state.items[idx].errorMessage = nil

            case .invalidDuplicateCell(let cell):
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: source,
                    target: nil,
                    reason: L10n.t("联系表响应中格号 #\(cell) 重复出现，已按规则留待人工复核", "Duplicate cell #\(cell) in response; left for manual review"),
                    confidence: nil,
                    isAbstain: true,
                    needsSingleCheck: true,
                    ocrSnippets: snippets
                )
                state.items[idx].errorMessage = L10n.t("重复格号 #\(cell)", "Duplicate cell #\(cell)")

            case .invalidMissingCell(let cell):
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: source,
                    target: nil,
                    reason: L10n.t("联系表响应漏答格号 #\(cell)，已留待人工复核", "Missing cell #\(cell) in response; left for manual review"),
                    confidence: nil,
                    isAbstain: true,
                    needsSingleCheck: true,
                    ocrSnippets: snippets
                )
                state.items[idx].errorMessage = L10n.t("漏答格号 #\(cell)", "Missing cell #\(cell)")

            case .invalidOutOfBoundsID(let cell, let rawID):
                state.items[idx].suggestion = PhotoInboxSuggestion(
                    source: source,
                    target: nil,
                    reason: L10n.t("格号 #\(cell) 返回了不在候选列表内的 ID「\(rawID)」，已留待人工复核", "Cell #\(cell) returned unknown ID \"\(rawID)\"; left for manual review"),
                    confidence: nil,
                    isAbstain: true,
                    needsSingleCheck: true,
                    ocrSnippets: snippets
                )
                state.items[idx].errorMessage = L10n.t("越界候选 ID：\(rawID)", "Out-of-bounds candidate ID: \(rawID)")
            }

            state.items[idx].status = .needsReview
            state.items[idx].updatedAt = nowISO
        }
    }

    private func revertBatchToPending(_ itemIDs: [String]) {
        for id in itemIDs {
            if let idx = state.items.firstIndex(where: { $0.id == id }),
               state.items[idx].status == .recognizing {
                state.items[idx].status = .pending
            }
        }
    }

    private func markBatchFailed(_ itemIDs: [String], message: String) {
        let nowISO = SyncTimestamp.nowISO8601()
        for id in itemIDs {
            if let idx = state.items.firstIndex(where: { $0.id == id }) {
                state.items[idx].status = .failed
                state.items[idx].errorMessage = message
                state.items[idx].updatedAt = nowISO
            }
        }
        persistState()
    }

    private func isTransientServerError(_ error: AIClientError) -> Bool {
        if case .httpError(let status, _, _) = error {
            return status == 502 || status == 503 || status == 504
        }
        return false
    }

    private func interruptibleSleep(seconds: TimeInterval) async -> Bool {
        let action = sleepAction
        let task = Task {
            try await action(seconds)
        }
        sleepTask = task
        defer { sleepTask = nil }
        do {
            try await task.value
            return !pauseRequested && !Task.isCancelled
        } catch {
            return false
        }
    }

    // MARK: - Prompt 构造

    static func buildContactSheetPrompts(
        cellCount: Int,
        candidatesText: String,
        ocrContextLines: [String]
    ) -> (system: String, user: String) {
        let system = """
        You are an expert wet shaving gear identifier.
        The user provides a numbered contact sheet containing \(cellCount) photo cells labeled #1 through #\(cellCount), plus a closed list of candidate gear items with short IDs (G1, G2, ...).
        Rules:
        1. Return STRICT JSON only, no markdown commentary.
        2. Output an entry for EVERY cell from 1 to \(cellCount) exactly once. Never duplicate or omit a cell number.
        3. ONLY use candidate_id values from the provided list. Never invent IDs.
        4. If a photo shows multiple distinct gear items (e.g. a full SOTD group photo), if the label is too small/blurry, or if close variants (like different razor gaps or materials) cannot be told apart visually, set "abstain": true, "candidate_id": null, and "needs_single_check": true.
        5. Always provide concise visible evidence in "reason" (e.g. printed text, logo, handle shape, baseplate stamping).
        6. "confidence" (0.0-1.0) is advisory only for sorting.
        JSON schema:
        {"matches":[{"cell":1,"candidate_id":"G12","abstain":false,"reason":"visible evidence","confidence":0.88,"needs_single_check":false}]}
        """

        var userParts: [String] = [
            "Identify cells #1 through #\(cellCount) in this contact sheet against the following candidate gear library (format: ID | Category | Brand | Model | Specs):",
            candidatesText
        ]
        if !ocrContextLines.isEmpty {
            userParts.append("Local OCR hints extracted per cell:\n" + ocrContextLines.joined(separator: "\n"))
        }
        userParts.append("Return strict JSON matching the schema.")
        return (system, userParts.joined(separator: "\n\n"))
    }

    static func buildSinglePhotoPrompts(
        candidatesText: String,
        ocrSnippets: [String]
    ) -> (system: String, user: String) {
        let system = """
        You are an expert wet shaving gear identifier performing a focused high-resolution single-photo review.
        Match this single photo against the closed candidate list (short IDs G1, G2, ...).
        Rules:
        1. Return STRICT JSON only.
        2. ONLY choose a candidate_id from the provided list. Never invent IDs.
        3. If the photo contains multiple distinct gear items (non-single item) or cannot be confidently distinguished from another variant, set "abstain": true and "candidate_id": null.
        4. Provide concise visible evidence in "reason".
        JSON schema:
        {"candidate_id":"G12","abstain":false,"reason":"visible evidence","confidence":0.91}
        """

        var userParts: [String] = [
            "Candidate gear list (ID | Category | Brand | Model | Specs):",
            candidatesText
        ]
        if !ocrSnippets.isEmpty {
            userParts.append("Local OCR hints: " + ocrSnippets.prefix(6).joined(separator: " / "))
        }
        userParts.append("Return strict JSON matching the schema.")
        return (system, userParts.joined(separator: "\n\n"))
    }
}
