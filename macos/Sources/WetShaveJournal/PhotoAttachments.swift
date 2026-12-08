import Foundation

struct Revision: Codable, Comparable, Hashable {
    var counter: Int
    var deviceID: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.counter, lhs.deviceID) < (rhs.counter, rhs.deviceID)
    }

    static let localDeviceID: String = {
        let key = "WetShaveJournal.PhotoDeviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
}

enum PhotoState: String, Codable { case active, removed }
struct PhotoItemRecord: Codable, Hashable {
    var state: PhotoState
    var rev: Revision
}

struct PhotoCoverRecord: Codable, Hashable {
    var hash: String?
    var rev: Revision
}

struct PhotoSet: Codable, Hashable {
    var items: [String: PhotoItemRecord] = [:]
    var cover: PhotoCoverRecord?

    var activeHashes: [String] { items.keys.filter { items[$0]?.state == .active }.sorted() }
    var effectiveCover: String? {
        if let hash = cover?.hash, items[hash]?.state == .active { return hash }
        return activeHashes.first
    }
    var orderedActiveHashes: [String] {
        let active = activeHashes
        guard let coverHash = effectiveCover, let idx = active.firstIndex(of: coverHash) else {
            return active
        }
        var ordered = active
        ordered.remove(at: idx)
        ordered.insert(coverHash, at: 0)
        return ordered
    }

    func merged(with other: Self) -> Self {
        var result = self
        result.items.merge(other.items) { a, b in
            a.rev == b.rev ? (a.state == .removed ? a : b) : (a.rev > b.rev ? a : b)
        }
        if let next = other.cover {
            if let old = result.cover {
                if (next.rev, next.hash ?? "") > (old.rev, old.hash ?? "") { result.cover = next }
            } else { result.cover = next }
        }
        return result
    }
}

enum PhotoBindingState: String, Codable { case active, removed, merged }
struct PhotoBinding: Codable, Hashable {
    var category: GearCategory
    var rawKeys: [String]
    var state: PhotoBindingState = .active
    var mergedInto: String?
    var rev: Revision
}

struct GearPhotoGroup: Codable, Hashable {
    var photos: PhotoSet
    var binding: PhotoBinding
}

struct PhotoGroupChange: Codable, Hashable {
    var id: String
    var before: GearPhotoGroup
    var after: GearPhotoGroup
}

struct PhotoAttachmentPatch: Equatable {
    var addedHashes: [String] = []
    var removedHashes: [String] = []
    var coverHash: String? = nil

    var isEmpty: Bool {
        addedHashes.isEmpty && removedHashes.isEmpty && coverHash == nil
    }
}

struct PhotoAttachments: Codable, Hashable {
    var version = 1
    var entries: [String: PhotoSet] = [:]
    var gearGroups: [String: GearPhotoGroup] = [:]
    var isEmpty: Bool { entries.isEmpty && gearGroups.isEmpty }

    func nextRevision(deviceID: String = Revision.localDeviceID) -> Revision {
        var maxCounter = 0
        func visit(_ set: PhotoSet) {
            for item in set.items.values { maxCounter = max(maxCounter, item.rev.counter) }
            maxCounter = max(maxCounter, set.cover?.rev.counter ?? 0)
        }
        for set in entries.values { visit(set) }
        for group in gearGroups.values {
            visit(group.photos)
            maxCounter = max(maxCounter, group.binding.rev.counter)
        }
        return Revision(counter: maxCounter == Int.max ? Int.max : maxCounter + 1, deviceID: deviceID)
    }

    func merged(with other: Self) -> Self {
        var result = self
        result.entries.merge(other.entries) { $0.merged(with: $1) }
        result.gearGroups.merge(other.gearGroups) { a, b in
            GearPhotoGroup(photos: a.photos.merged(with: b.photos), binding: a.binding.rev >= b.binding.rev ? a.binding : b.binding)
        }
        result.forwardRedirects()
        return result
    }

    private mutating func forwardRedirects() {
        for (id, group) in gearGroups where group.binding.state == .merged {
            var seen = Set([id])
            var next = group.binding.mergedInto
            while let key = next, seen.insert(key).inserted, let target = gearGroups[key] {
                if target.binding.state == .active {
                    // The original transfer already chose a cover. Only forward later cover edits.
                    var incoming = group.photos
                    if let cover = incoming.cover, cover.rev <= group.binding.rev { incoming.cover = nil }
                    gearGroups[key]?.photos = target.photos.merged(with: incoming)
                    break
                }
                next = target.binding.mergedInto
            }
        }
    }

    mutating func removeEntryPhotos(_ id: String) {
        guard var set = entries[id], !set.activeHashes.isEmpty else { return }
        let rev = nextRevision()
        for hash in set.activeHashes { set.items[hash] = PhotoItemRecord(state: .removed, rev: rev) }
        set.cover = PhotoCoverRecord(hash: nil, rev: rev)
        entries[id] = set
    }

