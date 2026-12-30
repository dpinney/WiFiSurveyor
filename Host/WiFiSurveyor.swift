import SwiftUI

@main
struct WiFiSurveyorApp: App {
    var body: some Scene { WindowGroup { SurveyView() } }
}

private func timeText(_ ms: Double?) -> String {
    guard let ms else { return "—" }
    return ms.formatted(.number.precision(.fractionLength(1))) + " ms"
}

struct SurveyView: View {
    @StateObject private var model = SurveyModel()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                if let run = model.run {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(run.room, systemImage: "mappin.and.ellipse").font(.title2.bold())
                            Text(run.warmed ? "Measuring · \(run.samples.count) of \(Run.size)" : "Checking target…")
                            ProgressView(value: Double(run.samples.count), total: Double(Run.size))
                            Stats(samples: run.samples)
                        }
                        .padding(.vertical, 8)
                        Button("Cancel measurement", role: .cancel) { model.stop() }
                    }
                } else {
                    target
                    room
                }
                if let site = model.site {
                    let points = model.history.points(at: site)
                    if !points.isEmpty {
                        comparison(points)
                    }
                }
                if model.run == nil {
                    Section {
                        NavigationLink {
                            HistoryView(model: model)
                        } label: {
                            Label("History (\(model.history.records.count))", systemImage: "clock.arrow.circlepath")
                        }
                        NavigationLink("How to measure") { GuideView() }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Wi-Fi Surveyor")
            .onChange(of: phase) { _, next in
                if next == .background && model.run != nil { model.stop("Measurement stopped in the background.") }
            }
        }
    }

    private var target: some View {
        Section {
            HStack {
                Image(systemName: model.wifi ? "wifi" : "wifi.slash")
                    .foregroundStyle(model.wifi ? Color.blue : Color.orange)
                TextField("Site name", text: $model.name)
                    .accessibilityLabel("Site name")
                Text(model.wifi ? "Wi-Fi" : "Join Wi-Fi").font(.caption.bold()).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Local IPv4 address", text: $model.address)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityLabel("Router or device IPv4 address")
                Divider()
                TextField("Port", text: $model.port)
                    .keyboardType(.numberPad)
                    .frame(maxWidth: 68).accessibilityLabel("TCP port")
            }
        } header: {
            Text("Local target")
        } footer: {
            if model.site == nil {
                Text("Use a private IPv4 address and an open TCP port. Find Router in Settings → Wi-Fi → ⓘ. Use only a device you control.")
            } else {
                Text("Keep the same device and port across rooms. First test near the router.")
            }
        }
    }

    private var room: some View {
        Section {
            TextField("Room or point, e.g. Kitchen", text: $model.room)
                .accessibilityLabel("Room or survey point")
            Button { model.measure() } label: {
                Label("Measure 10 connections", systemImage: "waveform.path.ecg")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.ready)
            if let message = model.message {
                Text(message).font(.subheadline)
            }
        } header: {
            Text("Survey point")
        } footer: {
            Text("Measures TCP connection time and failed attempts. No signal strength or packet loss estimates.")
        }
    }

    private func comparison(_ points: [Reading]) -> some View {
        let maximum = points.compactMap { $0.summary.median }.max() ?? 1
        return Section {
            ForEach(points) { point in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(point.room).font(.headline)
                        Spacer()
                        Text(point.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    if let median = point.summary.median {
                        ProgressView(value: median, total: max(0.1, maximum))
                            .accessibilityLabel("Median TCP time")
                            .accessibilityValue(timeText(median))
                    }
                    Stats(samples: point.samples)
                    if model.run == nil {
                        Button("Repeat here", systemImage: "arrow.clockwise") {
                            model.select(point)
                            model.measure()
                        }
                        .buttonStyle(.borderless).font(.subheadline)
                        .disabled(!model.wifi || !model.readable)
                    }
                }
                .padding(.vertical, 6)
            }
        } header: {
            Text("Latest per room")
        } footer: {
            Text("Shorter bars mean faster median connection times. P90 is the 90th percentile of successful attempts.")
        }
    }
}

struct Stats: View {
    let samples: [Attempt]

    var body: some View {
        let stats = Summary(samples)
        let columns = [GridItem(.adaptive(minimum: 78), spacing: 5, alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            metric("Median", timeText(stats.median))
            metric("P90", timeText(stats.p90))
            metric("Failed", "\(stats.failed)/\(stats.count)")
                .foregroundStyle(stats.failed > 0 ? Color.orange : Color.primary)
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

struct HistoryView: View {
    @ObservedObject var model: SurveyModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if model.history.records.isEmpty && model.readable {
                ContentUnavailableView("No measurements", systemImage: "wifi", description: Text("Completed surveys appear here."))
            }
            ForEach(model.history.records) { record in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.room).font(.headline)
                        Text("\(record.site.name) · \(record.site.target.display)")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Stats(samples: record.samples)
                    }
                    DisclosureGroup("Connection details") {
                        ForEach(Array(record.samples.enumerated()), id: \.offset) { index, sample in
                            LabeledContent("Attempt \(index + 1)", value: description(sample))
                                .font(.subheadline).monospacedDigit()
                        }
                    }
                    Button("Use this setup") {
                        model.select(record)
                        dismiss()
                    }
                    Button("Delete reading", role: .destructive) { model.remove(record.id) }
                } header: {
                    Text(record.date.formatted(date: .abbreviated, time: .standard))
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            if !model.history.records.isEmpty || !model.readable {
                Button("Clear all", role: .destructive) { model.showClear = true }
            }
        }
        .confirmationDialog("Delete all saved surveys from this iPhone?", isPresented: $model.showClear, titleVisibility: .visible) {
            Button("Delete all surveys", role: .destructive) { model.clear() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func description(_ sample: Attempt) -> String {
        switch sample {
        case .connected(let ms): return timeText(ms)
        case .timedOut: return "Timed out"
        case .refused: return "Refused by device"
        case .unavailable: return "Unavailable"
        }
    }
}

struct GuideView: View {
    var body: some View {
        List {
            Section("Set up once per site") {
                Text("Enter a site name, the private IPv4 address of a device on your Wi-Fi subnet and a TCP port you know is open. A router’s HTTPS settings page often uses port 443. A wired device makes a useful fixed reference.")
                Text("Tap Measure and allow Local Network access. If denied, enable it under Settings → Privacy & Security → Local Network. A refused connection means you need to check the target port.")
            }
            Section("Compare rooms") {
                Text("Start near the router. Keep the phone still until the run completes. Change only the room name at the next point. Use a different site name on another network, even if the router address is identical.")
                Text("Each run skips an initial connection, then makes ten TCP attempts with a 1.5 second deadline each. Target load, retransmissions and interference can all affect timing. A failure may also mean the service stopped.")
                Text("If Wi-Fi disconnects entirely, incomplete runs are discarded. Only connected points can be compared. After moving an access point, repeat the same rooms and compare History.")
            }
            Section("On this iPhone") {
                Text("Only your chosen target receives connection attempts. The app sends no application data. Sites, addresses, room labels and the latest 300 runs are saved locally. Use History to delete them.")
            }
        }
        .navigationTitle("How to measure")
    }
}
