import Foundation

enum WritingClient {
    static func rewrite(_ input: RewriteInput) async throws -> String {
        switch WritingProvider.forModel(input.model) {
        case .openAI: return try await OpenAIClient.rewrite(input)
        case .claude: return try await AnthropicClient.rewrite(input)
        case .apple: return try await OnDeviceWritingClient.rewrite(input)
        }
    }
}

enum WritingFailureReason: Equatable {
    case offline, missingKey, localModelUnavailable, unavailable

    init(error: Error) {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
                self = .offline
                return
            default: break
            }
        }
        if let rewriteError = error as? RewriteError {
            switch rewriteError {
            case .missingKey, .missingClaudeKey:
                self = .missingKey
                return
            case .localModelUnavailable:
                self = .localModelUnavailable
                return
            default: break
            }
        }
        self = .unavailable
    }

    var label: String {
        switch self {
        case .offline: return "Offline"
        case .missingKey: return "No API key"
        case .localModelUnavailable: return "Apple Intelligence unavailable"
        case .unavailable: return "Rewrite failed"
        }
    }
}

enum AnthropicClient {
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static func rewrite(_ input: RewriteInput) async throws -> String {
        let body: [String: Any] = [
            "model": input.model,
            "max_tokens": 4096,
            "system": input.instructions,
            "messages": [["role": "user", "content": input.userText]]
        ]
        let result = try await message(body, timeout: 60)
        guard !result.isEmpty else {
            throw RewriteError.server("Claude returned no writing. Your transcript is still available.")
        }
        return result
    }

    private static func message(_ body: [String: Any], timeout: TimeInterval) async throws -> String {
        let key = KeychainStore.read(for: .claude).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw RewriteError.missingClaudeKey }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RewriteError.server("No response from Claude.") }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let detail = error?["message"] as? String ?? "Request failed (HTTP \(http.statusCode))."
            throw RewriteError.server("Claude: \(detail)")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if object?["stop_reason"] as? String == "max_tokens" {
            throw RewriteError.server("Claude reached its output limit. Try shorter source text or another model.")
        }
        let content = object?["content"] as? [[String: Any]] ?? []
        return content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
