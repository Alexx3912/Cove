import AppKit
import PocketVMCore
import SwiftUI
import UniformTypeIdentifiers

/// Create a macOS VM.
struct NewVMSheet: View {
    @Environment(AppModel.self) private var model
    let onDone: (UUID?) -> Void

    private let host = HostInfo.current
    @State private var name = ""
    @State private var downloadMac = true
    @State private var ipswURL: URL?
    @State private var cpu: Int
    @State private var memoryGB: Int
    @State private var diskGB: Int
    @State private var createTask: Task<Void, Never>?

    init(onDone: @escaping (UUID?) -> Void) {
        self.onDone = onDone
        let d = HostInfo.defaults(host: HostInfo.current)
        _cpu = State(initialValue: d.cpu)
        _memoryGB = State(initialValue: d.memoryGB)
        _diskGB = State(initialValue: d.diskGB)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Desktop").font(.title2.bold())
            if model.isCreating { progress } else { form }
            if let error = model.createError, !model.isCreating {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if model.isCreating {
                    Button("Cancel") { createTask?.cancel() }
                        .disabled(!model.isDownloading)
                        .help(model.isDownloading ? "Stop the download" : "The install can't be stopped once it has started")
                } else {
                    Button("Cancel") { model.createError = nil; onDone(nil) }
                        .keyboardShortcut(.cancelAction)
                    Button(model.createError == nil ? "Create" : "Retry") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canCreate)
                }
            }
        }
        .padding(24)
        .frame(width: 540)
        .interactiveDismissDisabled(model.isCreating)
    }

    private var form: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("macOS desktop"))
            Picker("Install from", selection: $downloadMac) {
                Text("Download latest macOS from Apple (about 25 GB, removed once installed)").tag(true)
                Text("Use an .ipsw file").tag(false)
            }
            .pickerStyle(.radioGroup)
            if !downloadMac {
                LabeledContent("Installer file") {
                    fileChooser(ipswURL, types: ["ipsw"]) { ipswURL = $0 }
                }
            }
            Stepper("CPUs: \(cpu)", value: $cpu, in: HostInfo.cpuRange(host: host))
            Stepper("Memory: \(memoryGB) GB", value: $memoryGB, in: HostInfo.memoryRange(host: host))
            Stepper("Disk: \(diskGB) GB", value: $diskGB, in: HostInfo.diskRange, step: 8)
            Text("The disk only uses space on your Mac as the desktop fills it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.createPhase).font(.headline)
            ProgressView(value: model.createProgress)
            Text("\(Int(model.createProgress * 100))% · This can take a while. Keep your Mac plugged in.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 24)
    }

    private func fileChooser(_ url: URL?, types: [String], set: @escaping (URL) -> Void) -> some View {
        HStack {
            Text(url?.lastPathComponent ?? "No file chosen")
                .foregroundStyle(url == nil ? .secondary : .primary)
                .lineLimit(1).truncationMode(.middle)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let chosen = panel.url { set(chosen) }
            }
        }
    }

    private var canCreate: Bool { downloadMac || ipswURL != nil }

    private func create() {
        let source: AppModel.MacSource = downloadMac ? .downloadLatest : .ipsw(ipswURL!)
        createTask = Task {
            if let id = await model.createMac(source: source, name: name, cpu: cpu, memoryGB: memoryGB, diskGB: diskGB) {
                onDone(id)
            }
        }
    }
}
