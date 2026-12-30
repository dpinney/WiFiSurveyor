import Foundation

struct Target: Codable, Hashable {
    let address: String
    let port: UInt16

    init?(address: String, port: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ip = Self.parse(address),
              ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8,
              let number = UInt16(port), number > 0, String(number) == port else { return nil }
        self.address = address
        self.port = number
    }

    static func parse(_ address: String) -> UInt32? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var ip: UInt32 = 0
        for part in parts {
            guard let octet = UInt8(part), String(octet) == part else { return nil }
            ip = ip << 8 | UInt32(octet)
        }
        return ip
    }

    // host, mask and destination are in host byte order. Reject self, off-link,
    // network and directed broadcast addresses before starting a connection.
    func reachable(on host: UInt32, mask: UInt32) -> Bool {
        guard let ip = Self.parse(address), ip != host, mask > 0, mask < UInt32.max - 1,
              (~mask & (~mask &+ 1)) == 0, (ip & mask) == (host & mask) else { return false }
        let suffix = ip & ~mask
        return suffix != 0 && suffix != ~mask
    }

    var display: String { "\(address):\(port)" }
}

struct Site: Codable, Hashable {
    let name: String
    let target: Target

    init?(name: String, target: Target?) {
        guard let target, let name = Self.clean(name) else { return nil }
        self.name = name
        self.target = target
    }