    /// nil means the raw keys match several groups and need review before attaching.
    mutating func attach(_ hash: String, to item: GearItem, newGroupID: String = UUID().uuidString) -> String? {
        let ids = groupIDs(category: item.category, keys: item.rawKeys)
        guard ids.count <= 1, !item.rawKeys.isEmpty else { return nil }
        let rev = nextRevision()
        let id = ids.first ?? newGroupID
        if gearGroups[id] == nil {
            gearGroups[id] = GearPhotoGroup(photos: PhotoSet(), binding: PhotoBinding(
                category: item.category, rawKeys: Set(item.rawKeys).sorted(), rev: rev))
        }
        let hadCover = gearGroups[id]?.photos.effectiveCover != nil
        gearGroups[id]?.photos.items[hash] = PhotoItemRecord(state: .active, rev: rev)
        if !hadCover {
            gearGroups[id]?.photos.cover = PhotoCoverRecord(hash: hash, rev: rev)
        }
        return id
    }

    func entryPhotoSet(for entryID: String) -> PhotoSet {
        entries[entryID] ?? PhotoSet()
    }

    func gearPhotoSet(category: GearCategory, keys: [String]) -> PhotoSet {
        let ids = groupIDs(category: category, keys: keys)
        guard !ids.isEmpty else { return PhotoSet() }
        if ids.count == 1 {
            return gearGroups[ids[0]]?.photos ?? PhotoSet()
        }
        var combined = PhotoSet()
        for id in ids {
            if let set = gearGroups[id]?.photos {
                combined = combined.merged(with: set)
            }
        }
        return combined
    }

    @discardableResult
    mutating func applyEntryPatch(_ patch: PhotoAttachmentPatch, to entryID: String) -> Bool {
        guard !patch.isEmpty else { return false }
        var set = entries[entryID] ?? PhotoSet()
        let before = set
        let rev = nextRevision()

        for hash in patch.addedHashes where set.items[hash]?.state != .active {
            let hadActiveCover = set.effectiveCover != nil
            set.items[hash] = PhotoItemRecord(state: .active, rev: rev)
            if !hadActiveCover && patch.coverHash == nil {
                set.cover = PhotoCoverRecord(hash: hash, rev: rev)
            }
        }
        for hash in patch.removedHashes where set.items[hash]?.state == .active {
            set.items[hash] = PhotoItemRecord(state: .removed, rev: rev)
        }
        if let requestedCover = patch.coverHash,
           set.items[requestedCover]?.state == .active,
           set.cover?.hash != requestedCover {
            set.cover = PhotoCoverRecord(hash: requestedCover, rev: rev)
        } else if let currentCover = set.cover?.hash, set.items[currentCover]?.state != .active {
            set.cover = PhotoCoverRecord(hash: set.activeHashes.first, rev: rev)
        }

        guard set != before else { return false }
        entries[entryID] = set
        return true
    }

    @discardableResult
    mutating func applyGearPatch(
        _ patch: PhotoAttachmentPatch,
        category: GearCategory,
        keys: [String],
        newGroupID: String = UUID().uuidString
    ) -> Bool {
        let cleanKeys = Set(keys).sorted()
        guard !patch.isEmpty, !cleanKeys.isEmpty else { return false }
        let ids = groupIDs(category: category, keys: cleanKeys)
        guard ids.count <= 1 else { return false }
        if ids.isEmpty && patch.addedHashes.isEmpty {
            return false
        }

        let rev = nextRevision()
        let id = ids.first ?? newGroupID
        let existed = gearGroups[id] != nil
        var group = gearGroups[id] ?? GearPhotoGroup(
            photos: PhotoSet(),
            binding: PhotoBinding(category: category, rawKeys: cleanKeys, rev: rev)
        )
        let before = group

        let mergedKeys = Set(group.binding.rawKeys + cleanKeys).sorted()
        if existed && mergedKeys != group.binding.rawKeys.sorted() {
            group.binding.rawKeys = mergedKeys
            group.binding.rev = rev
        }

        for hash in patch.addedHashes where group.photos.items[hash]?.state != .active {
            let hadActiveCover = group.photos.effectiveCover != nil
            group.photos.items[hash] = PhotoItemRecord(state: .active, rev: rev)
            if !hadActiveCover && patch.coverHash == nil {
                group.photos.cover = PhotoCoverRecord(hash: hash, rev: rev)
            }
        }
        for hash in patch.removedHashes where group.photos.items[hash]?.state == .active {
            group.photos.items[hash] = PhotoItemRecord(state: .removed, rev: rev)
        }
        if let requestedCover = patch.coverHash,
           group.photos.items[requestedCover]?.state == .active,
           group.photos.cover?.hash != requestedCover {
            group.photos.cover = PhotoCoverRecord(hash: requestedCover, rev: rev)
        } else if let currentCover = group.photos.cover?.hash, group.photos.items[currentCover]?.state != .active {
            group.photos.cover = PhotoCoverRecord(hash: group.photos.activeHashes.first, rev: rev)
        }

        guard !existed || group != before else { return false }
        gearGroups[id] = group
        return true
    }

