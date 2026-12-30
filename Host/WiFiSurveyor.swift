import SwiftUI
import UniformTypeIdentifiers

@main
struct WiFiSurveyorApp: App {
    var body: some Scene { WindowGroup { SurveyView() } }
}

private func timeText(_ ms: Double?) -> String {
    guard let ms else { return "—" }
    return ms.formatted(.number.precision(.fractionLength(1))) + " ms"
}

private extension Attempt {
    var description: String {
        switch self {
        case .connected(let ms): return timeText(ms)
        case .timedOut: return "Timed out"
        case .refused: return "Refused by device"
        case .unavailable: return "Unavailable"
        }
    }
}

private extension Color {
    static let midnight = Color(red: 0.065, green: 0.12, blue: 0.245)
    static let ice = Color(red: 0.43, green: 0.83, blue: 1)
    static let lime = Color(red: 0.81, green: 1, blue: 0.37)
}

private extension View {
    func panel() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
    func page() -> some View {
        background(Color(uiColor: .systemGroupedBackground))
    }
    func largeAction() -> some View {
        font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
    }
}

struct SurveyView: View {
    @StateObject private var model = SurveyModel()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Color.clear.frame(height: 0).id("top")
                        if let run = model.run {
                            live(run)
                        } else {
                            if let message = model.message { notice(message) }
                            if model.readable {
                                if let result = model.result {
                                    resultView(result)
                                } else {
                                    destination
                                    controls
                                }
                                if let site = model.site, !model.history.points(at: site).isEmpty {
                                    RoomList(history: model.history, site: site) { model.sheet = .detail($0) }
                                        .disabled(model.unsaved)
                                } else if model.result == nil {
                                    exampleLink
                                }
                            }
                        }
                    }
                    .padding(.horizontal).padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.run != nil) { _, _ in
                    typing = false
                    proxy.scrollTo("top", anchor: .top)
                }
            }
            .page()
            .navigationTitle("Wi-Fi Surveyor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.run == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("How to measure", systemImage: "questionmark.circle") { model.sheet = .guide }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("History", systemImage: "clock.arrow.circlepath") { model.sheet = .history }
                            .disabled(model.unsaved)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
            .sheet(item: $model.sheet) { sheet in
                NavigationStack {
                    switch sheet {
                    case .setup: SetupView(model: model)
                    case .history: HistoryView(model: model)
                    case .guide: GuideView()
                    case .example: ExampleView()
                    case .detail(let reading):
                        ReadingDetail(record: reading, history: model.history, model: model)
                            .toolbar { DoneButton() }
                    }
                }
            }
            .sensoryFeedback(.success, trigger: model.result?.id) { _, next in
                next != nil && model.result?.summary.failed == 0 && !model.unsaved
            }
            .onChange(of: phase) { _, next in
                if next == .background { model.background() }
                if next == .active { model.resume() }
            }
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                typing = false
                model.sheet = .setup
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: model.wifi ? "wifi" : "wifi.slash")
                        .font(.title2).foregroundStyle(model.wifi ? Color.lime : Color.yellow)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.setup.name).font(.title3.bold())
                        Text(model.site.map { (model.setup.useRouter ? "Router · " : "") + $0.target.display }
                             ?? (model.wifi ? "Choose a device" : "Join Wi-Fi to measure"))
                            .font(.subheadline.monospacedDigit()).foregroundStyle(Color.ice)
                    }
                    Spacer(minLength: 0)
                    Text("Edit").font(.subheadline.bold()).foregroundStyle(Color.ice)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit the site, device and TCP port")
            if !model.wifi {
                Text("Connect to a Wi-Fi network you control.").font(.subheadline)
            } else if model.link == nil {
                Text("This network needs a local IPv4 address.").font(.subheadline)
            } else if let issue = model.setup.issue(on: model.link) {
                Text(issue).font(.subheadline)
            } else if model.setup.useRouter {
                Text("Suggested by iOS. Port 443 is a starting point.").font(.caption)
            }
        }
        .foregroundStyle(.white).padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.midnight, in: RoundedRectangle(cornerRadius: 20))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Where are you?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            HStack {
                TextField("Room or survey point", text: $model.room)
                    .accessibilityLabel("Room or survey point")
                    .focused($typing).submitLabel(.done)
                    .onSubmit { typing = false }
                if !model.room.isEmpty {
                    Button("Clear room", systemImage: "xmark.circle.fill") {
                        model.room = ""
                        typing = true
                    }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.history.suggestedRooms(at: model.site), id: \.self) { name in
                        let selected = name.lowercased() == model.room.lowercased()
                        Button {
                            typing = false
                            model.room = name
                        } label: {
                            HStack(spacing: 4) {
                                if selected { Image(systemName: "checkmark") }
                                Text(name)
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.tint.opacity(selected ? 0.16 : 0.07), in: Capsule())
                            .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            if !model.room.isEmpty && Site.clean(model.room) == nil {
                Text("Use a room name with 1 to 48 characters.").font(.footnote)
            }
            Button { typing = false; model.measure() } label: {
                Label(model.message == nil ? "Measure here" : "Try again", systemImage: "waveform.path.ecg")
                    .largeAction()
            }
            .buttonStyle(.borderedProminent).disabled(!model.ready)
            Text("Checks one device, then times 10 TCP connections. Use a device you control. No signal strength or speed test.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .panel()
    }

    private var exampleLink: some View {
        Button { model.sheet = .example } label: {
            HStack {
                Image(systemName: "chart.bar.xaxis").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Explore a sample survey").font(.headline)
                    Text("Three rooms · Simulated data").foregroundStyle(.secondary).font(.subheadline)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .panel()
        }
    }

    private func notice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "info.circle").font(.subheadline)
            if model.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
            } else if !model.readable {
                Button("Retry loading history") { model.readHistory() }
            } else if !model.unsaved && !model.storageError && model.wifi {
                Button("Edit site and device") { model.sheet = .setup }
            }
        }.panel()
    }

    private func live(_ run: Run) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(run.room).font(.largeTitle.bold())
            Text("\(run.site.name) · \(run.site.target.display)").foregroundStyle(.secondary)
            Instrument(samples: run.samples, checking: !run.warmed)
            if run.warmed {
                Text("Hold still and keep the app open. Each attempt can take up to 1.5 seconds. A cross marks a failure.")
            } else {
                Text("Allow Local Network access if asked. This check won’t count toward your results.")
            }
            Button(role: .cancel) { model.stop() } label: {
                Text("Cancel measurement").largeAction()
            }.buttonStyle(.bordered)
        }
    }

    private func resultView(_ record: Reading) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(model.unsaved ? "Unsaved reading" : "Saved on this iPhone",
                  systemImage: model.unsaved ? "exclamationmark.triangle" : "checkmark.circle.fill")
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(record.room).font(.largeTitle.bold())
            Text("\(record.site.name) · \(record.site.target.display)").font(.subheadline).foregroundStyle(.secondary)
            Instrument(samples: record.samples)
            if model.unsaved {
                Button { model.saveResult() } label: { Text("Retry saving").largeAction() }
                    .buttonStyle(.borderedProminent)
                DiscardButton(model: model)
            } else {
                if let prior = model.history.previous(to: record) {
                    DeltaView(record: record, prior: prior).panel()
                }
                Text(record.advice).font(.subheadline)
                Button { model.anotherRoom() } label: {
                    Label("Next room", systemImage: "plus").largeAction()
                }.buttonStyle(.borderedProminent)
                Button { model.measure() } label: {
                    Label("Repeat here", systemImage: "arrow.clockwise").largeAction()
                }.buttonStyle(.bordered).disabled(!model.ready)
                if !model.ready {
                    Button("Check device and Wi-Fi") { model.sheet = .setup }
                }
                Button("View all 10 attempts") { model.sheet = .detail(record) }
            }
        }
    }
}

