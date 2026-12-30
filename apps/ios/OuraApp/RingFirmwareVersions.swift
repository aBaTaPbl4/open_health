import SwiftUI

struct RingFirmwareVersions: View {
    let serial: String
    let hardware: String
    let current: RingFirmware
    let published: [RingFirmware]
    let backup: RingFirmware?
    @State private var catalog: RingFirmwareCatalog?
    @State private var showingVersions = false
    @State private var historyFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let catalog {
                Button {
                    showingVersions = true
                } label: {
                    Label("Choose firmware version", systemImage: "list.bullet")
                }
                switch catalog.target.change(from: current) {
                case .same:
                    ObsStat(label: "last known version", value: current.description)
                    Text("Open Oura cannot install firmware yet. A data backup cannot restore firmware.")
                case .upgrade:
                    ObsStat(label: "upgrade target", value: catalog.target.description)
                    Text("Installation is unavailable. We have no verified package or return path to \(current.description).")
                case .rollback:
                    ObsStat(label: "rollback target", value: catalog.target.description)
                    Text("Rollback is unavailable. We have no verified package or supported way to install this older version.")
                }
            }
        }
        .onAppear {
            var choices = RingFirmwareCatalog(serial: serial, hardware: hardware, current: current, defaults: .standard)
            choices.record([])
            choices.published = published
            choices.backup = backup
            catalog = choices
        }
        .onChange(of: published) { _, versions in catalog?.published = versions }
        .onChange(of: backup) { _, version in catalog?.backup = version }
        .sheet(isPresented: $showingVersions) {
            if let catalog {
                versionList(catalog)
                    .task {
                        historyFailed = false
                        let file = DB.url
                        do {
                            let versions = try await Task.detached(priority: .userInitiated) { [serial] in
                                try RingFirmwareBackup.recordedVersions(file: file, serial: serial)
                            }.value
                            guard !Task.isCancelled else { return }
                            self.catalog?.record(versions)
                        } catch {
                            dlog("firmware", "Could not read the ring version history. \(error)")
                            historyFailed = true
                        }
                    }
            }
        }
    }

    private func versionList(_ choices: RingFirmwareCatalog) -> some View {
        let local = choices.choices.filter { !published.contains($0) || choices.previous.contains($0) || $0 == backup }
        let other = published.filter { !local.contains($0) }
        return NavigationStack {
            List {
                Section {
                    LabeledContent("Ring 4 hardware", value: choices.hardware)
                    LabeledContent("Last known version", value: current.description)
                    LabeledContent("Target version", value: choices.target.description)
                } footer: {
                    Text("Selecting a target saves it for this ring on this iPhone. It never starts an installation.")
                }
                Section {
                    rows(local, choices: choices)
                    if historyFailed {
                        Text("Could not read past versions. Sync your ring and try again.").foregroundStyle(Obs.bad)
                    }
                } header: {
                    Text("Ring records and reports")
                } footer: {
                    Text("A reported version does not confirm that your ring accepts a rollback.")
                }
                Section("Oura release notes") {
                    if published.isEmpty {
                        Text("Use Check Ring 4 firmware to load the public release list.")
                    } else {
                        rows(other, choices: choices)
                    }
                }
            }
            .navigationTitle("Firmware versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingVersions = false }
                }
            }
        }
        .tint(Obs.trace)
    }

    private func rows(_ versions: [RingFirmware], choices: RingFirmwareCatalog) -> some View {
        ForEach(versions, id: \.self) { version in
            Button {
                catalog?.select(version)
                showingVersions = false
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(version.description).monospacedDigit().foregroundStyle(.primary)
                        Text(choices.source(for: version)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if version == choices.target {
                        Image(systemName: "checkmark").accessibilityLabel("Selected")
                    }
                }
            }
        }
    }
}