    mutating func moveEntry(from: String, to: String) {
        guard from != to, let set = entries.removeValue(forKey: from) else { return }
        entries[to] = (entries[to] ?? PhotoSet()).merged(with: set)
    }

    func activeEntryHashes(entryIDs: Set<String>) -> Set<String> {
        Set(entries.filter { entryIDs.contains($0.key) }.values.flatMap(\.activeHashes))
    }

    var activeGearHashes: Set<String> {
        Set(gearGroups.values.filter { $0.binding.state == .active }.flatMap { $0.photos.activeHashes })
    }

    func activeHashes(entryIDs: Set<String>) -> Set<String> {
        activeEntryHashes(entryIDs: entryIDs).union(activeGearHashes)
    }

    func groupIDs(category: GearCategory, keys: [String]) -> [String] {
        let query = Set(keys)
        return gearGroups.keys.filter { id in
            guard let b = gearGroups[id]?.binding else { return false }
            return b.category == category && b.state == .active && !query.isDisjoint(with: b.rawKeys)
        }.sorted()
    }

    mutating func rebind(category: GearCategory, oldKeys: [String], keys: [String], state: PhotoBindingState = .active) {
        let ids = groupIDs(category: category, keys: oldKeys)
        guard ids.count == 1, let id = ids.first, let old = gearGroups[id]?.binding else { return }
        let sorted = Set(keys).sorted()
        guard sorted != old.rawKeys.sorted() || old.state != state else { return }
        let revision = nextRevision()
        gearGroups[id]?.binding = PhotoBinding(category: category, rawKeys: sorted, state: state, rev: revision)
    }

    mutating func mergeGroups(source: String, target: String, keys: [String], rev: Revision, explicit: Bool = true) {
        guard source != target, var src = gearGroups[source], var dst = gearGroups[target] else { return }
        let cover = dst.photos.effectiveCover
        let activeBefore = Set(dst.photos.activeHashes + src.photos.activeHashes)
        dst.photos = dst.photos.merged(with: src.photos)
        if explicit {
            for hash in activeBefore where dst.photos.items[hash]?.state != .active {
                dst.photos.items[hash] = PhotoItemRecord(state: .active, rev: rev)
            }
        }
        if let cover, dst.photos.items[cover]?.state == .active {
            dst.photos.cover = PhotoCoverRecord(hash: cover, rev: rev)
        }
        dst.binding.rawKeys = Set(keys + src.binding.rawKeys + dst.binding.rawKeys).sorted()
        dst.binding.rev = rev
        src.binding.state = .merged
        src.binding.mergedInto = target
        src.binding.rev = rev
        gearGroups[source] = src
        gearGroups[target] = dst
    }

    mutating func reconcile(in db: JournalDatabase) {
        for category in Set(gearGroups.values.map(\.binding.category)).sorted(by: { $0.rawValue < $1.rawValue }) {
            let items = GearCatalogService.gearItems(for: category, in: db)
            var byItem: [String: [String]] = [:]
            for (id, group) in gearGroups where group.binding.state == .active && group.binding.category == category {
                let keys = Set(group.binding.rawKeys)
                let matches = items.filter { !keys.isDisjoint(with: $0.rawKeys) }
                if matches.count == 1 { byItem[matches[0].id, default: []].append(id) }
            }
            for key in byItem.keys.sorted() {
                let ids = byItem[key]!.sorted()
                for source in ids.dropFirst() {
                    mergeGroups(source: source, target: ids[0], keys: [], rev: nextRevision(deviceID: "sync:" + ids[0]), explicit: false)
                }
            }
        }
    }

    mutating func undo(_ changes: [PhotoGroupChange]) {
        let rev = nextRevision()
        for change in changes.reversed() {
            guard var current = gearGroups[change.id] else { continue }
            let old = change.before, applied = change.after
            if current.binding == applied.binding && old.binding != applied.binding {
                current.binding = old.binding
                current.binding.rev = rev
            }
            if current.photos.cover == applied.photos.cover && old.photos.cover != applied.photos.cover {
                current.photos.cover = PhotoCoverRecord(hash: old.photos.effectiveCover, rev: rev)
            }
            for (hash, record) in applied.photos.items where old.photos.items[hash] != record && current.photos.items[hash] == record {
                current.photos.items[hash] = PhotoItemRecord(state: old.photos.items[hash]?.state ?? .removed, rev: rev)
            }
            gearGroups[change.id] = current
        }
    }
}
