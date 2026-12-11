import AppKit
import PocketVMCore
import SwiftUI
import UniformTypeIdentifiers

/// The main window: every VM, with buttons to run and manage them.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var selection: UUID?
    @State private var showingNewVM = false
    @State private var editing: VMConfig?
    @State private var confirmingDelete: VMConfig?
    @State private var confirmingExport: VMConfig?

    private var selected: VMConfig? { selection.flatMap { model.config($0) } }

    var body: some View {
        content
            .frame(minWidth: 560, minHeight: 320)
            .toolbar { toolbar }
            .sheet(isPresented: $showingNewVM) {
                NewVMSheet { id in
                    showingNewVM = false
                    if let id {
                        selection = id
                        startAndShow(id)
                    }
                }
                .environment(model)
            }
            .sheet(item: $editing) { config in
                SettingsSheet(config: config).environment(model)
            }
            .confirmationDialog("Delete \"\(confirmingDelete?.name ?? "")\"?", isPresented: deleteBinding,
                                presenting: confirmingDelete) { vm in
                Button("Move to Trash", role: .destructive) { model.delete(vm.id) }
            } message: { _ in
                Text("The desktop and its disk are moved to the Trash. You can restore them from there until you empty it.")
            }
            .sheet(isPresented: transferBinding) {
                TransferSheet().environment(model)
            }
            .onChange(of: model.transfer != nil) { _, active in
                // A window shows one sheet at a time: make room for the progress sheet (e.g. after a double-clicked file).
                if active {
                    showingNewVM = false
                    editing = nil
                }
            }
            .onChange(of: model.lastImportedID) { _, id in
                if let id { selection = id }
            }
            .alert("Export “\(confirmingExport?.name ?? "")”?", isPresented: exportBinding, presenting: confirmingExport) { vm in
                Button("Choose Where to Save…") { exportVM(vm) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The file will contain everything inside this desktop, including any accounts, passwords and files in it. To share a desktop with other people, export one that has never been started or signed in to.")
            }
            .alert("Cove", isPresented: errorBinding) {
                Button("OK") { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if model.vms.isEmpty && model.readyMade.isEmpty {
            WelcomeView(onImport: importVM) { id in
                selection = id
                startAndShow(id)
            }
        } else {
            List(selection: $selection) {
                ForEach(model.vms) { vm in
                    VMRow(vm: vm, state: model.runners[vm.id]?.state ?? .stopped)
                        .tag(vm.id)
                }
                // VMs that come with the app: listed from the first launch, set up the first time they are started.
                ForEach(model.readyMade) { item in
                    ReadyMadeRow(item: item, busy: model.isBusy) { startReadyMade(item) }
                        .selectionDisabled()
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let vm = model.config(id) { menuItems(for: vm) }
            } primaryAction: { ids in
                if let id = ids.first { startAndShow(id) }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Button { showingNewVM = true } label: { Label("New Desktop", systemImage: "plus") }
                .help("Create a new desktop")
        }
        ToolbarItem {
            Button { importVM() } label: { Label("Import Desktop", systemImage: "square.and.arrow.down") }
                .help("Import a ready-made desktop from a .cove file")
        }
        ToolbarItemGroup {
            if let vm = selected, model.isRunning(vm.id) {
                Button { openWindow(value: vm.id) } label: { Label("Show", systemImage: "macwindow") }
                    .help("Show this desktop's window")
                Button { model.stop(vm.id) } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Shut down this desktop")
            } else {
                Button { if let id = selection { startAndShow(id) } } label: { Label("Start", systemImage: "play.fill") }
                    .disabled(selected == nil)
                    .help("Start this desktop")
            }
            Menu {
                if let vm = selected { menuItems(for: vm) }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .disabled(selected == nil)
        }
    }

    @ViewBuilder private func menuItems(for vm: VMConfig) -> some View {
        let running = model.isRunning(vm.id)
        if running {
            Button("Show Window") { openWindow(value: vm.id) }
            Button("Stop") { model.stop(vm.id) }
            Button("Force Stop") { Task { await model.forceStop(vm.id) } }
        } else {
            Button("Start") { startAndShow(vm.id) }
        }
        Divider()
        Button("Settings…") { editing = vm }
        Button("Clone") { model.clone(vm.id) }.disabled(running)
        Button("Export…") { confirmingExport = vm }.disabled(running || !vm.installed)
        Button("Show in Finder") { model.showInFinder(vm.id) }
        Divider()
        Button("Delete…", role: .destructive) { confirmingDelete = vm }.disabled(running)
    }

    private func startReadyMade(_ item: AppModel.ReadyMade) {
        Task {
            if let id = await model.setUpReadyMade(item) {
                selection = id
                startAndShow(id)
            }
        }
    }

    private func startAndShow(_ id: UUID) {
        openWindow(value: id)
        if !model.isRunning(id) {
            Task { await model.start(id) }
        }
    }

    private func importVM() {
        let panel = NSOpenPanel()
        panel.title = "Import a desktop"
        panel.message = "Choose a .cove file, for example from a USB stick."
        panel.allowedContentTypes = [UTType(filenameExtension: VMPackage.fileExtension)].compactMap { $0 }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await model.importVM(from: url) }
    }

    private func exportVM(_ vm: VMConfig) {
        let panel = NSSavePanel()
        panel.title = "Export Desktop"
        panel.nameFieldStringValue = "\(vm.name).\(VMPackage.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: VMPackage.fileExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.exportVM(vm.id, to: url) }
    }

    private var transferBinding: Binding<Bool> {
        Binding(get: { model.transfer != nil }, set: { _ in })
    }

    private var exportBinding: Binding<Bool> {
        Binding(get: { confirmingExport != nil }, set: { if !$0 { confirmingExport = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } })
    }
}

/// One line in the VM list.
struct VMRow: View {
    let vm: VMConfig
    let state: VMRunner.State

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "apple.logo")
                .font(.title2)
                .frame(width: 32)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.name).font(.headline).lineLimit(1).truncationMode(.tail)
                Text("\(vm.os.displayName) · \(vm.cpuCount) CPU · \(vm.memoryGB) GB RAM · \(vm.diskGB) GB disk")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StatusLabel(vm: vm, state: state)
        }
        .padding(.vertical, 4)
    }
}

