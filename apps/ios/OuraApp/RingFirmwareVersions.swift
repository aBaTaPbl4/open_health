import SwiftUI

struct RingFirmwareVersions: View {
    let serial: String
    let hardware: String
    let current: RingFirmware
    let published: [RingFirmware]
    let battery: Int?
    let history: FirmwareHistoryReview
    let lastSuccessfulSyncAt: Date?
    private var backup: RingFirmware? { history.comparison?.backupVersion }
    @State private var catalog: RingFirmwareCatalog?
    @State private var readings: RingFirmwareReadings?
    @State private var showingVersions = false
    @State private var historyFailed = false

    private var versionStatus: String {
        if history.canCheckHistory, readings?.confirmed(current, at: lastSuccessfulSyncAt) == true {
            return "The last sync read \(current.description) directly from this ring."
        }
        return "Showing a saved version. Sync again to confirm it with the ring."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let catalog {
                Text(versionStatus).foregroundStyle(Obs.muted)
                Button {
                    showingVersions = true
                } label: {
                    Label("Choose firmware version", systemImage: "list.bullet")
                }
                if let target = catalog.target, target != current {
                    if target.change(from: current) == .upgrade {
                        ObsStat(label: "upgrade target", value: target.description)
                        Text("Installation is unavailable. The ring may refuse a return to \(current.description).")
                    } else {
                        ObsStat(label: "rollback target", value: target.description)
                        Text("Rollback is unavailable. The ring may reject an older version.")
                    }
                } else {
                    ObsStat(label: "last known version", value: current.description)
                    Text("Open Oura cannot install firmware yet. A data backup cannot restore firmware.")
                }
                if let target = catalog.target {
                    FirmwareChecks(current: current, target: target, hardware: hardware, battery: battery,
                                   history: history, versionStatus: versionStatus)
                        .id(target)
                }
            }
        }
        .onChange(of: lastSuccessfulSyncAt, initial: true) { _, _ in
            let observed = RingFirmwareReadings(serial: serial, hardware: hardware, defaults: .standard)
            readings = observed
            var choices = RingFirmwareCatalog(serial: serial, hardware: hardware, current: current, defaults: .standard)
            choices.record(Set([observed.previous?.version, observed.latest?.version].compactMap { $0 }))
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
        let versions = choices.choices
        let local = versions.filter { !published.contains($0) || choices.previous.contains($0) || $0 == backup }
        let other = versions.filter { !local.contains($0) }
        return NavigationStack {
            List {
                Section {
                    LabeledContent("Ring 4 hardware", value: choices.hardware)
                    LabeledContent("Last known version", value: current.description)
                    LabeledContent("Target version", value: choices.target?.description ?? "None")
                    if current < RingFirmwareCatalog.minimumTarget, choices.target != nil {
                        Button("Clear target") {
                            catalog?.clearTarget()
                            showingVersions = false
                        }
                    }
                } footer: {
                    Text("Choose \(RingFirmwareCatalog.minimumTarget.description) or later. This saves your choice without starting an installation.")
                }
                if let latest = readings?.latest {
                    Section {
                        if let previous = readings?.previous {
                            LabeledContent("Last sync with \(previous.version.description)", value: previous.last.formatted())
                            LabeledContent("First sync with \(latest.version.description) after change", value: latest.first.formatted())
                        }
                        LabeledContent("Last sync with \(latest.version.description)", value: latest.last.formatted())
                    } header: {
                        Text("Direct readings")
                    } footer: {
                        Text("These dates show when each sync finished. The ring may have used other versions between syncs.")
                    }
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

struct FirmwareHistoryReview: View {
    let canCheckHistory: Bool
    let comparison: RingFirmwareBackup.Comparison?
    let comparisonError: String?

    var body: some View {
        Section("Ring history") {
            Text(canCheckHistory ? "The app recorded a complete sync. Sync again before an update."
                 : "Complete a sync with this ring before an update.")
            if let comparison {
                LabeledContent("Backup version", value: comparison.backupVersion.description)
                LabeledContent("Missing events at last comparison", value: String(comparison.missing))
                if comparison.missing > 0 { Text("Keep the backup and sync again.") }
            } else {
                Text(comparisonError ?? "No backup comparison yet. Use Compare with a backup under Ring history.")
            }
            Text("A backup cannot restore firmware or pairing.")
        }
    }
}

private struct FirmwareChecks: View {
    let current: RingFirmware
    let target: RingFirmware
    let hardware: String
    let battery: Int?
    let history: FirmwareHistoryReview
    let versionStatus: String
    @State private var reviewing = false
    @State private var picking = false
    @State private var files: [URL] = []
    @State private var result: RingFirmwarePackage?
    @State private var failure: String?

    private var review: some View {
        NavigationStack {
            List {
                Section("Ring 4") {
                    LabeledContent("Hardware", value: hardware)
                    LabeledContent("Last known version", value: current.description)
                    Text(versionStatus)
                    LabeledContent("Target version", value: target.description)
                    if let battery {
                        LabeledContent("Last known charge", value: "\(battery)%")
                        if battery <= 30 { Text("Charge the ring above 30% before an update.") }
                    } else {
                        Text("Charge unknown. Sync to check the battery.")
                    }
                }
                history
                Section("Firmware files") {
                    if let result {
                        Text("The filename, size and checksum match the manifest.")
                        LabeledContent("Version", value: result.declaredVersion ?? "Not listed")
                        LabeledContent("Hardware", value: result.declaredHardware ?? "Not listed")
                    } else {
                        Text(failure ?? "No file check yet. Use Check local firmware files under Device.")
                    }
                    Text("The app cannot verify the publisher or device compatibility.")
                }
                Section("Installation unavailable") {
                    Text(target < current ? "The ring may refuse this rollback."
                         : "We cannot confirm a return to \(current.description) after this update.")
                    NavigationLink("Open update simulator") {
                        FirmwareSimulationView(test: RingFirmwareSimulation(current: current, target: target))
                    }
                }
            }
            .navigationTitle("Update review")
            .tint(Obs.ink)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { reviewing = false }
                }
            }
        }
    }

    var body: some View {
        if target != current {
            Button("Review firmware update", systemImage: "checklist") { reviewing = true }
                .disabled(!files.isEmpty)
                .sheet(isPresented: $reviewing) { review }
        }
        DisclosureGroup("Check local firmware files") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose the JSON manifest and its firmware file for \(target.description). The app only reads the selected files.")
                Button(files.isEmpty ? "Choose two files" : "Checking files…") {
                    result = nil
                    failure = nil
                    picking = true
                }
                .disabled(!files.isEmpty)
                if let result {
                    Text("The filename, size and SHA-256 checksum match the manifest.")
                    ObsStat(label: "manifest version", value: result.declaredVersion ?? "Not listed")
                    ObsStat(label: "manifest hardware", value: result.declaredHardware ?? "Not listed")
                    Text("This check cannot verify the publisher, compatibility or permission to install.")
                        .foregroundStyle(Obs.muted)
                }
                if let failure { Text(failure).foregroundStyle(Obs.bad) }
            }
            .padding(.top, 8)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { selection in
            switch selection {
            case .success(let urls):
                if urls.count == 2 { files = urls }
                else { failure = RingFirmwarePackage.Failure.files.rawValue }
            case .failure:
                failure = "Could not open the files. Select local copies in Files."
            }
        }
        .task(id: files) {
            guard !files.isEmpty else { return }
            defer { files = [] }
            let check = Task.detached(priority: .userInitiated) { [files, target, hardware] in
                try RingFirmwarePackage.inspect(files: files, target: target, hardware: hardware)
            }
            do {
                result = try await withTaskCancellationHandler {
                    try await check.value
                } onCancel: {
                    check.cancel()
                }
            } catch let reason as RingFirmwarePackage.Failure {
                failure = reason.rawValue
            } catch {
                if !Task.isCancelled { failure = "Could not read the files. Choose local copies and try again." }
            }
        }
    }
}
