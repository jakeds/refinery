import AppKit
import CloudKit
import Combine
import Foundation
import Security
import os

/// Keeps a local copy in UserDefaults and syncs only writing preferences to the user's private iCloud database.
@MainActor final class CloudWritingSync: ObservableObject {
    private enum Field: String, CaseIterable {
        case prompt, styles, model, vocabulary, defaultLength, appRules
    }

    @Published private(set) var enabled: Bool
    @Published private(set) var status: String {
        didSet { Self.logger.info("Writing sync: \(self.status, privacy: .public)") }
    }
    let available: Bool

    private static let enabledKey = "cloudWritingSyncEnabled"
    private static let accountKey = "cloudWritingSyncAccountID"
    private static let logger = Logger(subsystem: "app.refinery.macos", category: "cloud-sync")
    private let preferences: Preferences
    private let appRules: AppRuleStore
    private let defaults = UserDefaults.standard
    private lazy var container = CKContainer(identifier: "iCloud.app.refinery.macos")
    private var database: CKDatabase { container.privateCloudDatabase }
    private let recordID = CKRecord.ID(recordName: "writing-settings-v1")
    private var subscriptions = Set<AnyCancellable>()
    private var started = false
    private var applyingRemote = false
    private var inFlight = false
    private var refreshRequestedDuringFlight = false
    private var dirty = Set<Field>()
    private var versions: [Field: Int] = [:]
    private var debounce: Task<Void, Never>?
    private var periodicRefresh: Task<Void, Never>?

