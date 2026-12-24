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
        let unscented = Set(proposals.filter {
            $0.field == .scentFamilies && $0.value == "无香" && selections[$0.fieldID]?.count == 1
        }.map(\.item.id))
        let fatIngredients = Set(proposals.compactMap { proposal -> String? in
            guard proposal.field == .ingredients, selections[proposal.fieldID]?.count == 1,
                  SoapFatRule.firstFat(in: proposal.value.components(separatedBy: "、")) != nil else { return nil }
            return proposal.item.id
        })
        for proposal in proposals where selections[proposal.fieldID]?.count == 1 {
            let previous = proposal.item
            guard let value = GearMetadataField.trimmed(proposal.value),
                let live = catalog.item(for: GearIdentity(item: previous)), live.id == previous.id,
                live.model == previous.model, live.soapBase == previous.soapBase,
                live.productValues(.afterShaveType) == previous.productValues(.afterShaveType),
                GearMetadataTarget.keys(for: live) == GearMetadataTarget.keys(for: previous),
                GearMetadataTarget(item: live, in: candidate, requesting: [proposal.field], soaps: soaps) != nil
            else { continue }

            if proposal.field == .shavingStyle || proposal.field == .scentFamilies {
                guard live.scentNotes == previous.scentNotes,
                      live.productAttributes?["scentFamilies"] == previous.productAttributes?["scentFamilies"],
                      live.productAttributes?["shavingStyle"] == previous.productAttributes?["shavingStyle"] else { continue }
                if proposal.field == .shavingStyle && unscented.contains(live.id) { continue }
                if proposal.field == .scentFamilies && value == "无香" && !live.productValues(.shavingStyle).isEmpty { continue }
            }
            if proposal.field == .soapFormula {
                let ingredients = live.productValues(.ingredients)
                guard ingredients == previous.productValues(.ingredients) else { continue }
                if value == SoapFatRule.withoutFat,
                   fatIngredients.contains(live.id) || SoapFatRule.firstFat(in: ingredients) != nil { continue }
            }
            if proposal.field == .ingredients, fatIngredients.contains(live.id),
               live.productValues(.soapFormula).first == SoapFatRule.withoutFat { continue }

            if let key = proposal.matchingSoapKey {
                guard live.linkedSoapKey == key,
                    let soap = GearCatalogService.linkedSoap(key: key, in: soaps),
                    GearMetadataTarget.canReuseScent(from: soap, for: live),
                    WebGearRecognizer.matchingSoapValue(proposal.field, in: soap) == value
                else { continue }
            }
            if let field = proposal.field.productField {
                let terms = value.components(separatedBy: "、")
                guard field.normalized(terms) == terms else { continue }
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
