import Foundation

struct WritingModel: Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor final class WritingModelCatalog: ObservableObject {
    @Published private(set) var available: [WritingProvider: [WritingModel]] = [:]
    @Published private(set) var loading: Set<WritingProvider> = []
    @Published private(set) var messages: [WritingProvider: String] = [:]
    private var pendingRefresh: Set<WritingProvider> = []

    func models(for provider: WritingProvider) -> [WritingModel] { available[provider] ?? [] }
    func message(for provider: WritingProvider) -> String? { messages[provider] }

    func showMissingKey(_ provider: WritingProvider) {
        guard provider != .apple else { refresh(provider); return }
        available[provider] = []
        messages[provider] = "Add a \(provider.title) API key to load available models."
    }

    func refresh(_ provider: WritingProvider) {
        if provider == .apple {
            available[provider] = OnDeviceWritingClient.isAvailable
                ? [WritingModel(id: provider.defaultModel, name: "On-device model")] : []
            messages[provider] = OnDeviceWritingClient.isAvailable
                ? "Ready on this Mac" : "Apple Intelligence isn't ready on this Mac. Check System Settings."
            return
        }
        guard !loading.contains(provider) else {
            pendingRefresh.insert(provider)
            return
        }
        let key = KeychainStore.read(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            showMissingKey(provider)
            return
        }
        loading.insert(provider)
        messages[provider] = nil
        Task {
            do {
                let models = try await Self.fetchModels(for: provider, key: key)
                available[provider] = models
                messages[provider] = models.isEmpty ? "No writing models were returned for this key." : nil
            } catch {
                messages[provider] = "Could not update models: \(error.localizedDescription)"
            }
            loading.remove(provider)
            if pendingRefresh.remove(provider) != nil { refresh(provider) }
        }
    }

    private static func fetchModels(for provider: WritingProvider, key: String) async throws -> [WritingModel] {
        switch provider {
        case .openAI: return try await fetchOpenAIModels(key: key)
        case .claude: return try await fetchClaudeModels(key: key)
        case .apple: return []
        }
    }

    private static func fetchOpenAIModels(key: String) async throws -> [WritingModel] {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let object = try await responseObject(for: request)
        let entries = object["data"] as? [[String: Any]] ?? []
        return entries.compactMap { item -> (WritingModel, Int)? in
            guard let id = item["id"] as? String, isOpenAIWritingModel(id) else { return nil }
            return (WritingModel(id: id, name: id), item["created"] as? Int ?? 0)
        }
        .sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1 }
        .map(\.0)
    }

    private static func isOpenAIWritingModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard lower.hasPrefix("gpt-") || lower.range(of: "^o[0-9]", options: .regularExpression) != nil else { return false }
        return !["audio", "realtime", "tts", "transcribe", "image", "embedding", "search", "instruct"]
            .contains(where: lower.contains)
    }

    private static func fetchClaudeModels(key: String) async throws -> [WritingModel] {
        var models: [WritingModel] = []
        var cursor: String?
        for _ in 0..<10 {
            var url = URLComponents(string: "https://api.anthropic.com/v1/models")!
            url.queryItems = [URLQueryItem(name: "limit", value: "100")]
            if let cursor { url.queryItems?.append(URLQueryItem(name: "after_id", value: cursor)) }
            var request = URLRequest(url: url.url!)
            request.timeoutInterval = 20
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let object = try await responseObject(for: request)
            let entries = object["data"] as? [[String: Any]] ?? []
            models.append(contentsOf: entries.compactMap { item -> WritingModel? in
                guard let id = item["id"] as? String else { return nil }
                return WritingModel(id: id, name: item["display_name"] as? String ?? id)
            })
            guard object["has_more"] as? Bool == true,
                  let next = object["last_id"] as? String, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return models
    }

    private static func responseObject(for request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RewriteError.server("No response from the model provider.") }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let detail = error?["message"] as? String ?? "HTTP \(http.statusCode)"
            throw RewriteError.server(detail)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RewriteError.server("The model list could not be read.")
        }
        return object
    }
}
