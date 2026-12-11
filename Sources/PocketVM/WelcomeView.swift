import AppKit
import PocketVMCore
import SwiftUI

/// First screen when there is nothing to start yet: one button downloads macOS from Apple and sets it up.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    let onImport: () -> Void
    let onReady: (UUID) -> Void

    @State private var task: Task<Void, Never>?
    @State private var confirmingCancel = false

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Welcome to Cove").font(.largeTitle.bold())
            if model.isCreating { working } else { start }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var start: some View {
        VStack(spacing: 18) {
            Text("Cove runs a second, completely separate macOS in a window. Click the button and Cove downloads macOS straight from Apple and sets it up for you.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                begin()
            } label: {
                Label("Download and Install macOS", systemImage: "arrow.down.circle.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isBusy)
            Text("About a 25 GB download. You need about 70 GB free. It usually takes 30–90 minutes, depending on your internet.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.createError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Have a .cove file? Import it…", action: onImport)
                .buttonStyle(.link)
                .disabled(model.isBusy)
        }
    }

    private var working: some View {
        VStack(spacing: 14) {
            Text(model.createPhase).font(.headline)
            ProgressView(value: model.createProgress)
            Text("\(Int(model.createProgress * 100))%")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(model.isDownloading
                 ? "Keep your Mac plugged in and connected to the internet. If the connection drops, Cove picks up where it left off."
                 : "Almost there. This step can't be stopped, so keep Cove open.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.isDownloading {
                Button("Cancel Download") { confirmingCancel = true }
            }
        }
        .confirmationDialog("Stop downloading macOS?", isPresented: $confirmingCancel) {
            Button("Stop Download", role: .destructive) { task?.cancel() }
            Button("Keep Downloading", role: .cancel) {}
        } message: {
            Text("What has been downloaded so far will be thrown away.")
        }
    }

    private func begin() {
        let d = HostInfo.defaults(host: HostInfo.current)
        task = Task {
            if let id = await model.createMac(source: .downloadLatest, name: "macOS",
                                              cpu: d.cpu, memoryGB: d.memoryGB, diskGB: d.diskGB) {
                onReady(id)
            }
        }
    }
}