struct StatusLabel: View {
    let vm: VMConfig
    let state: VMRunner.State

    var body: some View {
        let (text, color): (String, Color) = {
            if !vm.installed { return ("Install incomplete", .orange) }
            switch state {
            case .stopped: return ("Stopped", .secondary)
            case .starting: return ("Starting…", .orange)
            case .running: return ("Running", .green)
            case .stopping: return ("Stopping…", .orange)
            case let .failed(message): return ("Stopped (error): \(message)", .red)
            }
        }()
        Label {
            Text(text).lineLimit(1).truncationMode(.tail)
        } icon: {
            Circle().fill(color).frame(width: 8, height: 8)
        }
        .font(.callout)
        .frame(maxWidth: 260, alignment: .trailing)
        .help(text)
    }
}

/// Progress for an import or export.
struct TransferSheet: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.transfer?.title ?? "Finishing…").font(.headline)
            ProgressView(value: model.transfer?.progress ?? 1)
            Text("\(Int((model.transfer?.progress ?? 1) * 100))% · \(model.transfer?.detail ?? "")")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { confirmingCancel = true }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled()
        // Esc or a stray click shouldn't throw away a long copy without asking.
        .confirmationDialog("Stop now?", isPresented: $confirmingCancel) {
            Button("Stop and Discard", role: .destructive) { model.cancelTransfer() }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text("What has been copied so far will be removed.")
        }
    }
}

/// A VM that comes with the app and has not been started on this Mac yet.
struct ReadyMadeRow: View {
    let item: AppModel.ReadyMade
    let busy: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "apple.logo")
                .font(.title2)
                .frame(width: 32)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                Text("macOS · already installed · the first start takes a minute or two to get ready")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Start", action: start)
                .buttonStyle(.borderedProminent)
                .disabled(busy)
        }
        .padding(.vertical, 4)
    }
}
