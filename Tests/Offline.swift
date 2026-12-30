import Foundation

@main
struct OfflineTests {
    static func main() throws {
        // Only the Foundation data model is compiled into this test executable.
        let target = Target(address: "192.168.8.1", port: "443")!
        let site = Site(name: " Home ", target: target)!
        let other = Site(name: "Library", target: target)!
        let alternate = Site(name: "Home", target: Target(address: "192.168.8.1", port: "80"))!
        precondition(site.name == "Home")
        precondition(Site.clean(" ") == nil && Site.clean("a\nb") == nil)
        precondition(Site.clean(String(repeating: "x", count: 49)) == nil)
        for ip in ["10.0.0.1", "172.16.0.1", "172.31.255.20", "192.168.8.1"] {
            precondition(Target(address: ip, port: "65535") != nil)
        }
        for ip in ["172.15.1.1", "172.32.1.1", "0.0.0.0", "127.0.0.1", "192.169.8.1",
                   "192.168.08.1", "192.168..1", "10.0.1", "10.0.0.256", "10.0.0.+2",
                   "localhost", "255.255.255.255", "fe80::1", "10.0.0.1/24", "10.0.0.1\u{0}"] {
            precondition(Target(address: ip, port: "443") == nil)
        }
        for port in ["", "0", "65536", "80.0", "080", "-1", "80,443"] {
            precondition(Target(address: target.address, port: port) == nil)
        }
        let local = Target.parse("192.168.8.101")!
        let mask: UInt32 = 0xFFFFFF00
        precondition(target.reachable(on: local, mask: mask))
        for ip in ["192.168.8.101", "192.168.8.0", "192.168.8.255", "192.168.9.1"] {
            precondition(!Target(address: ip, port: "1")!.reachable(on: local, mask: mask))
        }
        precondition(!target.reachable(on: local, mask: 0))
        precondition(!target.reachable(on: local, mask: 0xFFFF00FF))
        precondition(!target.reachable(on: local, mask: 0xFFFFFFC0))
        precondition(target.reachable(on: local, mask: 0xFFFFFF80))
        print("PASS private IPv4, ports, masks, on-link filtering, site and room names")

        let times = [2.0, 7, 8, 4, 9, 10, 3, 1, 5, 6].map(Attempt.connected)
        let stats = Summary(times)
        precondition(stats.median == 5.5 && stats.p90 == 9 && stats.failed == 0)
        let partial = Summary([.connected(9), .refused, .connected(1), .connected(2), .unavailable, .timedOut])
        precondition(partial.median == 2 && partial.p90 == 9 && partial.failed == 3)
        precondition(Summary([]).median == nil && Summary([.refused]).p90 == nil)
        var cold = Run(site: site, room: "Desk", verified: false)
        precondition(cold.receive(.refused) == .checkTarget && cold.samples.isEmpty)
        var warm = Run(site: site, room: "Desk", verified: false)
        precondition(warm.receive(.connected(4200)) == .again && warm.samples.isEmpty)
        for sample in times.dropLast() { precondition(warm.receive(sample) == .again) }
        guard case .complete(let first) = warm.receive(times.last!) else { fatalError("Missing completed run") }
        precondition(first.samples == times && first.summary == stats)
        var dead = Run(site: site, room: "Porch", verified: true)
        for _ in 0..<Run.size { precondition(dead.receive(.timedOut) == .again) }
        guard case .complete(let second) = dead.receive(.timedOut) else { fatalError("Lost all-failed run") }
        precondition(second.summary.failed == Run.size && second.summary.median == nil)
        print("PASS warm-up exclusion, ten samples, timing, P90, refusal, timeout and failure accounting")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        var history = try History.read(file)
        precondition(history.records.isEmpty)
        history.insert(first)
        history.insert(second)
        history.insert(Reading(site: other, room: "Desk", samples: times))
        history.insert(Reading(site: alternate, room: "Desk", samples: times))
        let last = Reading(site: site, room: "desk", samples: times)
        history.insert(last)
        precondition(history.points(at: site) == [last, second])
        try history.write(file)
        let copy = try History.read(file)
        precondition(history == copy)
        history.remove(last.id)
        precondition(history.points(at: site) == [second, first])
        for n in 0...History.limit {
            history.insert(Reading(site: site, room: "Room \(n)", samples: times))
        }
        precondition(history.records.count == History.limit && history.records.last?.room == "Room 1")
        try History().write(file)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try History().write(file)
        try Data("invalid".utf8).write(to: file)
        do {
            _ = try History.read(file)
            fatalError("Corrupt history accepted")
        } catch is DecodingError {}
        print("PASS site and port isolation, room deduplication, persistence, deletion, retention and corrupt files")
    }
}
