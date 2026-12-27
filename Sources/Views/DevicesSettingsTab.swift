//
//  DevicesSettingsTab.swift
//  BocchiPlayer
//
//  Settings ▸ Devices: pairing the user's own devices, and what they share.
//

import SwiftUI
import KitaCore

struct DevicesSettingsTab: View {
    @State private var devices = PairedDevices.shared
    @State private var isWorking = false
    @State private var error: String?
    @State private var isShowingCode = false
    @State private var isEnteringCode = false
    @State private var isAskingToReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Sync") {
                SwitchRow("Sync with my devices", isOn: Binding(get: { devices.isOn }, set: { $0 ? turnOn() : turnOff() }))
                    .disabled(isWorking)
                if devices.isOn {
                    Divider()
                    SwitchRow("History and resume points", isOn: $devices.syncsHistory)
                    Divider()
                    SwitchRow("Sources and their order", isOn: $devices.syncsSources)
                }
            } footer: {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(PairedDevices.explanation)
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !devices.isOn {
                        Button("Use a Code…") { isEnteringCode = true }
                            .help("Pair with a Mac that has this turned on")
                    }
                }
            }
            if let text = error ?? devices.problem { ProblemText(text) }
            if devices.isOn {
                SettingsCard(title: "Library") {
                    SwitchRow("Play this Mac's Library on my devices", isOn: $devices.sharesLibrary)
                } footer: {
                    Text("Your iPhone and iPad play the episodes on this Mac over your own network. Nothing goes through the server, and they can't change or delete anything.")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let problem = devices.sharingProblem { ProblemText(problem) }
                list
            }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isShowingCode) { CodeSheet() }
        .sheet(isPresented: $isEnteringCode) { EnterCodeSheet() }
        .confirmationDialog("Unpair all of your devices?", isPresented: $isAskingToReset) {
            Button("Reset Pairing", role: .destructive) { work { try await devices.reset() } }
        } message: {
            Text("What was synced is deleted from the server, and stays on each device. Do this when you have lost a device, then pair the others again.")
        }
    }

    private var list: some View {
        SettingsCard(title: "Your Devices") {
            if devices.others.isEmpty {
                Text("No other device yet.").foregroundStyle(.secondary).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(devices.others) { device in
                if device.id != devices.others.first?.id { Divider() }
                PairedDeviceRow(device: device).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button("Add a Device…") { isShowingCode = true }
                    Button("Sync Now") { devices.syncNow() }.disabled(devices.isSyncing)
                    Spacer()
                    Button("Reset Pairing…") { isAskingToReset = true }.disabled(isWorking)
                }
                TimelineView(.everyMinute) { _ in Text(footnote) }
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footnote: String {
        var parts = [devices.problem == nil ? devices.status + "." : nil].compactMap { $0 }
        if !devices.waitingSources.isEmpty {
            parts.append("Couldn't add \(devices.waitingSources.formatted(.list(type: .and))) from another device yet; it is tried again each time.")
        }
        return parts.joined(separator: " ")
    }

    private func turnOn() {
        work {
            try await devices.turnOn()
            isShowingCode = true
        }
    }

    private func turnOff() { work { await devices.turnOff() } }

    private func work(_ action: @escaping () async throws -> Void) {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ProblemText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.red).padding(.leading, 4).fixedSize(horizontal: false, vertical: true)
    }
}

private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 16)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.vertical, 8)
    }
}

private struct CodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let devices = PairedDevices.shared

    var body: some View {
        VStack(spacing: 18) {
            Text("Add a Device").font(.headline)
            PairingCodeView()
            HStack {
                // For another Mac, which has no way to scan.
                Button("Copy Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(devices.code?.text ?? "", forType: .string)
                }
                .disabled(devices.code == nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onChange(of: devices.others.map(\.id)) { before, now in
            if now.contains(where: { !before.contains($0) }) { dismiss() }
        }
    }
}

private struct EnterCodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var offer: PairingCode.Offer?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pair with Another Mac").font(.headline)
            Text("On the other Mac, choose Add a Device, then Copy Code, and paste it here.").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Code", text: $text).onSubmit(lookUp)
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue", action: lookUp).keyboardShortcut(.defaultAction).disabled(text.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 400)
        .modifier(JoinQuestion(offer: $offer) { error = $0.localizedDescription })
        .onChange(of: PairedDevices.shared.isOn) { dismiss() }
    }

    private func lookUp() {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do { offer = try await PairedDevices.shared.lookUp(text) } catch { self.error = error.localizedDescription }
        }
    }
}
