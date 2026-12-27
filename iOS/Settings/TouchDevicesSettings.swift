//
//  TouchDevicesSettings.swift
//  BocchiPlayer (iOS)
//
//  Settings ▸ Devices: pairing with the user's Mac by its code, and what the devices share.
//

import AVFoundation
import SwiftUI
import Vision
import VisionKit

struct TouchDevicesSettings: View {
    @State private var devices = PairedDevices.shared
    @State private var isPairing = false
    @State private var isShowingCode = false
    @State private var isAskingToReset = false
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        Form {
            if devices.isOn {
                Section("Your Devices") {
                    ForEach(devices.others) { PairedDeviceRow(device: $0) }
                    if devices.others.isEmpty { Text("No other device yet.").foregroundStyle(.secondary) }
                    Button("Add a Device…") { isShowingCode = true }
                }
                if devices.others.contains(where: { $0.sharesLibrary == true }) {
                    Section {
                        LabeledContent("Your Mac's Library", value: MacLibrary.shared.isReachable ? "Connected" : "Not reachable")
                    } footer: {
                        Text("Episodes on your Mac play from it while BocchiPlayer is open there and both are on the same Wi-Fi.")
                    }
                }
                Section {
                    Toggle("History and Resume Points", isOn: $devices.syncsHistory)
                    Toggle("Sources and Their Order", isOn: $devices.syncsSources)
                    Button("Sync Now") { devices.syncNow() }.disabled(devices.isSyncing)
                } header: { Text("Sync") } footer: {
                    TimelineView(.everyMinute) { _ in Text(footnote) }
                }
                Section {
                    Button("Turn Off on This Device") { work { await devices.turnOff() } }
                    Button("Reset Pairing…", role: .destructive) { isAskingToReset = true }
                }
                .disabled(isWorking)
            } else {
                Section {
                    Button("Pair with My Mac…", systemImage: "qrcode.viewfinder") { isPairing = true }
                } footer: {
                    Text(PairedDevices.explanation + "\n\nOn your Mac, open BocchiPlayer's Settings and turn it on in Devices. It shows a code to scan here.")
                }
            }
            if let text = error ?? (devices.isOn ? nil : devices.problem) { Section { DeviceProblem(text) } }
        }
        .navigationTitle("Devices")
        .sheet(isPresented: $isPairing) { PairSheet() }
        .sheet(isPresented: $isShowingCode) { TouchCodeSheet() }
        .confirmationDialog("Unpair all of your devices?", isPresented: $isAskingToReset, titleVisibility: .visible) {
            Button("Reset Pairing", role: .destructive) { work { try await devices.reset() } }
        } message: {
            Text("What was synced is deleted from the server, and stays on each device. Do this when you have lost a device, then pair the others again.")
        }
    }

    private var footnote: String {
        var parts = [devices.status]
        if !devices.waitingSources.isEmpty {
            parts.append("Couldn't add \(devices.waitingSources.formatted(.list(type: .and))) yet; it is tried again each time.")
        }
        if let note = devices.oversizedNote { parts.append(note) }
        return parts.count == 1 ? parts[0] : parts[0] + ". " + parts.dropFirst().joined(separator: " ")
    }

    private func work(_ action: @escaping () async throws -> Void) {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct TouchCodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let devices = PairedDevices.shared

    var body: some View {
        NavigationStack {
            ScrollView { PairingCodeView().padding(24).frame(maxWidth: .infinity) }
                .navigationTitle("Add a Device")
                .toolbarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: devices.others.map(\.id)) { before, now in
            if now.contains(where: { !before.contains($0) }) { dismiss() }
        }
    }
}

/// Scans the code the Mac shows. Only here: a link that pairs could come from anyone.
private struct PairSheet: View {
    private enum Camera { case asking, ready, refused, missing }

    @Environment(\.dismiss) private var dismiss
    @State private var camera = Camera.asking
    @State private var text = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var offer: PairingCode.Offer?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch camera {
                    case .asking: ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                    case .ready:
                        CodeScanner(isPaused: isWorking || offer != nil) { lookUp($0) }
                            .frame(height: 300)
                            .listRowInsets(EdgeInsets())
                            .accessibilityElement()
                            .accessibilityLabel("Camera, looking for the code")
                    case .refused:
                        Text("BocchiPlayer may not use the camera. Allow it in the Settings app, or paste the code.")
                        Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                    case .missing: Text("This device can't scan codes. Paste the code instead.").foregroundStyle(.secondary)
                    }
                } footer: {
                    if let error { DeviceProblem(error) } else { Text("Point the camera at the code in BocchiPlayer's Settings on your Mac.") }
                }
                Section("Or Paste the Code") {
                    TextField("Code", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { lookUp(text) }
                    Button("Continue") { lookUp(text) }.disabled(text.isEmpty || isWorking)
                }
            }
            .navigationTitle("Pair")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .close) { dismiss() } } }
        }
        .modifier(JoinQuestion(offer: $offer) { error = $0.localizedDescription })
        .task { await prepare() }
        .onChange(of: PairedDevices.shared.isOn) { dismiss() }
    }

    private func prepare() async {
        guard DataScannerViewController.isSupported else { return camera = .missing }
        camera = await AVCaptureDevice.requestAccess(for: .video) ? .ready : .refused
    }

    private func lookUp(_ code: String) {
        guard !isWorking, offer == nil else { return }
        isWorking = true
        error = nil
        Task {
            do { offer = try await PairedDevices.shared.lookUp(code) } catch {
                self.error = error.localizedDescription
                // Time to read it: the camera still sees the same code.
                try? await Task.sleep(for: .seconds(2))
            }
            isWorking = false
        }
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let isPaused: Bool
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        if isPaused { scanner.stopScanning() } else if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                if let text = code.payloadStringValue { return found(text) }
            }
        }
    }
}
