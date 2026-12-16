import Foundation

struct GearUsageReport {
    struct Row: Identifiable {
        let item: GearItem
        let monthCount: Int
        let change: Int
        let firstMonth: Bool
        let daysPerUse: Double
        var id: String { item.id }
    }

    let frequency: [Row]
    let monthly: [Row]
    let months: [String]

    init(catalog: GearCatalogSnapshot, category: GearCategory, month: String, today: Date) {
        let day = JournalDateFormatter.isoDay
        let monthFormat = JournalDateFormatter.monthKey
        let calendar = Calendar(identifier: .gregorian)
        let anchor = monthFormat.date(from: month) ?? today
        let previous = monthFormat.string(from: calendar.date(byAdding: .month, value: -1, to: anchor) ?? anchor)
        let cutoff = day.string(from: today)
        var available: Set<String> = [monthFormat.string(from: today), month]
        var rows = [Row]()
        for item in catalog.items(for: category) {
            let dates = catalog.usageHistory(for: item).map(\.date).filter { $0.count == 10 && $0 <= cutoff }
            guard let first = dates.min(), let start = day.date(from: first) else { continue }
            let elapsed =
                calendar.dateComponents(
                    [.day], from: calendar.startOfDay(for: start),
                    to: calendar.startOfDay(for: today)
                ).day ?? 0
            var count = 0
            var prior = 0
            for date in dates {
                let key = String(date.prefix(7))
                available.insert(key)
                if key == month { count += 1 }
                if key == previous { prior += 1 }
            }
            rows.append(
                Row(
                    item: item, monthCount: count, change: count - prior,
                    firstMonth: first.hasPrefix(month),
                    daysPerUse: Double(max(1, elapsed)) / Double(dates.count)))
        }
        months = available.sorted(by: >)
        frequency = rows.sorted {
            $0.daysPerUse == $1.daysPerUse ? $0.id < $1.id : $0.daysPerUse < $1.daysPerUse
        }
        monthly = rows.filter { $0.monthCount > 0 }.sorted {
            $0.monthCount == $1.monthCount ? $0.id < $1.id : $0.monthCount > $1.monthCount
        }
    }
}
