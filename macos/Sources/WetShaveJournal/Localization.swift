import Foundation

// MARK: - 多语言支持（跟随系统 + 手动切换，底层 journal.json 持久化键不变）

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

enum L10n {
    static var currentLanguage: AppLanguage = .system

    static var isEnglish: Bool {
        switch currentLanguage {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return !preferred.hasPrefix("zh")
        }
    }

    static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    static func brandDisplay(_ raw: String) -> String {
        guard isEnglish else { return raw }
        switch raw {
        case "仿刀": return "Clone"
        case "品牌未注明", "无品牌": return "Unknown Brand"
        default: return raw
        }
    }

    static func materialDisplay(_ raw: String) -> String {
        materialDisplay(raw, isEnglish: isEnglish)
    }

    static func materialDisplay(_ raw: String, isEnglish: Bool) -> String {
        guard isEnglish else { return raw }
        switch raw {
        case "不锈钢": return "Stainless Steel"
        case "钛合金": return "Titanium"
        case "黄铜": return "Brass"
        case "红铜": return "Copper"
        case "青铜": return "Bronze"
        case "磷青铜": return "Phosphor Bronze"
        case "铝合金": return "Aluminum"
        case "锌合金": return "Zamak"
        default: return raw
        }
    }

    static func handleTag(_ handleBrand: String) -> String {
        isEnglish ? "\(handleBrand) Handle" : "\(handleBrand) 柄"
    }

    static func latheringDisplay(_ raw: String) -> String {
        latheringDisplay(raw, isEnglish: isEnglish)
    }

    static func latheringDisplay(_ raw: String, isEnglish: Bool) -> String {
        switch raw {
        case "碗起": return isEnglish ? "Bowl Lather" : "碗起"
        case "脸起": return isEnglish ? "Face Lather" : "脸起"
        case "手起": return isEnglish ? "Hand Lather" : "手起"
        default: return raw
        }
    }

    static func loadingDisplay(_ raw: String) -> String {
        loadingDisplay(raw, isEnglish: isEnglish)
    }

    static func loadingDisplay(_ raw: String, isEnglish: Bool) -> String {
        switch raw {
        case "挖取": return isEnglish ? "Scoop" : "挖取"
        case "刷取": return isEnglish ? "Brush Load" : "刷取"
        case "涂抹", "涂取": return isEnglish ? "Apply" : "涂抹"
        default: return raw
        }
    }

    static func ordinal(_ n: Int) -> String {
        switch n % 100 {
        case 11, 12, 13: return "\(n)th"
        default:
            switch n % 10 {
            case 1: return "\(n)st"
            case 2: return "\(n)nd"
            case 3: return "\(n)rd"
            default: return "\(n)th"
            }
        }
    }

    static func gearUseOrdinal(_ number: Int) -> String {
        t("第 \(number) 次", "\(ordinal(number)) use")
    }

    static func gearUseDate(_ raw: String, relativeTo today: Date = Date()) -> String {
        guard let date = JournalDateFormatter.isoDay.date(from: raw) else { return raw }
        let calendar = Calendar(identifier: .gregorian)
        let includeYear = calendar.component(.year, from: date) != calendar.component(.year, from: today)
        if isEnglish {
            let concise = Date.FormatStyle().month(.abbreviated).day().locale(Locale(identifier: "en_US"))
            return date.formatted(includeYear ? concise.year() : concise)
        }
        let day = "\(calendar.component(.month, from: date)) 月 \(calendar.component(.day, from: date)) 日"
        return includeYear ? "\(calendar.component(.year, from: date)) 年 \(day)" : day
    }
}
