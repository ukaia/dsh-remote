import AVFoundation
import SwiftUI
import UIKit
import VisionKit

struct WelcomeView: View {
    @State private var isAdding = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Narwhal(width: 120, relativeTo: .title).foregroundStyle(Theme.label)
                VStack(spacing: 10) {
                    Text("DSH, in your pocket").font(.title.bold()).multilineTextAlignment(.center)
                    Text("Read chats, start work, and approve commands on your computer.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 18) {
                    PairingStep(number: 1, text: "On your computer, install the iPhone Remote plug-in in DSH.")
                    PairingStep(number: 2, text: "Open Settings, then iPhone Remote, and choose “Show pairing code”.")
                    PairingStep(number: 3, text: "Scan the code here. Everything is encrypted between this device and your computer.")
                }
                Button { isAdding = true } label: {
                    Label("Scan Pairing Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.dshProminent).controlSize(.large)
                BackedUpMacs()
            }
            .padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        // On a tall screen the steps sit in the middle instead of at the top.
        .defaultScrollAnchor(.center, for: .alignment)
        .sheet(isPresented: $isAdding) { AddMacView() }
    }
}

#Preview("Welcome") {
    WelcomeView()
        .environment(AppModel())
}

private struct PairingStep: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number).font(.headline).foregroundStyle(.secondary).frame(minWidth: 18)
            Text(text)
        }
    }
}

struct AddMacView: View {
    /// A Mac this device knows already. Only its own code is accepted then.
    var again: MacSession?
    @Environment(\.dismiss) private var dismiss
    @State private var link: PairingLink?
    @State private var pasteFailed = false
    @State private var isOtherMac = false
    @State private var cameraAllowed: Bool?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Group {
                    if DataScannerViewController.isSupported, cameraAllowed == true {
                        CodeScanner { text in if link == nil, let found = PairingLink(text) { accept(found) } }
                    } else {
                        ContentUnavailableView {
                            Label("Camera not available", systemImage: "camera")
                        } description: {
                            Text(cameraAllowed == false ? "Allow camera access in Settings, or copy the pairing link on your computer and paste it here." : "Copy the pairing link on your computer and paste it here.")
                        } actions: {
                            if cameraAllowed == false, let settings = URL(string: UIApplication.openSettingsURLString) {
                                Link("Open Settings", destination: settings)
                            }
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 24))
                Text("In DSH on your computer, open Settings, then iPhone Remote, and choose “Show pairing code”.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                PasteButton(payloadType: String.self) { strings in
                    let found = strings.lazy.compactMap { PairingLink($0) }.first
                    if let found { accept(found) } else { pasteFailed = true }
                }
                .buttonBorderShape(.capsule)
            }
            .padding()
            .navigationTitle(again == nil ? "Add a Computer" : "Pair Again")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
            .navigationDestination(item: $link) { link in PairingProgressView(link: link) { dismiss() } }
            .alert("That is not a pairing link", isPresented: $pasteFailed) { Button("OK") {} } message: {
                Text("Copy the link from iPhone Remote in DSH's settings and try again.")
            }
        }
        .alert("That code is for another computer", isPresented: $isOtherMac) { Button("OK") {} } message: {
            Text("Show a pairing code on \(again?.name ?? ""), or use Add a Computer for a new one.")
        }
        .task { cameraAllowed = await AVCaptureDevice.requestAccess(for: .video) }
    }

    private func accept(_ found: PairingLink) {
        guard !isOtherMac else { return }
        if let again, found.hostID != again.id { isOtherMac = true } else { link = found }
    }
}

/// Shown when a pairing link opens the app, so a stray link cannot add a Mac on its own.
struct ConfirmPairingView: View {
    let link: PairingLink
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PairingProgressView(link: link) { dismiss() }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
    }
}

private struct PairingProgressView: View {
    let link: PairingLink
    let finish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var runner = ActionRunner()
    @State private var address = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("Computer", value: link.name)
                LabeledContent("Addresses") { Text(link.hosts.joined(separator: "\n")).multilineTextAlignment(.trailing) }
            } footer: {
                Text("This device will have full control of DSH on this computer: its chats, files, commands, and settings.")
            }
            Section {
                TextField("Optional", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            } header: { Text("Another address") } footer: {
                Text("Add a VPN name or address if you want to connect away from home.")
            }
            Section {
                Button {
                    runner.run {
                        try await app.pair(link, extraHost: address.trimmingCharacters(in: .whitespaces))
                        finish()
                    }
                } label: {
                    HStack(spacing: 10) {
                        if runner.isBusy { ProgressView() }
                        Text("Pair with This Computer")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.dshProminent).controlSize(.large).disabled(runner.isBusy)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
        .listCanvas()
        .navigationTitle("Pair")
        .navigationBarTitleDisplayMode(.inline)
        .errorAlert(runner)
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems { if let text = code.payloadStringValue { found(text) } }
        }
    }
}
