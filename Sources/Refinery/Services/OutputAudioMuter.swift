import CoreAudio
import Foundation

/// Temporarily silences the current output devices and restores only values still at our muted setting.
@MainActor final class OutputAudioMuter {
    private enum PriorValue: Codable {
        case mute(UInt32)
        case volume(Float32)
    }

    private struct SavedChange: Codable {
        let device: AudioObjectID
        let prior: PriorValue
        let expectedVolume: Float32?
    }

    private struct Change {
        let device: AudioObjectID
        let prior: PriorValue
        var expectedVolume: Float32?
        var restoreStartVolume: Float32?
    }

    private var changes: [Change] = []
    private var checkedDevices = Set<AudioObjectID>()
    private var monitor: Task<Void, Never>?
    private var fadeDownTasks: [AudioObjectID: Task<Void, Never>] = [:]
    private var restoreTask: Task<Void, Never>?
    private var restoring: [Change] = []
    private let recoveryKey = "interruptedOutputMute"

    var isActive: Bool { monitor != nil }

    init() {
        if let data = UserDefaults.standard.data(forKey: recoveryKey),
           let saved = try? JSONDecoder().decode([SavedChange].self, from: data) {
            for change in saved.reversed() {
                if case .volume(let original) = change.prior,
                   let expected = change.expectedVolume,
                   let current = volume(of: change.device),
                   abs(current - expected) < 0.05 {
                    _ = setVolume(original, of: change.device)
                } else if change.expectedVolume == nil {
                    restore(device: change.device, prior: change.prior)
                }
            }
        }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    @discardableResult func begin() -> Bool {
        completePendingRestore()
        if !changes.isEmpty {
            end()
            completePendingRestore()
        }
        let available = silenceCurrentOutputs()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                _ = self?.silenceCurrentOutputs()
            }
        }
        return available
    }

    func end() {
        monitor?.cancel()
        monitor = nil
        for task in fadeDownTasks.values { task.cancel() }
        fadeDownTasks.removeAll()
        guard !changes.isEmpty else { return }
        restoring = changes.map { change in
            var change = change
            if case .volume = change.prior {
                let current = volume(of: change.device)
                if let current, let expected = change.expectedVolume,
                   abs(current - expected) < 0.05 {
                    change.restoreStartVolume = current
                } else {
                    change.expectedVolume = nil
                }
            } else {
                restore(device: change.device, prior: change.prior)
            }
            return change
        }
        changes.removeAll()
        checkedDevices.removeAll()
        persistChanges(restoring)
        restoreTask = Task { [weak self] in await self?.fadeUp() }
    }

    private func completePendingRestore() {
        guard restoreTask != nil || !restoring.isEmpty else { return }
        restoreTask?.cancel()
        restoreTask = nil
        for change in restoring {
            guard case .volume(let original) = change.prior,
                  let expected = change.expectedVolume,
                  let current = volume(of: change.device),
                  abs(current - expected) < 0.05 else { continue }
            _ = setVolume(original, of: change.device)
        }
        restoring.removeAll()
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private func fadeUp() async {
        for step in 1...9 {
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return }
            let fraction = Float(step) / 9
            for index in restoring.indices {
                guard case .volume(let original) = restoring[index].prior,
                      let expected = restoring[index].expectedVolume,
                      let start = restoring[index].restoreStartVolume,
                      let current = volume(of: restoring[index].device),
                      abs(current - expected) < 0.05 else {
                    restoring[index].expectedVolume = nil
                    continue
                }
                let next = step == 9 ? original : start + (original - start) * fraction
                if setVolume(next, of: restoring[index].device) {
                    restoring[index].expectedVolume = next
                }
            }
            persistChanges(restoring)
        }
        restoring.removeAll()
        restoreTask = nil
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private func silenceCurrentOutputs() -> Bool {
        let devices = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
            .compactMap(defaultDevice(for:))
        guard !devices.isEmpty else { return false }
        var succeeded = true
        for device in Set(devices) where checkedDevices.insert(device).inserted {
            if let change = prepareVolume(device) ?? mute(device) {
                changes.append(change)
                persistChanges(changes)
                if case .volume = change.prior { fadeDownTasks[device] = Task { [weak self] in await self?.fadeDown(device: device) } }
            }
            else { succeeded = false }
        }
        return succeeded
    }

    private func defaultDevice(for selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return read(AudioObjectID.self, device: AudioObjectID(kAudioObjectSystemObject), address: address)
            .flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    private func mute(_ device: AudioObjectID) -> Change? {
        let address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard isSettable(device: device, address: address),
              let prior = read(UInt32.self, device: device, address: address),
              write(UInt32(1), device: device, address: address) else { return nil }
        return Change(device: device, prior: .mute(prior), expectedVolume: nil, restoreStartVolume: nil)
    }

    private func prepareVolume(_ device: AudioObjectID) -> Change? {
        let address = volumeAddress
        guard isSettable(device: device, address: address), let prior = volume(of: device) else { return nil }
        let firstStep = prior * 8 / 9
        guard setVolume(firstStep, of: device) else { return nil }
        return Change(device: device, prior: .volume(prior), expectedVolume: firstStep, restoreStartVolume: nil)
    }

    private var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func volume(of device: AudioObjectID) -> Float32? {
        read(Float32.self, device: device, address: volumeAddress)
    }

    private func setVolume(_ value: Float32, of device: AudioObjectID) -> Bool {
        write(value, device: device, address: volumeAddress)
    }

    private func fadeDown(device: AudioObjectID) async {
        for step in 2...9 {
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return }
            guard let index = changes.firstIndex(where: { $0.device == device }),
                  case .volume(let original) = changes[index].prior,
                  let expected = changes[index].expectedVolume,
                  let current = volume(of: device), abs(current - expected) < 0.05 else { return }
            let next = step == 9 ? Float32(0) : original * (1 - Float32(step) / 9)
            guard setVolume(next, of: device) else { return }
            changes[index].expectedVolume = next
            persistChanges(changes)
        }
        fadeDownTasks[device] = nil
    }

    private func persistChanges(_ changes: [Change]) {
        let saved = changes.map { SavedChange(device: $0.device, prior: $0.prior,
                                              expectedVolume: $0.expectedVolume) }
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: recoveryKey)
    }

    private func restore(device: AudioObjectID, prior: PriorValue) {
        switch prior {
        case .mute(let old):
            let address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                     mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            if read(UInt32.self, device: device, address: address) == 1 {
                _ = write(old, device: device, address: address)
            }
        case .volume(let old):
            let address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                     mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            if let current = read(Float32.self, device: device, address: address), current < 0.001 {
                _ = write(old, device: device, address: address)
            }
        }
    }

    private func isSettable(device: AudioObjectID, address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address) &&
            AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private func read<Value: ExpressibleByIntegerLiteral & BitwiseCopyable>(_ type: Value.Type, device: AudioObjectID, address: AudioObjectPropertyAddress) -> Value? {
        var address = address
        var value: Value = 0
        var size = UInt32(MemoryLayout<Value>.size)
        let result = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard result == noErr else { return nil }
        return value
    }

    private func write<Value: BitwiseCopyable>(_ value: Value, device: AudioObjectID, address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var value = value
        return AudioObjectSetPropertyData(device, &address, 0, nil,
                                          UInt32(MemoryLayout<Value>.size), &value) == noErr
    }
}
