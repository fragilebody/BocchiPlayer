//
//  DeviceParts.swift
//  BocchiPlayer
//
//  What Settings ▸ Devices shows on the Mac and on iOS: a paired device, the code for a new one, and the question
//  before joining others.
//

import Accessibility
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairedDeviceRow: View {
    let device: SyncedDevices.Device
    @ScaledMetric(relativeTo: .title3) private var iconWidth = 28

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: iconWidth).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                Text("Last here \(device.seen, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch device.kind {
        case .mac: "macbook"
        case .iPhone: "iphone"
        case .iPad: "ipad"
        }
    }
}

/// What went wrong. Only the sign is red, as small red text is hard to read. VoiceOver says it at once.
struct DeviceProblem: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityHidden(true)
            Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}

/// Syncs often while it is shown, so that it is over as soon as the new device is there.
struct PairingCodeView: View {
    private let devices = PairedDevices.shared
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 14) {
            if let problem {
                Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again") { Task { await show() } }
            } else if let code = devices.code {
                QRCode(text: code.text)
                    .frame(width: 210, height: 210)
                    .accessibilityElement()
                    .accessibilityLabel("Pairing code")
                    .accessibilityAddTraits(.isImage)
                Text("On your iPhone or iPad, open BocchiPlayer's Settings, choose Devices, and scan this code. It works once, for 10 minutes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().frame(width: 210, height: 210)
            }
        }
        .task { await show() }
        .task(id: devices.code?.text) {
            guard let code = devices.code else { return }
            while !Task.isCancelled, Date() < code.expires {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { devices.syncNow() }
            }
            if !Task.isCancelled { await show() }
        }
        .onDisappear { devices.hideCode() }
    }

    private func show() async {
        problem = nil
        do { try await devices.showCode() } catch { problem = error.localizedDescription }
    }
}

struct QRCode: View {
    let text: String
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            // White in dark mode too: cameras want dark on light.
            RoundedRectangle(cornerRadius: 12).fill(.white)
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().padding(14)
            }
        }
        .task(id: text) {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            guard let output = filter.outputImage else { return }
            image = CIContext().createCGImage(output, from: output.extent)
        }
    }
}

/// Asks before this device joins the one a code came from.
struct JoinQuestion: ViewModifier {
    @Binding var offer: PairingCode.Offer?
    let failed: (Error) -> Void

    func body(content: Content) -> some View {
        content.alert("Pair with “\(offer?.from ?? "")”?", isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } }),
                      presenting: offer) { offer in
            Button("Pair") {
                do { try PairedDevices.shared.join(offer) } catch { failed(error) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Your history, resume points and sources will be the same on both. Only pair with a device of your own: it can add sources here.")
        }
    }
}

extension PairedDevices {
    var status: String {
        if let problem { return problem }
        if isSyncing, lastSync == nil { return "Syncing…" }
        guard let lastSync else { return "Not synced yet" }
        return Date().timeIntervalSince(lastSync) < 60 ? "Synced just now" : "Synced \(lastSync.formatted(.relative(presentation: .named)))"
    }

    var oversizedNote: String? {
        oversizedSources.isEmpty ? nil : "\(oversizedSources.formatted(.list(type: .and))) can't be synced: too much is saved in its settings."
    }

    static let explanation = "Keeps your history, resume points and sources the same on your Mac, iPhone and iPad. They go through BocchiPlayer's own server, encrypted so that only your devices can read them. When off, nothing is sent."
}