    static func clean(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 48,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

enum Attempt: Codable, Equatable {
    case connected(Double)
    case timedOut
    case refused
    case unavailable

    var milliseconds: Double? {
        if case .connected(let ms) = self { return ms }
        return nil
    }
}

struct Summary: Equatable {
    let median: Double?
    let p90: Double?
    let failed: Int
    let count: Int

    init(_ samples: [Attempt]) {
        let values = samples.compactMap(\.milliseconds).sorted()
        let n = values.count
        count = samples.count
        failed = samples.count - n
        guard n > 0 else {
            median = nil
            p90 = nil
            return
        }
        median = (values[(n - 1) / 2] + values[n / 2]) / 2
        p90 = values[Int(ceil(Double(n) * 0.90)) - 1]
    }
}

struct Reading: Identifiable, Codable, Equatable {
    let id: UUID
    let date: Date
    let site: Site
    let room: String
    let samples: [Attempt]
    var summary: Summary { Summary(samples) }

    init(site: Site, room: String, samples: [Attempt], date: Date = .now) {
        self.id = UUID()
        self.date = date
        self.site = site
        self.room = room
        self.samples = samples
    }
}

// Discard one initial connection, including any delay from a permission alert.
// A new target must first demonstrate a working listener. A later dead spot
// should remain measurable even if none of its ten connections succeeds.
struct Run {
    static let size = 10
    static let deadline = 1.5
    static let interval = 0.5

    // The serial queue can deliver a delayed ready callback just before its
    // queued timeout. Apply the same deadline to either callback ordering.
    static func completed(after elapsed: Duration, deadline: Double) -> Attempt {
        guard elapsed >= .zero else { return .unavailable }
        guard elapsed < .seconds(deadline) else { return .timedOut }
        let parts = elapsed.components
        return .connected(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
    }

    let site: Site
    let room: String
    let verified: Bool
    private(set) var warmed = false
    private(set) var samples: [Attempt] = []

    enum Step: Equatable {
        case again
        case checkTarget
        case complete(Reading)
    }

    mutating func receive(_ result: Attempt) -> Step {
        if !warmed {
            guard result.milliseconds != nil || verified else { return .checkTarget }
            warmed = true
            return .again
        }
        samples.append(result)
        return samples.count == Self.size
            ? .complete(Reading(site: site, room: room, samples: samples))
            : .again
    }
}

struct History: Codable, Equatable {
    static let limit = 300
    private(set) var records: [Reading] = []

    mutating func insert(_ record: Reading) {
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
    }

    mutating func remove(_ id: UUID) {
        records.removeAll { $0.id == id }
    }

    func points(at site: Site) -> [Reading] {
        var seen = Set<String>()
        return records.filter { $0.site == site && seen.insert($0.room.lowercased()).inserted }
    }

    static func read(_ url: URL) throws -> Self {
        do {
            let data = try Data(contentsOf: url)
            let history = try JSONDecoder().decode(Self.self, from: data)
            // Codable bypasses the validating initializers. Fail closed and
            // leave the source file intact for a retry or explicit reset.
            guard history.records.count <= limit,
                  Set(history.records.map(\.id)).count == history.records.count,
                  history.records.allSatisfy({ record in
                      let target = record.site.target
                      return Target(address: target.address, port: String(target.port)) == target &&
                          Site.clean(record.site.name) == record.site.name &&
                          Site.clean(record.room) == record.room &&
                          record.samples.count == Run.size &&
                          record.samples.allSatisfy { ($0.milliseconds ?? 0) >= 0 }
                  })
            else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid survey readings"))
            }
            return history
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return History()
        }
    }

    func write(_ url: URL) throws {
        if records.isEmpty {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { return }
            return
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        #endif
    }
}

// An observation of the active Wi-Fi interface, never saved. A path can supply
// IPv6, public or stale gateway candidates. Only use an eligible IPv4 peer.
struct WiFiLink: Equatable {
    let interface: Int
    let host: UInt32
    let mask: UInt32
    let gateway: String?

    init(interface: Int, host: UInt32, mask: UInt32, gateways: [String]) {
        self.interface = interface
        self.host = host
        self.mask = mask
        self.gateway = gateways.first { candidate in
            Target(address: candidate, port: "443")?.reachable(on: host, mask: mask) == true
        }
    }

    func accepts(_ target: Target) -> Bool {
        target.reachable(on: host, mask: mask)
    }
}

struct SurveySetup: Equatable {
    var name = "Home"
    var useRouter = true
    var address = ""
    var port = "443"

    init() {}

    // Restored setups stay pinned to the exact saved address. A newly
    // suggested router must never change a selected historical destination.
    init(_ site: Site) {
        name = site.name
        useRouter = false
        address = site.target.address
        port = String(site.target.port)
    }

    func site(on link: WiFiLink?) -> Site? {
        let host = useRouter ? link?.gateway ?? "" : address
        return Site(name: name, target: Target(address: host, port: port))
    }

    func issue(on link: WiFiLink?) -> String? {
        guard Site.clean(name) != nil else { return "Give this Wi-Fi network a name, up to 48 characters." }
        if useRouter && link?.gateway == nil {
            return "No router address available. Enter a local device address instead."
        }
        guard let number = UInt16(port), number > 0, String(number) == port else {
            return "Enter a TCP port from 1 to 65535."
        }
        guard let site = site(on: link) else { return "Enter a private IPv4 address, such as 192.168.1.1." }
        guard let link else { return "Join a Wi-Fi network with IPv4." }
        guard link.accepts(site.target) else { return "Choose another device on this iPhone’s Wi-Fi subnet." }
        return nil
    }
}

extension History {
    var sites: [Site] {
        var seen = Set<Site>()
        return records.compactMap { seen.insert($0.site).inserted ? $0.site : nil }
    }

    func matching(_ site: Site?, query: String = "") -> [Reading] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter {
            (site == nil || $0.site == site) &&
            (term.isEmpty || [$0.room, $0.site.name, $0.site.target.display].contains { $0.localizedStandardContains(term) })
        }
    }

    // Insertion order is authoritative, including if the device clock changed.
    func previous(to reading: Reading) -> Reading? {
        guard let index = records.firstIndex(where: { $0.id == reading.id }) else { return nil }
        return records.dropFirst(index + 1).first {
            $0.site == reading.site && $0.room.lowercased() == reading.room.lowercased()
        }
    }

    func rankedRooms(at site: Site) -> [Reading] {
        points(at: site).sorted { a, b in
            let first = a.summary
            let second = b.summary
            if first.failed != second.failed { return first.failed < second.failed }
            if first.median != second.median { return (first.median ?? .infinity) < (second.median ?? .infinity) }
            return a.room.localizedStandardCompare(b.room) == .orderedAscending
        }
    }

    func comparison(at site: Site) -> RoomComparison? {
        let rooms = rankedRooms(at: site)
        guard rooms.count > 1, let first = rooms.first, let last = rooms.last else { return nil }
        if last.summary.failed > 0 {
            return .recheck(room: last.room, failed: last.summary.failed)
        }
        guard let fastest = first.summary.median, let slowest = last.summary.median else { return nil }
        if slowest - fastest < 0.05 { return .similar }
        return .spread(faster: first.room, slower: last.room, difference: slowest - fastest)
    }

    func suggestedRooms(at site: Site?) -> [String] {
        let saved = site.map { points(at: $0).map(\.room) } ?? []
        var seen = Set<String>()
        let defaults = ["Near router", "Kitchen", "Office", "Bedroom", "Living room", "Porch"]
        return (saved + defaults).filter { seen.insert($0.lowercased()).inserted }
    }

    static func example() -> History {
        let site = Site(name: "Example home", target: Target(address: "192.168.1.1", port: "443"))!
        var example = History()
        let base = Date(timeIntervalSince1970: 1_767_960_000)
        func add(_ room: String, _ times: [Double?]) {
            let attempts = times.map { $0.map(Attempt.connected) ?? .timedOut }
            let date = base.addingTimeInterval(Double(example.records.count) * 180)
            example.insert(Reading(site: site, room: room, samples: attempts, date: date))
        }
        add("Near router", [2, 3, 2, 4, 6, 2, 3, 4, 3, 3])
        add("Office", [18, 12, nil, 24, 13, 15, 14, 19, 11, 13])
        add("Porch", [48, nil, 67, 52, 71, nil, 44, 52, 45, nil])
        add("Office", [9, 8, 6, 10, 5, 4, 7, 6, 7, 8])
        return example
    }
}

enum RoomComparison: Equatable {
    case recheck(room: String, failed: Int)
    case spread(faster: String, slower: String, difference: Double)
    case similar
}

struct Change {
    let median: Double?
    let failed: Int

    init(_ current: Summary, since previous: Summary) {
        if let now = current.median, let then = previous.median { median = now - then }
        else { median = nil }
        failed = current.failed - previous.failed
    }
}

extension Reading {
    var advice: String {
        if samples.contains(.refused) {
            return "The device refused a connection. Check that the selected service is running before comparing rooms."
        }
        if summary.median == nil {
            return "No connections succeeded. Test again near the router to verify the device is still reachable."
        }
        if summary.failed > 0 {
            return "Only successful connections count toward timing. Repeat here and near the router to see if failures persist."
        }
        return "All ten connected. Keep this target and move to another room, or repeat here after changing the setup."
    }
}

enum SurveyCSV {
    static func data(_ records: [Reading]) -> Data {
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = [(["time_utc", "site", "room", "address", "port", "median_ms", "p90_ms", "failed", "attempts"]
                      + (1...Run.size).map { "attempt_\($0)_ms_or_status" }).joined(separator: ",")]
        func number(_ value: Double?) -> String {
            guard let value else { return "" }
            return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        func field(_ text: String) -> String {
            // Quoting alone won't prevent spreadsheet formulas in user labels.
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = cleaned.first.map { "=+-@＝＋－＠".contains($0) } == true ? "'" : ""
            return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        for record in records {
            let summary = record.summary
            let cols = [date.string(from: record.date), field(record.site.name), field(record.room),
                        field(record.site.target.address), String(record.site.target.port),
                        number(summary.median), number(summary.p90), String(summary.failed), String(summary.count)]
            let samples = record.samples.map { sample -> String in
                switch sample {
                case .connected(let ms): return number(ms)
                case .timedOut: return "timeout"
                case .refused: return "refused"
                case .unavailable: return "unavailable"
                }
            }
            lines.append((cols + samples).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
