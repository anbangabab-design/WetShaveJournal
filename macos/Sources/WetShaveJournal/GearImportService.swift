import Foundation

struct GearImportItem: Identifiable {
    let id: Int
    let category: GearCategory
    let rule: GearOverride
    let pending: Bool

    var identity: GearIdentity { GearIdentity(category: category, override: rule) }
}

struct GearImportPreview {
    var added: [GearImportItem] = []
    var skipped: [GearImportItem] = []
    var issues: [String] = []
    var count: Int { added.count + skipped.count + issues.count }
}

private struct ImportError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum GearImportService {
    typealias Fields = [String: String]
    static let csvTemplate = "category,brand,model,name,material,status,notes,soapBase,scentNotes\r\nrazor,Example,Model A,Example Model A,不锈钢,active,,,\r\n"
    static let jsonTemplate = """
    [{"category":"razor","brand":"Example","model":"Model A","name":"Example Model A","material":"不锈钢","status":"active"}]
    """

    static func preview(data: Data, fileExtension: String, existing: Set<GearIdentity>) throws -> GearImportPreview {
        let rows: [Result<Fields, Error>]
        switch fileExtension.lowercased() {
        case "json":
            let root = try JSONSerialization.jsonObject(with: data)
            let object = root as? [String: Any]
            guard let items = (root as? [Any]) ?? (object?["items"] as? [Any]) ?? (object?["gear"] as? [Any]) else {
                throw ImportError(L10n.t("需要器材数组或 items/gear 数组。", "Expected an array or an items/gear array."))
            }
            rows = items.map { item in
                guard let dict = item as? [String: Any] else {
                    return .failure(ImportError(L10n.t("需要器材对象", "Expected an item object")))
                }
                return .success(dict.compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue })
            }
        case "csv":
            guard let text = String(data: data, encoding: .utf8) else {
                throw ImportError(L10n.t("CSV 需要 UTF-8 编码。", "Expected UTF-8 CSV."))
            }
            rows = try csvRows(text)
        case "xml":
            let reader = GearXMLReader()
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            guard parser.parse() else { throw parser.parserError ?? ImportError("Invalid XML") }
            rows = reader.rows.map { .success($0) }
        default: throw ImportError(L10n.t("请选择 JSON、CSV 或 XML。", "Choose JSON, CSV or XML."))
        }
        var seen = existing
        var preview = GearImportPreview()
        for (index, row) in rows.enumerated() {
            do {
                let item = try decode(row.get(), id: index + 1)
                if seen.insert(item.identity).inserted { preview.added.append(item) }
                else { preview.skipped.append(item) }
            } catch {
                preview.issues.append("#\(index + 1) · \(error.localizedDescription)")
            }
        }
        return preview
    }

    private static func csvRows(_ text: String) throws -> [Result<Fields, Error>] {
        var records: [Result<[String], Error>] = []
        var cells: [String] = []
        var field = ""
        var quoted = false
        var closed = false
        var invalid = false
        func finishRow() {
            cells.append(field)
            if invalid || quoted {
                records.append(.failure(ImportError(L10n.t("引号格式无效", "Invalid quoting"))))
            } else if cells.count > 1 || !field.isEmpty {
                records.append(.success(cells))
            }
            cells = []
            field = ""
            invalid = false
            closed = false
            quoted = false
        }
        for c in text.drop(while: { $0 == "\u{feff}" }) {
            if c == "\"" {
                if quoted { quoted = false; closed = true }
                else if closed { field.append(c); quoted = true; closed = false }
                else if field.isEmpty { quoted = true }
                else { invalid = true }
            } else if quoted { field.append(c) }
            else if c == "," { cells.append(field); field = ""; closed = false }
            else if c.isNewline { finishRow() }
            else { if closed { invalid = true }; field.append(c) }
        }
        finishRow()
        guard let first = records.first else { throw ImportError(L10n.t("缺少 CSV 表头", "Missing CSV header")) }
        let headers = try first.get().map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard Set(headers).count == headers.count, headers.contains("category") || headers.contains("分类") else {
            throw ImportError(L10n.t("表头重复或缺少分类列", "Duplicate headers or missing category column"))
        }
        return records.dropFirst().map { record in
            record.flatMap { values in
                guard values.count == headers.count else {
                    return .failure(ImportError(L10n.t("列数与表头不符", "Column count differs from header")))
                }
                return .success(Dictionary(uniqueKeysWithValues: zip(headers, values)))
            }
        }
    }

    private static func decode(_ fields: Fields, id: Int) throws -> GearImportItem {
        var row = Fields()
        for (key, value) in fields {
            row[key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func value(_ keys: String...) -> String? {
            keys.compactMap { row[$0.lowercased()] }.first { !$0.isEmpty }
        }
        func flag(_ raw: String?) throws -> Bool {
            guard let raw else { return false }
            switch raw.lowercased() {
            case "true", "yes", "1", "是", "小样", "待确认": return true
            case "false", "no", "0", "否": return false
            default: throw ImportError(L10n.t("无法识别标记 \(raw)", "Unknown flag \(raw)"))
            }
        }
        func option<T: CaseIterable & RawRepresentable>(_ raw: String?, _ type: T.Type,
                                                       _ display: (T) -> String) throws -> T? where T.RawValue == String {
            guard let raw else { return nil }
            let key = GearKnowledgeBase.normalizeKey(raw)
            guard let match = T.allCases.first(where: { candidate in
                [candidate.rawValue, String(describing: candidate), display(candidate)].contains { GearKnowledgeBase.normalizeKey($0) == key }
            }) else { throw ImportError(L10n.t("无法识别选项 \(raw)", "Unknown option \(raw)")) }
            return match
        }

        guard let categoryText = value("category", "分类") else {
            throw ImportError(L10n.t("缺少分类", "Missing category"))
        }
        let aliases: [String: GearCategory] = ["剃须刀片": .blade, "须前产品": .preShave, "须后水/乳": .afterShave,
            "shaving brush": .brush, "shaving soap": .soap, "shaving bowl": .bowl, "post-shave": .afterShave,
            "pre-shave": .preShave, "aftershave": .afterShave]
        guard let category = try aliases[categoryText.lowercased()] ?? option(categoryText, GearCategory.self, { $0.singularName }) else {
            throw ImportError(L10n.t("缺少分类", "Missing category"))
        }
        let brand = value("brand", "品牌") ?? "品牌未注明"
        let model = value("model", "型号")
        guard let name = value("name", "名称", "完整名称") ?? model.map({ brand == "品牌未注明" ? $0 : "\(brand) \($0)" }) else {
            throw ImportError(L10n.t("缺少名称或型号", "Missing name or model"))
        }
        let statusText = value("status", "状态")
        let statusAliases: [String: GearStatus] = ["empty": .sold, "空瓶": .sold, "out of stock": .outOfStock, "in stock": .inStock]
        let status = try statusAliases[statusText?.lowercased() ?? ""] ?? option(statusText, GearStatus.self, { $0.displayName })
        let raw = try GearOverride(brand: brand, name: name, model: model,
            razorType: option(value("razorType","刀型"), RazorType.self, { $0.displayName }),
            isAdjustable: flag(value("isAdjustable","可调刀")), isSlant: flag(value("isSlant","Slant斜头")),
            material: value("material","材质","剃须刀材质"),
            plateType: option(value("plateType","底板","底板形制"), PlateType.self, { $0.displayName }),
            gapOrSpec: value("gapOrSpec","规格","刀隙/版本"),
            bladeType: option(value("bladeType","刀片类型"), BladeType.self, { $0.displayName }),
            handleBrand: value("handleBrand","刷柄品牌","手柄品牌"),
            brushMaterial: option(value("brushMaterial","刷毛","刷毛材质"), BrushMaterial.self, { $0.displayName }),
            badgerTreatment: option(value("badgerTreatment","獾毛处理"), BadgerTreatment.self, { $0.displayName }),
            badgerBand: option(value("badgerBand","獾毛段数"), BadgerBand.self, { $0.displayName }),
            soapBase: value("soapBase", "皂基"),
            scentNotes: value("scentNotes", "香调"),
            knotSize: value("knotSize","结径"),
            knotShape: option(value("knotShape","毛型"), BrushKnotShape.self, { $0.displayName }),
            isSample: flag(value("isSample","小样")),
            status: status, notes: value("notes","备注"))
        let rule = GearSanitizer.sanitizeOverride(raw, category: category)
        return try GearImportItem(id: id, category: category, rule: rule, pending: flag(value("pending","待确认")))
    }
}

private final class GearXMLReader: NSObject, XMLParserDelegate {
    var rows: [GearImportService.Fields] = []
    private var fields: GearImportService.Fields?
    private var child: String?
    private var buffer = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if fields == nil && name.lowercased() == "item" { fields = attributes }
        else if fields != nil { child = name; buffer = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if child != nil { buffer += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if child != nil { buffer += String(decoding: data, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name.lowercased() == "item", let fields {
            rows.append(fields)
            self.fields = nil
        } else if name == child {
            fields?[name] = buffer
            child = nil
        }
    }
}
