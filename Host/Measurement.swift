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
            let start = DispatchTime.now()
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
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
                    self.finish(.sample(.connected(Double(elapsed) / 1_000_000)), completion)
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
            queue.asyncAfter(deadline: start + seconds) { [weak self] in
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

private extension Target {
    func localInterface(_ path: NWPath) -> NWInterface? {
        guard path.status == .satisfied else { return nil }
        let interfaces = path.availableInterfaces.filter { $0.type == .wifi }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var node: UnsafeMutablePointer<ifaddrs>? = head
        while let current = node {
            let item = current.pointee
            node = item.ifa_next
            guard let address = item.ifa_addr, let mask = item.ifa_netmask,
                  Int32(address.pointee.sa_family) == AF_INET,
                  let interface = interfaces.first(where: { $0.name == String(cString: item.ifa_name) }) else { continue }
            let local = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if reachable(on: local, mask: netmask) { return interface }
        }
        return nil
    }
}

@MainActor
final class SurveyModel: ObservableObject {
    @Published var name = "Home"
    @Published var address = ""
    @Published var port = "443"
    @Published var room = ""
    @Published var showClear = false
    @Published private(set) var message: String?
    @Published private(set) var history = History()
    @Published private(set) var wifi = false
    @Published private(set) var run: Run?
    @Published private(set) var readable = true

    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var activeProbe: Probe?
    private var generation = UUID()
    private var verified: Site?
    private let file = URL.applicationSupportDirectory
        .appending(path: "Survey", directoryHint: .isDirectory).appending(path: "readings.json")
    var site: Site? { Site(name: name, target: Target(address: address, port: port)) }
    var ready: Bool { wifi && run == nil && site != nil && Site.clean(room) != nil && readable }

    init() {
        do {
            history = try History.read(file)
            if let previous = history.records.first { select(previous) }
        } catch {
            readable = false
            message = "Unable to read history. Reopen after unlocking or clear history to reset."
        }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.wifi = path.status == .satisfied
                if !self.wifi {
                    self.verified = nil
                    if self.run != nil { self.stop("Wi-Fi disconnected. Incomplete run discarded.") }
                }
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    func select(_ record: Reading) {
        guard run == nil else { return }
        address = record.site.target.address
        port = String(record.site.target.port)
        name = record.site.name
        room = record.room
        message = nil
    }

    func measure() {
        guard ready, let site, let point = Site.clean(room) else { return }
        message = nil
        generation = UUID()
        run = Run(site: site, room: point, verified: verified == site)
        next()
    }

    private func next() {
        guard let run else { return }
        guard let device = run.site.target.localInterface(monitor.currentPath),
              let probe = Probe(target: run.site.target, interface: device) else {
            stop("Choose a different device on this Wi-Fi subnet. Check the address and your Wi-Fi connection.")
            return
        }
        activeProbe = probe
        let id = generation
        probe.start(seconds: run.warmed ? 1.5 : (run.verified ? 2 : 15)) { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.receive(result)
            }
        }
    }

    private func receive(_ result: ProbeResult) {
        activeProbe = nil
        guard var current = run else { return }
        switch result {
        case .denied:
            stop("Allow Local Network access in Settings → Privacy & Security, then retry.")
        case .changed:
            stop("The Wi-Fi path changed. Try again.")
        case .sample(let attempt):
            let action = current.receive(attempt)
            run = current
            switch action {
            case .checkTarget:
                stop(attempt == .refused
                    ? "The device refused the connection. Choose a known open TCP port."
                    : "No connection. Check Local Network permission, the address and port. First test near the router.")
            case .again:
                verified = current.site
                let id = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.next()
                }
            case .complete(let record):
                var updated = history
                updated.insert(record)
                stop(nil)
                if save(updated) {
                    room = ""
                    message = record.summary.failed == Run.size
                        ? "All attempts failed. Check your target near the router before attributing this to Wi-Fi."
                        : "Saved \(record.room). Enter the next room or repeat a point below."
                }
            }
        }
    }

    func stop(_ reason: String? = "Canceled. Incomplete run discarded.") {
        generation = UUID()
        activeProbe?.cancel()
        activeProbe = nil
        run = nil
        message = reason
    }

    func remove(_ id: UUID) {
        guard run == nil else { return }
        var updated = history
        updated.remove(id)
        if updated.records.isEmpty { clear() }
        else if save(updated) { message = nil }
    }

    func clear() {
        guard run == nil, save(History()) else { return }
        name = "Home"
        address = ""
        port = "443"
        room = ""
        verified = nil
        readable = true
        message = nil
    }

    private func save(_ updated: History) -> Bool {
        do {
            try updated.write(file)
            history = updated
            return true
        } catch {
            message = "Could not update history. Check device storage and try again."
            return false
        }
    }
}