    init(preferences: Preferences, appRules: AppRuleStore) {
        self.preferences = preferences
        self.appRules = appRules
        let hasCloudKit: Bool
        if let task = SecTaskCreateFromSelf(nil),
           let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String] {
            hasCloudKit = services.contains("CloudKit")
        } else {
            hasCloudKit = false
        }
        available = hasCloudKit
        let startsEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        enabled = startsEnabled && hasCloudKit
        status = startsEnabled && hasCloudKit ? "Checking iCloud…" : "Off"
    }

    func start() {
        guard !started else { return }
        started = true
        if defaults.bool(forKey: "promptResetPendingSync") {
            dirty.insert(.prompt)
            versions[.prompt, default: 0] += 1
        }
        if defaults.bool(forKey: "modelResetPendingSync") {
            dirty.insert(.model)
            versions[.model, default: 0] += 1
        }
        preferences.$prompt.dropFirst().sink { [weak self] _ in self?.changed(.prompt) }.store(in: &subscriptions)
        preferences.$styleLibrary.dropFirst().sink { [weak self] _ in self?.changed(.styles) }.store(in: &subscriptions)
        preferences.$model.dropFirst().sink { [weak self] _ in self?.changed(.model) }.store(in: &subscriptions)
        preferences.$vocabulary.dropFirst().sink { [weak self] _ in self?.changed(.vocabulary) }.store(in: &subscriptions)
        preferences.$defaultLengthBias.dropFirst().sink { [weak self] _ in self?.changed(.defaultLength) }.store(in: &subscriptions)
        appRules.$rules.dropFirst().sink { [weak self] _ in self?.changed(.appRules) }.store(in: &subscriptions)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: .CKAccountChanged,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        periodicRefresh = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
        if enabled { Task { await refresh() } }
    }

    func setEnabled(_ newValue: Bool) {
        guard available else { return }
        guard enabled != newValue else { return }
        enabled = newValue
        defaults.set(newValue, forKey: Self.enabledKey)
        if newValue {
            // Re-enabling is an explicit choice to use the currently signed-in Apple Account.
            defaults.removeObject(forKey: Self.accountKey)
            status = "Checking iCloud…"
            Task { await refresh() }
        } else {
            debounce?.cancel()
            dirty.removeAll()
            status = "Off"
        }
    }

    func refreshNow() { Task { await refresh() } }

    private func changed(_ field: Field) {
        guard enabled, !applyingRemote else { return }
        dirty.insert(field)
        versions[field, default: 0] += 1
        scheduleUpload()
    }

    private func scheduleUpload() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func refresh() async {
        guard enabled else { return }
        if inFlight { refreshRequestedDuringFlight = true; return }
        inFlight = true
        defer {
            inFlight = false
            if enabled && refreshRequestedDuringFlight {
                refreshRequestedDuringFlight = false
                scheduleUpload()
            }
        }
        status = "Syncing…"
        do {
            guard try await container.accountStatus() == .available else {
                status = "Sign in to iCloud to sync"
                return
            }
            guard enabled else { return }
            let accountID = try await container.userRecordID().recordName
            if let previous = defaults.string(forKey: Self.accountKey), previous != accountID {
                enabled = false
                defaults.set(false, forKey: Self.enabledKey)
                dirty.removeAll()
                status = "Apple Account changed. Turn sync on again to use this account."
                return
            }

            let remote = try await fetchRecord()
            guard enabled else { return }
            if let remote {
                apply(remote, excluding: dirty)
            } else {
                dirty.formUnion(Field.allCases)
            }
            if !dirty.isEmpty { try await upload(onto: remote) }
            defaults.set(accountID, forKey: Self.accountKey)
            if !dirty.contains(.prompt) { defaults.removeObject(forKey: "promptResetPendingSync") }
            if !dirty.contains(.model) { defaults.removeObject(forKey: "modelResetPendingSync") }
            status = "Synced"
        } catch {
            Self.logger.error("CloudKit sync failed: \(String(describing: error), privacy: .private)")
            if let cloudError = error as? CKError {
                switch cloudError.code {
                case .notAuthenticated: status = "Sign in to iCloud to sync"
                case .permissionFailure, .badContainer: status = "iCloud capability needs setup"
                case .networkUnavailable, .networkFailure, .serviceUnavailable:
                    status = "Offline. Settings are saved on this Mac."
                default: status = "iCloud sync is unavailable. Settings are saved on this Mac."
                }
            } else {
                status = "iCloud sync is unavailable. Settings are saved on this Mac."
            }
        }
    }

    private func fetchRecord() async throws -> CKRecord? {
        do { return try await database.record(for: recordID) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }

    private func upload(onto existing: CKRecord?) async throws {
        var baseline = existing
        for attempt in 0..<2 {
            let record = baseline ?? CKRecord(recordType: "WritingSettings", recordID: recordID)
            let sending = dirty
            let sentVersions = versions
            for field in sending { write(field, to: record) }
            do {
                let saved = try await database.save(record)
                for field in sending where versions[field] == sentVersions[field] { dirty.remove(field) }
                apply(saved, excluding: dirty)
                if !dirty.isEmpty { scheduleUpload() }
                return
            } catch let error as CKError where error.code == .serverRecordChanged && attempt == 0 {
                baseline = try await fetchRecord()
                if let baseline { apply(baseline, excluding: dirty) }
            }
        }
    }

    private func write(_ field: Field, to record: CKRecord) {
        switch field {
        case .prompt: record[field.rawValue] = preferences.prompt as NSString
        case .styles:
            if let data = try? JSONEncoder().encode(preferences.styleLibrary) {
                record[field.rawValue] = data as NSData
            }
        case .model: record[field.rawValue] = preferences.model as NSString
        case .vocabulary: record[field.rawValue] = preferences.vocabulary as NSString
        case .defaultLength: record[field.rawValue] = NSNumber(value: preferences.defaultLengthBias)
        case .appRules:
            if let data = try? JSONEncoder().encode(appRules.rules) {
                record[field.rawValue] = data as NSData
            }
        }
    }

    private func apply(_ record: CKRecord, excluding excluded: Set<Field>) {
        applyingRemote = true
        defer { applyingRemote = false }
        let hasRemoteStyles = (record[Field.styles.rawValue] as? Data)
            .flatMap { try? JSONDecoder().decode(WritingStyleLibrary.self, from: $0) }
        if !excluded.contains(.styles), let hasRemoteStyles {
            preferences.replaceWritingStyles(hasRemoteStyles)
            if !excluded.contains(.prompt), let legacyPrompt = record[Field.prompt.rawValue] as? String,
               legacyPrompt != hasRemoteStyles.selectedStyle.instructions {
                // An older Refinery version can still change the legacy prompt field.
                // Keep that edit as a named style instead of silently losing it.
                if !legacyPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !Preferences.isImportedPrompt(legacyPrompt),
                   !Preferences.isPreviousStarterPrompt(legacyPrompt),
                   !Preferences.isPriorDefaultPrompt(legacyPrompt) {
                    preferences.importLegacyPrompt(legacyPrompt)
                    dirty.insert(.styles)
                    versions[.styles, default: 0] += 1
                } else {
                    dirty.insert(.prompt)
                    versions[.prompt, default: 0] += 1
                }
            }
        }
        if hasRemoteStyles == nil && !excluded.contains(.prompt), let value = record[Field.prompt.rawValue] as? String {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                Preferences.isImportedPrompt(value) || Preferences.isPreviousStarterPrompt(value) ||
                Preferences.isPriorDefaultPrompt(value) {
                // Replace obsolete bundled instructions in iCloud, while keeping
                // any custom instructions already saved on this Mac.
                if preferences.prompt == Preferences.starterPrompt ||
                    Preferences.isPreviousStarterPrompt(preferences.prompt) ||
                    Preferences.isPriorDefaultPrompt(preferences.prompt) ||
                    Preferences.isImportedPrompt(preferences.prompt) {
                    preferences.importLegacyPrompt(Preferences.starterPrompt)
                }
                dirty.insert(.prompt)
                versions[.prompt, default: 0] += 1
            } else if preferences.prompt != value { preferences.importLegacyPrompt(value) }
            dirty.insert(.styles)
            versions[.styles, default: 0] += 1
        }
        if !excluded.contains(.model), let value = record[Field.model.rawValue] as? String {
            if value == "gpt-5-mini" {
                // This was Refinery's previous bundled default. Upgrade the
                // cloud copy too, including on a newly installed Mac.
                if preferences.model == "gpt-5-mini" { preferences.model = "gpt-6-luna" }
                dirty.insert(.model)
                versions[.model, default: 0] += 1
            } else if preferences.model != value {
                preferences.model = value
            }
        }
        if !excluded.contains(.vocabulary), let value = record[Field.vocabulary.rawValue] as? String,
           preferences.vocabulary != value { preferences.vocabulary = value }
        if !excluded.contains(.defaultLength), let value = record[Field.defaultLength.rawValue] as? NSNumber,
           preferences.defaultLengthBias != value.doubleValue { preferences.defaultLengthBias = value.doubleValue }
        if !excluded.contains(.appRules), let data = record[Field.appRules.rawValue] as? Data,
           let value = try? JSONDecoder().decode([AppWritingRule].self, from: data) {
            appRules.replace(value)
        }
    }
}
