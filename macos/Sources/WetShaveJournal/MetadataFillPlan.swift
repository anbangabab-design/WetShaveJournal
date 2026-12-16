import Foundation

struct MetadataFillPlan {
    let database: JournalDatabase
    let written: [GearMetadataProposal]
    let skipped: Int
    var applied: Int { written.count }
}

extension GearMutationService {
    static func planMetadataFill(
        _ proposals: [GearMetadataProposal], in database: JournalDatabase
    ) -> MetadataFillPlan {
        var candidate = database
        guard !proposals.isEmpty else { return MetadataFillPlan(database: database, written: [], skipped: 0) }
        let catalog = GearCatalogService.buildSnapshot(from: database, revision: 0)
        let soaps = catalog.items(for: .soap)
        let now = SyncTimestamp.nowISO8601()
        var written: [GearMetadataProposal] = []
        let selections = Dictionary(grouping: proposals, by: \.fieldID)
        for proposal in proposals where selections[proposal.fieldID]?.count == 1 {
            let previous = proposal.item
            guard let value = GearMetadataField.trimmed(proposal.value),
                let live = catalog.item(for: GearIdentity(item: previous)), live.id == previous.id,
                live.model == previous.model, live.soapBase == previous.soapBase,
                GearMetadataTarget.keys(for: live) == GearMetadataTarget.keys(for: previous),
                GearMetadataTarget(item: live, in: candidate, requesting: [proposal.field], soaps: soaps) != nil
            else { continue }

            if let key = proposal.matchingSoapKey {
                guard live.linkedSoapKey == key,
                    let soap = GearCatalogService.linkedSoap(key: key, in: soaps),
                    WebGearRecognizer.matchingSoapValue(proposal.field, in: soap) == value
                else { continue }
            }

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
            written.append(proposal)
        }
        if !written.isEmpty {
            pushHistory(into: &candidate, overrides: database.overrides, pending: database.pending)
        }
        return MetadataFillPlan(database: candidate, written: written, skipped: proposals.count - written.count)
    }
}
