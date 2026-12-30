import Foundation

struct Target: Codable, Equatable {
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

struct Site: Codable, Equatable {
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
            return try JSONDecoder().decode(Self.self, from: data)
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
