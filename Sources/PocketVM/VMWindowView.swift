import PocketVMCore
import SwiftUI
import Virtualization

/// One VM's screen. Closing this window leaves the VM running.
struct VMWindowView: View {
    let id: UUID
    @Environment(AppModel.self) private var model

    private var runner: VMRunner? { model.runners[id] }

    var body: some View {
        Group {
            if let vm = runner?.virtualMachine {
                VMDisplay(virtualMachine: vm)
            } else {
                placeholder
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .navigationTitle(model.config(id)?.name ?? "Desktop")
        .toolbar {
            ToolbarItemGroup {
                if runner?.isActive == true {
                    Button { model.stop(id) } label: { Label("Stop", systemImage: "stop.fill") }
                        .help("Ask the desktop to shut down")
                    Button { Task { await model.forceStop(id) } } label: { Label("Force Stop", systemImage: "power") }
                        .help("Turn the desktop off immediately")
                } else {
                    Button { Task { await model.start(id) } } label: { Label("Start", systemImage: "play.fill") }
                        .disabled(model.config(id) == nil)
                }
            }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            if runner?.state == .starting {
                ProgressView()
                Text("Starting…").foregroundStyle(.secondary)
            } else {
                Image(systemName: "power").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(model.config(id) == nil ? "This desktop no longer exists." : "This desktop is stopped.")
                    .font(.title3)
                if case let .failed(message) = runner?.state {
                    Text(message).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                if model.config(id) != nil {
                    Button("Start") { Task { await model.start(id) } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hosts Apple's VM display view (keyboard, mouse and screen of the guest).
struct VMDisplay: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = true
        view.virtualMachine = virtualMachine
        return view
    }

    func updateNSView(_ view: VZVirtualMachineView, context: Context) {
        if view.virtualMachine !== virtualMachine {
            view.virtualMachine = virtualMachine
        }
    }
}
