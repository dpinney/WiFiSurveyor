import Combine
import Darwin
import Foundation
import Network

enum ProbeResult: Sendable {
    case sample(Attempt)
    case denied
    case changed
}

// All mutable state is confined to this attempt's private serial queue. Timestamp
// the ready callback there, before SwiftUI updates or main-thread work.
private final class Probe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "survey.tcp")
    private let connection: NWConnection
    private var finished = false

    init?(target: Target, interface: NWInterface) {
        guard let ip = IPv4Address(target.address),
              let port = NWEndpoint.Port(rawValue: target.port) else { return nil }
        let parameters = NWParameters.tcp
        parameters.requiredInterface = interface
        parameters.requiredInterfaceType = .wifi
        parameters.preferNoProxies = true
        connection = NWConnection(host: .ipv4(ip), port: port, using: parameters)
    }

    func start(seconds: Double, completion: @escaping @Sendable (ProbeResult) -> Void) {
        queue.async { [self] in
            guard !finished else { return }
            let start = ContinuousClock.now
            let deadline = DispatchTime.now() + seconds
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !self.finished else { return }
                let path = self.connection.currentPath
                if path?.status == .unsatisfied && path?.unsatisfiedReason == .localNetworkDenied {
                    // The first permission prompt can leave the connection waiting.
                    // Give iOS time to resume it before declaring access denied.
                    if case .waiting = state { return }
                    self.finish(.denied, completion)
                    return
                }
                switch state {
                case .ready:
                    guard path?.usesInterfaceType(.wifi) == true else {
                        self.finish(.changed, completion)
                        return
                    }
                    let elapsed = start.duration(to: ContinuousClock.now)
                    self.finish(.sample(Run.completed(after: elapsed, deadline: seconds)), completion)
                case .failed(.posix(.ECONNREFUSED)), .waiting(.posix(.ECONNREFUSED)):
                    self.finish(.sample(.refused), completion)
                case .failed(.posix(.ETIMEDOUT)):
                    self.finish(.sample(.timedOut), completion)
                case .failed:
                    self.finish(.sample(.unavailable), completion)
                default:
                    break // A waiting path may recover after the permission prompt.
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: deadline) { [weak self] in
                guard let self, !self.finished else { return }
                let path = self.connection.currentPath
                let denied = path?.status == .unsatisfied && path?.unsatisfiedReason == .localNetworkDenied
                self.finish(denied ? .denied : .sample(.timedOut), completion)
            }
        }
    }

    private func finish(_ result: ProbeResult, _ completion: @Sendable (ProbeResult) -> Void) {
        guard !finished else { return }
        close()
        completion(result)
    }

    func cancel() { queue.async { [self] in close() } }

    private func close() {
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

// A passive path observation. It neither opens connections nor queries DNS.
private extension NWPath {
    var hasWiFi: Bool { status == .satisfied && usesInterfaceType(.wifi) }

    var currentLink: WiFiLink? {
        guard hasWiFi, let interface = availableInterfaces.first(where: { $0.type == .wifi }) else { return nil }
        let routers = gateways.compactMap { endpoint -> String? in
            guard case .hostPort(.ipv4(let ip), _) = endpoint,
                  ip.interface == nil || ip.interface == interface else { return nil }
            return ip.rawValue.map { String($0) }.joined(separator: ".")
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var node: UnsafeMutablePointer<ifaddrs>? = head
        while let current = node {
            let item = current.pointee
            node = item.ifa_next
            guard let address = item.ifa_addr, let mask = item.ifa_netmask,
                  Int32(address.pointee.sa_family) == AF_INET,
                  interface.name == String(cString: item.ifa_name) else { continue }
            let local = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            return WiFiLink(interface: interface.index, host: local, mask: netmask, gateways: routers)
        }
        return nil
    }
}

private extension Target {
    func localInterface(_ path: NWPath) -> NWInterface? {
        guard let link = path.currentLink, link.accepts(self) else { return nil }
        return path.availableInterfaces.first { $0.index == link.interface && $0.type == .wifi }
    }
}

enum SurveySheet: Identifiable {
    case setup, guide, history, example, detail(Reading)
    var id: String {
        switch self {
        case .setup: return "setup"
        case .guide: return "guide"
        case .history: return "history"
        case .example: return "example"
        case .detail(let record): return record.id.uuidString
        }
    }
}

@MainActor
final class SurveyModel: ObservableObject {
    @Published private(set) var setup = SurveySetup()
    @Published var room = "Near router"
    @Published var sheet: SurveySheet?
    @Published private(set) var message: String?
    @Published private(set) var denied = false
    @Published private(set) var storageError = false
    @Published private(set) var history = History()
    @Published private(set) var wifi = false
    @Published private(set) var link: WiFiLink?
    @Published private(set) var run: Run?
    @Published private(set) var readable = true
    @Published private(set) var result: Reading?
    @Published private(set) var unsaved = false

    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var activeProbe: Probe?
    private var generation = UUID()
    private var verified: Site?
    private let file = URL.applicationSupportDirectory
        .appending(path: "Survey", directoryHint: .isDirectory).appending(path: "readings.json")

    var site: Site? { setup.site(on: link) }
    var ready: Bool {
        wifi && run == nil && !unsaved && readable && setup.issue(on: link) == nil && Site.clean(room) != nil
    }

    init() {
        readHistory()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.refresh(path) }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    func readHistory() {
        guard run == nil, !unsaved else { return }
        do {
            history = try History.read(file)
            readable = true
            storageError = false
            message = nil
            if let previous = history.records.first { select(previous) }
        } catch {
            readable = false
            message = "Can’t open saved surveys. Unlock this iPhone and retry. To start over, clear the data in History."
        }
    }

    func resume() { refresh(monitor.currentPath) }

    func background() {
        verified = nil
        if run != nil { stop("Measurement stopped in the background. No partial results saved.") }
    }

    private func refresh(_ path: NWPath) {
        wifi = path.hasWiFi
        let next = path.currentLink
        if link != next {
            verified = nil
            if run != nil { stop("Wi-Fi changed. The incomplete measurement was discarded.") }
            link = next
        }
    }

    func apply(_ value: SurveySetup) {
        guard run == nil, !unsaved else { return }
        if value.site(on: link) != site { room = "Near router" }
        setup = value
        result = nil
        storageError = false
        message = nil
        denied = false
        sheet = nil
    }

    func select(_ record: Reading) {
        guard run == nil, !unsaved else { return }
        apply(SurveySetup(record.site))
        room = record.room
    }

    func anotherRoom() {
        guard !unsaved else { return }
        result = nil
        room = ""
        message = nil
    }

    func measure() {
        guard ready, let site, let point = Site.clean(room) else { return }
        guard monitor.currentPath.currentLink == link else {
            resume()
            message = "Wi-Fi changed. Confirm the device and try again."
            return
        }
        result = nil
        storageError = false
        message = nil
        denied = false
        generation = UUID()
        run = Run(site: site, room: point, verified: verified == site)
        next()
    }

    private func next() {
        guard let run else { return }
        guard let device = run.site.target.localInterface(monitor.currentPath),
              let link, monitor.currentPath.currentLink == link,
              let probe = Probe(target: run.site.target, interface: device) else {
            verified = nil
            stop("Check Wi-Fi and choose another device on the same subnet.")
            return
        }
        activeProbe = probe
        let id = generation
        probe.start(seconds: run.warmed ? Run.deadline : (run.verified ? 2 : 15)) { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.receive(result)
            }
        }
    }

    private func receive(_ result: ProbeResult) {
        activeProbe = nil
        guard var current = run else { return }
        guard let link, monitor.currentPath.currentLink == link else {
            verified = nil
            stop("Wi-Fi changed. The incomplete measurement was discarded.")
            return
        }
        switch result {
        case .denied:
            verified = nil
            denied = true
            stop("Allow Local Network access in Settings → Privacy & Security, then retry.")
        case .changed:
            verified = nil
            stop("The Wi-Fi path changed. Try again.")
        case .sample(let attempt):
            let action = current.receive(attempt)
            run = current
            switch action {
            case .checkTarget:
                stop(attempt == .refused
                    ? "The device refused port \(current.site.target.port). Edit the target and choose the port its settings page uses."
                    : "No connection. Check Local Network access and the device’s address and port. Try near the router first.")
            case .again:
                verified = current.site
                let id = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + Run.interval) { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.next()
                }
            case .complete(let record):
                stop(nil)
                // Keep the target fixed when the router suggestion changes.
                setup = SurveySetup(record.site)
                room = record.room
                self.result = record
                unsaved = true
                saveResult()
            }
        }
    }

    func stop(_ reason: String? = "Canceled. No partial results saved.") {
        generation = UUID()
        activeProbe?.cancel()
        activeProbe = nil
        run = nil
        message = reason
    }

    func saveResult() {
        guard unsaved, let result else { return }
        var updated = history
        updated.insert(result)
        if save(updated) { unsaved = false }
    }

    func discardResult() {
        guard unsaved else { return }
        unsaved = false
        storageError = false
        result = nil
        message = nil
    }

    func remove(_ id: UUID) {
        guard run == nil, !unsaved else { return }
        let removedSite = history.records.first(where: { $0.id == id })?.site
        var updated = history
        updated.remove(id)
        if updated.records.isEmpty { clear() }
        else if save(updated) {
            if result?.id == id { result = nil }
            if let site, site == removedSite, !updated.sites.contains(site) {
                setup = SurveySetup()
                room = "Near router"
                verified = nil
            }
        }
    }

    func clear() {
        guard run == nil, !unsaved, save(History()) else { return }
        setup = SurveySetup()
        room = "Near router"
        result = nil
        verified = nil
        readable = true
        denied = false
    }

    private func save(_ updated: History) -> Bool {
        do {
            try updated.write(file)
            history = updated
            storageError = false
            message = nil
            return true
        } catch {
            storageError = true
            message = "Could not save changes. Check device storage and retry."
            return false
        }
    }
}
