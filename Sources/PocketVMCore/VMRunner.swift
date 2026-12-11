import Foundation
import Observation
import Virtualization

/// Owns one running VM and tracks its state for the UI.
@MainActor @Observable
public final class VMRunner: NSObject, VZVirtualMachineDelegate {
    public enum State: Equatable {
        case stopped, starting, running, stopping
        case failed(String)
    }

    public let id: UUID
    public private(set) var state: State = .stopped
    public private(set) var virtualMachine: VZVirtualMachine?

    public init(id: UUID) {
        self.id = id
        super.init()
    }

    /// True while the VM is starting, running or shutting down.
    public var isActive: Bool {
        switch state {
        case .starting, .running, .stopping: return true
        case .stopped, .failed: return false
        }
    }

    public func start(bundle: VMBundle, config: VMConfig) async throws {
        guard !isActive else { return }
        state = .starting
        do {
            let configuration = try ConfigBuilder.build(bundle: bundle, config: config)
            try configuration.validate()
            let vm = VZVirtualMachine(configuration: configuration)
            vm.delegate = self
            virtualMachine = vm
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                vm.start { c.resume(with: $0) }
            }
            state = .running
        } catch {
            virtualMachine = nil
            let mapped = Self.map(error)
            state = .failed(mapped.localizedDescription)
            throw mapped
        }
    }

    /// Asks the guest to shut down, like pressing the power button.
    public func requestStop() throws {
        guard let vm = virtualMachine, vm.canRequestStop else { return }
        try vm.requestStop()
        state = .stopping
    }

    /// Pulls the plug immediately.
    public func forceStop() async throws {
        guard let vm = virtualMachine else { return }
        if vm.canStop {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                vm.stop { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
        }
        virtualMachine = nil
        state = .stopped
    }

    nonisolated public func guestDidStop(_ vm: VZVirtualMachine) {
        Task { @MainActor in
            self.virtualMachine = nil
            self.state = .stopped
        }
    }

    nonisolated public func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            self.virtualMachine = nil
            self.state = .failed(message)
        }
    }

    /// Turns framework errors into PocketVM's plain-English ones where we know better wording.
    nonisolated static func map(_ error: Error) -> Error {
        if let vz = error as? VZError, vz.code == .virtualMachineLimitExceeded {
            return PocketVMError.tooManyMacVMs
        }
        return error
    }
}
