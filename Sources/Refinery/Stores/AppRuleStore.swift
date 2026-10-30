import Foundation

struct AppWritingRule: Codable, Equatable, Identifiable {
    var bundleID: String
    var name: String
    var instructions: String = ""
    var template: WritingPreset? = nil
    var styleID: String? = nil
    var lengthBias: Double? = nil

    var id: String { bundleID }
    var effectiveStyleID: String? { styleID ?? template?.rawValue }
    var lengthLabel: String { lengthBias.map { WritingLength.label(for: $0) } ?? "Use default" }
}

@MainActor final class AppRuleStore: ObservableObject {
    @Published var rules: [AppWritingRule] { didSet { save() } }
    private let key = "appWritingRules"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let stored = try? JSONDecoder().decode([AppWritingRule].self, from: data) {
            rules = stored.map { rule in
                var migrated = rule
                if migrated.styleID == nil { migrated.styleID = rule.template?.rawValue }
                return migrated
            }
        } else {
            rules = []
        }
    }

    func rule(for bundleID: String?) -> AppWritingRule? {
        guard let bundleID else { return nil }
        return rules.first { $0.bundleID == bundleID }
    }

    func add(bundleID: String, name: String) {
        guard !bundleID.isEmpty, !rules.contains(where: { $0.bundleID == bundleID }) else { return }
        rules.append(AppWritingRule(bundleID: bundleID, name: name))
        rules.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func remove(bundleID: String) { rules.removeAll { $0.bundleID == bundleID } }

    func clearStyleReferences(_ id: String) {
        for index in rules.indices where rules[index].effectiveStyleID == id {
            rules[index].styleID = nil
            rules[index].template = nil
        }
    }

    func replace(_ remote: [AppWritingRule]) {
        let migrated = remote.map { rule in
            var updated = rule
            if updated.styleID == nil { updated.styleID = rule.template?.rawValue }
            return updated
        }
        if rules != migrated { rules = migrated }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: key)
    }
}
