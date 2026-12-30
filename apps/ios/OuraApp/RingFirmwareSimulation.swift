import SwiftUI

struct RingFirmwareSimulation {
    enum Scenario: String, CaseIterable {
        case interruption = "Connection loss"
        case lostProgress = "Connection loss with lost progress"
        case damaged = "Damaged file"
        case unchanged = "Version did not change"
        case declined = "Rollback denied"
        case normal = "No interruptions"
    }

    enum Phase: Equatable {
        case idle, transferring, disconnected, verifying, complete, cancelled
        case failed(Failure)
    }

    enum Failure: String {
        case lostProgress = "The test ring lost data. Start a new simulation."
        case damaged = "The test ring rejected damaged data. Try another scenario."
        case unchanged = "The test ring still reports the original version. Check the result."
        case declined = "The test ring refused the rollback. Keep the current version."
    }

    let current: RingFirmware
    let target: RingFirmware
    private(set) var phase: Phase = .idle
    private(set) var scenario: Scenario = .interruption
    private(set) var confirmed = 0
    private(set) var reportedVersion: RingFirmware?
    private var received: [UInt8] = []
    private static let sample = Array(UInt8(0)..<20)
    var total: Int { Self.sample.count }

    init(current: RingFirmware, target: RingFirmware) {
        self.current = current
        self.target = target
    }

    var scenarios: [Scenario] {
        Scenario.allCases.filter { $0 != .declined || target < current }
    }

    var active: Bool {
        phase == .transferring || phase == .disconnected || phase == .verifying
    }

    mutating func start(_ test: Scenario) {
        guard !active, target != current, target >= RingFirmwareCatalog.minimumTarget, scenarios.contains(test) else { return }
        self = Self(current: current, target: target)
        scenario = test
        phase = test == .declined ? .failed(.declined) : .transferring
    }

    mutating func advance() {
        switch phase {
        case .transferring:
            let block = Self.sample[confirmed]
            received.append(scenario == .damaged && confirmed == 0 ? 255 : block)
            confirmed += 1
            if confirmed == total / 2, scenario == .interruption || scenario == .lostProgress {
                if scenario == .lostProgress { received.removeAll() }
                phase = .disconnected
            } else if confirmed == total {
                phase = .verifying
            }
        case .verifying:
            guard received == Self.sample else {
                phase = .failed(.damaged)
                return
            }
            reportedVersion = scenario == .unchanged ? current : target
            phase = reportedVersion == target ? .complete : .failed(.unchanged)
        default:
            return
        }
    }

    mutating func reconnect() {
        guard phase == .disconnected else { return }
        phase = received.elementsEqual(Self.sample.prefix(confirmed)) ? .transferring : .failed(.lostProgress)
    }

    mutating func cancel() {
        if active { phase = .cancelled }
    }
}

struct FirmwareSimulationView: View {
    @State var test: RingFirmwareSimulation
    @State private var scenario = RingFirmwareSimulation.Scenario.interruption

    private var status: String {
        switch test.phase {
        case .idle: return "Choose a scenario and start the simulation."
        case .transferring: return "Sending test data."
        case .disconnected: return "Simulated connection lost. Reconnect to check progress."
        case .verifying: return "Checking the test data and version."
        case .complete: return "Simulation complete. Your ring did not change."
        case .cancelled: return "Simulation cancelled. Start again to retry."
        case .failed(let reason): return reason.rawValue
        }
    }

    var body: some View {
        List {
            Section {
                Text("This simulation uses test data only. It never uses Bluetooth or your files.")
                LabeledContent("Test version", value: test.current.description)
                LabeledContent("Target version", value: test.target.description)
                Picker("Scenario", selection: $scenario) {
                    ForEach(test.scenarios, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .disabled(test.active)
                .onChange(of: scenario) { _, _ in
                    test = RingFirmwareSimulation(current: test.current, target: test.target)
                }
            }
            Section("Simulated transfer") {
                ProgressView(value: Double(test.confirmed), total: Double(test.total))
                    .tint(Obs.ink)
                    .accessibilityLabel("Simulated transfer")
                LabeledContent("Confirmed blocks", value: "\(test.confirmed) / \(test.total)")
                Text(status)
                if let version = test.reportedVersion {
                    LabeledContent("Test ring reported", value: version.description)
                }
                if test.active {
                    if test.phase == .disconnected {
                        Button("Reconnect test ring", systemImage: "link") { test.reconnect() }
                    }
                    Button("Cancel simulation", systemImage: "stop.circle", role: .cancel) { test.cancel() }
                } else {
                    Button("Start simulation", systemImage: "play.circle") { test.start(scenario) }
                }
            }
        }
        .navigationTitle("Update simulator")
        .tint(Obs.ink)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: test.phase) {
            while test.phase == .transferring || test.phase == .verifying {
                do {
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                test.advance()
            }
        }
    }
}
