import Foundation

/// Only portable routine settings are copied. No photos, free text, blade count or razor-specific dial positions.
struct JournalDefaults {
    let source: JournalEntry
    let process: ParsedProcess

    init?(entries: [JournalEntry], on date: Date) {
        let day = JournalDateFormatter.isoDay.string(from: date)
        guard let source = entries.first(where: { !$0.date.isEmpty && $0.date <= day }) else { return nil }
        self.source = source
        var process = ProcessParser.parse(source.processText)
        process.note = ""
        process.passes = process.passes.map { PassStep(pass: $0.pass, setting: "") }
        self.process = process
    }
}
