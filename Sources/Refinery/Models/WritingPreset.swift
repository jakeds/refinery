import Foundation

enum WritingPreset: String, CaseIterable, Codable, Identifiable {
    case balanced, casual, concise, direct, lowercase, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced: return "Default"
        case .casual: return "Casual"
        case .concise: return "Concise"
        case .direct: return "Direct"
        case .lowercase: return "Lowercase"
        case .custom: return "Custom"
        }
    }

    var instructions: String? {
        switch self {
        case .balanced:
            return Preferences.starterPrompt
        case .casual:
            return "Rewrite this as a natural message I might send to someone. Keep my meaning, details, and level of certainty. Use everyday language and contractions. Remove filler and repetition without making it sound formal. Return only the finished text."
        case .concise:
            return "Use compact, clear wording. Lead with the point and cut filler and repeated ideas. Preserve questions, requests, important details and qualifications. Follow the separate length choice rather than shortening every response. Do not add facts or turn ordinary dictation into a summary. Return only the finished text."
        case .direct:
            return "Keep my view and intent clear. State requests, decisions, and corrections plainly while preserving reasons and constraints. Remove irritation and unnecessary hedging, but keep genuine uncertainty and questions. Use simple language and make only the changes needed. Return only the finished text."
        case .lowercase:
            return "Rewrite this in clear, natural lowercase. Keep my meaning, tone, and specific details. Remove filler and accidental repetition. Keep code, case-sensitive names, and literal text exactly as written when capitalization matters. Do not add facts. Return only the finished text."
        case .custom:
            return nil
        }
    }

    static func matching(_ instructions: String) -> Self? {
        allCases.first { $0.instructions == instructions }
    }
}

struct WritingStyle: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var instructions: String

    var builtInPreset: WritingPreset? { WritingPreset(rawValue: id).flatMap { $0 == .custom ? nil : $0 } }
    var isBuiltIn: Bool { builtInPreset != nil }
}

struct WritingStyleLibrary: Codable, Equatable {
    var styles: [WritingStyle]
    var selectedID: String

    static var initial: Self {
        Self(styles: WritingPreset.allCases.compactMap { preset in
            guard let instructions = preset.instructions else { return nil }
            return WritingStyle(id: preset.rawValue, title: preset.title, instructions: instructions)
        }, selectedID: WritingPreset.balanced.rawValue)
    }

    var selectedStyle: WritingStyle {
        styles.first { $0.id == selectedID } ?? Self.initial.styles[0]
    }

    func style(for id: String?) -> WritingStyle? {
        guard let id else { return nil }
        return styles.first { $0.id == id }
    }

    func normalized() -> Self {
        let current = styles.reduce(into: [String: WritingStyle]()) { result, style in
            if result[style.id] == nil { result[style.id] = style }
        }
        var result = Self.initial.styles.map { bundled in
            guard let saved = current[bundled.id] else { return bundled }
            return WritingStyle(id: bundled.id, title: bundled.title, instructions: saved.instructions)
        }
        var seen = Set(result.map(\.id))
        for style in styles where !style.isBuiltIn && seen.insert(style.id).inserted {
            result.append(WritingStyle(id: style.id,
                                       title: style.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled style" : style.title,
                                       instructions: style.instructions))
        }
        let selected = result.contains { $0.id == selectedID } ? selectedID : WritingPreset.balanced.rawValue
        return Self(styles: result, selectedID: selected)
    }
}

enum WritingLength {
    static func label(for adjustment: Double) -> String {
        switch adjustment {
        case ..<(-0.75): "Much shorter"
        case ..<(-0.25): "Shorter"
        case ..<0.25: "Original"
        case ..<0.75: "Longer"
        default: "Much longer"
        }
    }
}
