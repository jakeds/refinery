import Foundation
import FoundationModels

enum OnDeviceWritingClient {
    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    static func rewrite(_ input: RewriteInput) async throws -> String {
        guard isAvailable else {
            throw RewriteError.localModelUnavailable
        }

        // A new session keeps one person's draft separate from the next one.
        let session = LanguageModelSession(instructions: input.onDeviceInstructions)
        let response = try await session.respond(to: input.onDeviceUserText)
        let result = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw RewriteError.emptyResult }
        return result
    }
}
