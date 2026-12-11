import PocketVMCore
import SwiftUI

/// Change a stopped VM's name, CPUs, memory and disk size.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var config: VMConfig
    private let originalDiskGB: Int
    private let host = HostInfo.current

    init(config: VMConfig) {
        _config = State(initialValue: config)
        originalDiskGB = config.diskGB
    }

    private var running: Bool { model.isRunning(config.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.title2.bold())
            if running {
                Label("Stop the desktop to change its settings.", systemImage: "info.circle")
                    .foregroundStyle(.orange)
            }
            Form {
                TextField("Name", text: $config.name)
                Stepper("CPUs: \(config.cpuCount)", value: $config.cpuCount, in: HostInfo.cpuRange(host: host))
                Stepper("Memory: \(config.memoryGB) GB", value: $config.memoryGB, in: HostInfo.memoryRange(host: host))
                Stepper("Disk: \(config.diskGB) GB", value: $config.diskGB,
                        in: originalDiskGB...max(originalDiskGB, HostInfo.diskRange.upperBound), step: 8)
                Text("Disks can grow but not shrink. After growing, expand the partition inside the desktop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .disabled(running)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { model.save(config); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(running)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}