private struct DoneButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
        }
    }
}

// Each slot is an actual attempt. Gray marks remain for unmeasured slots,
// and failures have their own symbol rather than an invented duration.
private struct Instrument: View {
    let samples: [Attempt]
    var checking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stats = Summary(samples)
        let maximum = samples.compactMap(\.milliseconds).max()
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if checking {
                    ProgressView().tint(.white)
                    Text("Checking device…")
                } else {
                    Text("TCP connection time")
                }
                Spacer(minLength: 8)
                Text("\(samples.count) / \(Run.size)").monospacedDigit()
            }
            .font(.subheadline.bold())
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<Run.size, id: \.self) { index in
                    let attempt = samples.indices.contains(index) ? samples[index] : nil
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08))
                        if let ms = attempt?.milliseconds {
                            RoundedRectangle(cornerRadius: 6).fill(Color.ice.gradient)
                                .frame(height: max(4, 92 * ms / max(0.001, maximum ?? 1)))
                        } else if attempt != nil {
                            Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.yellow)
                                .padding(.bottom, 6).accessibilityHidden(true)
                        } else if !checking && index == samples.count {
                            Capsule().fill(Color.lime).frame(height: 4)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 92)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Attempt \(index + 1)")
                    .accessibilityValue(attempt?.description ?? "Pending")
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: samples.count)
            HStack {
                Text(maximum.map { "Peak " + timeText($0) } ?? (stats.count == Run.size ? "No successes" : "No times yet"))
                Spacer()
                if let last = samples.last {
                    Text("Last · \(last.description)").foregroundStyle(last.milliseconds == nil ? Color.yellow : Color.ice)
                }
            }.font(.caption).foregroundStyle(Color.ice)
            Divider().overlay(.white.opacity(0.28))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), alignment: .leading)], alignment: .leading, spacing: 12) {
                metric("Median", timeText(stats.median))
                metric("P90", timeText(stats.p90))
                metric("Failed", "\(stats.failed) / \(stats.count)", warning: stats.failed > 0)
            }
        }
        .foregroundStyle(.white)
        .padding(18).background(Color.midnight, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityHint("Each column is one attempt. A cross indicates a failure.")
    }

    private func metric(_ name: String, _ value: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Color.ice)
            Text(value).font(.headline.monospacedDigit()).minimumScaleFactor(0.8)
                .foregroundStyle(warning ? Color.yellow : Color.white)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DeltaView: View {
    let record: Reading
    let prior: Reading

    var body: some View {
        let change = Change(record.summary, since: prior.summary)
        VStack(alignment: .leading, spacing: 6) {
            Text("Since the previous visit").font(.headline)
            Text(prior.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            if let delta = change.median {
                Text("Median \(timeText(prior.summary.median)) → \(timeText(record.summary.median))")
                Text(abs(delta) < 0.05 ? "Less than 0.1 ms difference" :
                        "\(timeText(abs(delta))) \(delta < 0 ? "faster" : "slower") on successful connections")
                    .foregroundStyle(.secondary)
            } else {
                Text("A run had no successes. Medians can’t be compared.")
            }
            Text(change.failed == 0 ? "Failures unchanged at \(record.summary.failed)" :
                    "Failures \(prior.summary.failed) → \(record.summary.failed)")
        }
        .font(.subheadline.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

private struct RoomList: View {
    let history: History
    let site: Site
    var open: (Reading) -> Void

    var body: some View {
        let rooms = history.rankedRooms(at: site)
        let maximum = rooms.compactMap { $0.summary.median }.max() ?? 1
        VStack(alignment: .leading, spacing: 14) {
            Text("Latest by room").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(site.name) · \(site.target.display)").font(.subheadline).foregroundStyle(.secondary)
            if let comparison = history.comparison(at: site) {
                Text(comparisonText(comparison)).font(.subheadline)
            }
            ForEach(rooms) { room in
                Divider()
                Button { open(room) } label: {
                    RoomRow(room: room, maximum: maximum, prior: history.previous(to: room))
                }.buttonStyle(.plain)
            }
            Text("Fewest failures first. Shorter bars mean faster median connections. Tap a room for details.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .panel()
    }

    private func comparisonText(_ comparison: RoomComparison) -> String {
        switch comparison {
        case .recheck(let room, let failed):
            return "Recheck \(room). \(failed) of 10 attempts failed there. Verify the service near the router first."
        case .spread(let faster, let slower, let difference):
            return "The median in \(slower) was \(timeText(difference)) longer than in \(faster). Repeat both to confirm."
        case .similar:
            return "Median times differed by less than 0.1 ms. All connections succeeded."
        }
    }
}

private struct RoomRow: View {
    let room: Reading
    let maximum: Double
    let prior: Reading?

    var body: some View {
        let stats = room.summary
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(room.room).font(.headline)
                Spacer()
                Text(stats.median == nil ? "No successes" : timeText(stats.median)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            if let ms = stats.median {
                ProgressView(value: ms, total: max(0.001, maximum)).accessibilityHidden(true)
            }
            Text("\(stats.failed) of \(stats.count) failed · P90 \(timeText(stats.p90))")
                .font(.subheadline).foregroundStyle(.secondary)
            if let prior {
                Text("Previous median \(timeText(prior.summary.median)) · \(prior.summary.failed) failed")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(room.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private final class SetupDraft: ObservableObject {
    @Published var setup: SurveySetup
    init(_ setup: SurveySetup) { self.setup = setup }
}

private struct SetupView: View {
    @ObservedObject var model: SurveyModel
    @StateObject private var draft: SetupDraft
    @Environment(\.dismiss) private var dismiss

    init(model: SurveyModel) {
        self.model = model
        _draft = StateObject(wrappedValue: SetupDraft(model.setup))
    }

    var body: some View {
        Form {
            Section {
                if !model.history.sites.isEmpty {
                    Menu("Load a saved site") {
                        ForEach(model.history.sites, id: \.self) { site in
                            Button("\(site.name) · \(site.target.display)") { draft.setup = SurveySetup(site) }
                        }
                    }
                }
                TextField("Site name", text: $draft.setup.name).accessibilityLabel("Site name")
            } header: { Text("Site") } footer: {
                Text("Give each network a unique name. Two routers can use the same address.")
            }
            Section {
                Picker("Device", selection: $draft.setup.useRouter) {
                    Text("Router").tag(true)
                    Text("Manual").tag(false)
                }.pickerStyle(.segmented)
                if draft.setup.useRouter {
                    LabeledContent("Wi-Fi router", value: model.link?.gateway ?? "Unavailable")
                } else {
                    TextField("Device IPv4 address", text: $draft.setup.address)
                        .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                        .accessibilityLabel("Local IPv4 address")
                }
                HStack {
                    Text("TCP port")
                    TextField("1–65535", text: $draft.setup.port)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("TCP port")
                }
                HStack {
                    Button("HTTPS · 443") { draft.setup.port = "443" }
                    Spacer()
                    Button("HTTP · 80") { draft.setup.port = "80" }
                }.buttonStyle(.borderless)
            } header: { Text("Device to measure") } footer: {
                Text("Use the port of a local settings page or another service you control. Only a TCP connection opens. No page loads or automatic checks.")
            }
            if let issue = draft.setup.issue(on: model.link) {
                Section {
                    Label(issue, systemImage: "info.circle")
                    if model.link?.gateway == nil {
                        Text("Find Router in Settings → Wi-Fi → ⓘ, then choose Manual.")
                    }
                }.font(.subheadline)
            }
            Section {
                Button("Use current router and defaults") { draft.setup = SurveySetup() }
            }
        }
        .navigationTitle("Site and device").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { model.apply(draft.setup) }
                    .disabled(draft.setup.issue(on: model.link) != nil)
            }
        }
    }
}

private final class Confirmation: ObservableObject {
    @Published var presented = false
}

private struct DiscardButton: View {
    @ObservedObject var model: SurveyModel
    @StateObject private var dialog = Confirmation()
    var body: some View {
        Button("Discard unsaved reading", role: .destructive) { dialog.presented = true }
            .confirmationDialog("Discard this unsaved reading?", isPresented: $dialog.presented, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { model.discardResult() }
            }
    }
}

private struct ReadingDetail: View {
    let record: Reading
    let history: History
    let model: SurveyModel?
    @StateObject private var dialog = Confirmation()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model == nil { Label("Simulated data", systemImage: "flask").font(.headline) }
                Text("\(record.site.name) · \(record.site.target.display)").font(.headline)
                Text(record.date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
                Instrument(samples: record.samples)
                if let prior = history.previous(to: record) {
                    DeltaView(record: record, prior: prior).panel()
                }
                Text(record.advice)
                if let model {
                    Button { model.select(record) } label: {
                        Label("Use this room and device", systemImage: "arrow.clockwise").largeAction()
                    }.buttonStyle(.borderedProminent)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Attempts").font(.headline)
                    ForEach(Array(record.samples.enumerated()), id: \.offset) { index, sample in
                        LabeledContent("Attempt \(index + 1)", value: sample.description)
                            .monospacedDigit().font(.subheadline)
                    }
                    Text("P90 is the 90th percentile of successful times. Failed attempts have no duration.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.panel()
                if let model {
                    Button("Delete reading", role: .destructive) { dialog.presented = true }
                        .confirmationDialog("Delete this reading?", isPresented: $dialog.presented, titleVisibility: .visible) {
                            Button("Delete reading", role: .destructive) {
                                model.remove(record.id)
                                dismiss()
                            }
                        }
                }
            }.padding()
        }
        .page()
        .navigationTitle(record.room).navigationBarTitleDisplayMode(.inline)
    }
}

private struct ExampleView: View {
    private var history: History { route.history }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Simulated data", systemImage: "flask").font(.headline)
                Text("No network activity or saved readings. Open Office to see how its second visit compares with the first.")
                if let site = history.sites.first {
                    RoomList(history: history, site: site) { route.id = $0.id }
                }
            }.padding()
        }
        .page()
        .navigationTitle("Sample survey").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route.id) { id in
            if let record = history.records.first(where: { $0.id == id }) {
                ReadingDetail(record: record, history: history, model: nil)
            }
        }
        .toolbar { DoneButton() }
    }

    private final class Route: ObservableObject {
        let history = History.example()
        @Published var id: UUID?
    }
    @StateObject private var route = Route()
}

private struct CSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let data: Data
    init(_ records: [Reading]) { data = SurveyCSV.data(records) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private final class ArchiveFilter: ObservableObject {
    @Published var site: Site?
    @Published var search = ""
    @Published var document: CSVDocument?
    @Published var exporting = false
    @Published var exportMessage: String?
    @Published var clear = false
}

private struct HistoryView: View {
    @ObservedObject var model: SurveyModel
    @StateObject private var filter = ArchiveFilter()

    var body: some View {
        let records = model.history.matching(filter.site, query: filter.search)
        List {
            if let message = model.message, !model.readable || model.storageError {
                Text(message)
            }
            if !model.history.records.isEmpty {
                Section {
                    Picker("Site", selection: $filter.site) {
                        Text("All sites").tag(Site?.none)
                        ForEach(model.history.sites, id: \.self) { site in
                            Text("\(site.name) · \(site.target.display)").tag(Optional(site))
                        }
                    }
                    Button("Export CSV (\(records.count))", systemImage: "square.and.arrow.up") {
                        filter.document = CSVDocument(records)
                        filter.exporting = true
                    }.disabled(records.isEmpty)
                    if let message = filter.exportMessage { Text(message).font(.footnote) }
                } footer: {
                    Text("Exports visible readings with site, room, device address, port, dates and all attempt times or failures.")
                }
            }
            Section {
                if records.isEmpty {
                    ContentUnavailableView("No matching readings", systemImage: "clock",
                                           description: Text("Completed readings appear here."))
                }
                ForEach(records) { record in
                    NavigationLink {
                        ReadingDetail(record: record, history: model.history, model: model)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.room).font(.headline)
                            Text("\(record.site.name) · \(record.site.target.display)").font(.subheadline)
                            Text("Median \(timeText(record.summary.median)) · \(record.summary.failed) failed")
                                .font(.subheadline.monospacedDigit())
                            Text(record.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }
                }
            } header: { Text("Newest first · \(records.count)") }
            if !model.history.records.isEmpty || !model.readable {
                Button("Clear all saved data", role: .destructive) { filter.clear = true }
                    .confirmationDialog("Delete every site and reading on this iPhone, including hidden results?",
                                        isPresented: $filter.clear, titleVisibility: .visible) {
                        Button("Delete all surveys", role: .destructive) { model.clear() }
                    } message: { Text("Previously exported files will remain.") }
            }
        }
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .toolbar { DoneButton() }
        .searchable(text: $filter.search, prompt: "Room, site or device")
        .onChange(of: model.history.sites) { _, sites in
            if let site = filter.site, !sites.contains(site) { filter.site = nil }
        }
        .fileExporter(isPresented: $filter.exporting, document: filter.document,
                      contentType: .commaSeparatedText, defaultFilename: "WiFi-Survey") { result in
            switch result {
            case .success: filter.exportMessage = "CSV exported."
            case .failure: filter.exportMessage = "Export did not finish. Check the destination and retry."
            }
            filter.document = nil
        }
    }
}

private struct GuideView: View {
    var body: some View {
        List {
            Section("Start near the router") {
                Text("Use your Wi-Fi and a device you control. Edit the site name for each network, even if two routers use the same address.")
                Text("The app suggests the router iOS reports. If unavailable, use Settings → Wi-Fi → ⓘ → Router. Choose the port used by its local settings page, often 443 for HTTPS or 80 for HTTP.")
                Text("Tap Measure and allow Local Network access. A refusal can mean the service is closed. Try a known open port or another device, such as a wired computer.")
            }
            Section("Compare rooms") {
                Text("Hold still for ten attempts. Choose Next room and keep the same device and port. Repeat a room after making a change to see before and after times.")
                Text("Lower times are faster. Median is the middle time. P90 is the ninth fastest of ten successes. Both exclude failures, so check failures first.")
                Text("One warm-up is discarded. Measured attempts are 0.5 seconds apart, each with a 1.5-second deadline. Device load and TCP retries can affect results. These readings don’t measure signal strength, throughput or packet loss.")
            }
            Section("Privacy") {
                Text("No scans or application data. Only the selected device receives connection attempts. It may log them. Leaving the app ends an unfinished run.")
                Text("The latest 300 readings stay on this iPhone. History lets you export or delete them. CSV files include the labels and addresses you used.")
            }
        }
        .navigationTitle("How to measure").navigationBarTitleDisplayMode(.inline)
        .toolbar { DoneButton() }
    }
}
