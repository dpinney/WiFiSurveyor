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

        precondition(Run.completed(after: .microseconds(1450), deadline: Run.deadline) == .connected(1.45))
        precondition(Run.completed(after: .milliseconds(1499), deadline: Run.deadline) == .connected(1499))
        precondition(Run.completed(after: .milliseconds(1500), deadline: Run.deadline) == .timedOut)
        precondition(Run.completed(after: .seconds(2), deadline: Run.deadline) == .timedOut)
        precondition(Run.completed(after: .seconds(2), deadline: 15) == .connected(2000))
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
        setupTests(site: site, host: local, mask: mask)
        try comparisonTests(site: site, other: other, alternate: alternate)
        exportTests()
        try migrationTests()

    }
}

private extension OfflineTests {
    static func setupTests(site: Site, host: UInt32, mask: UInt32) {
        let invalid = ["fd00::1", "1.1.1.1", "192.168.8.0", "192.168.8.255", "192.168.8.101", "10.0.0.1"]
        let link = WiFiLink(interface: 5, host: host, mask: mask, gateways: invalid + [site.target.address, "192.168.8.2"])
        let unknown = WiFiLink(interface: 5, host: host, mask: mask, gateways: invalid)
        let moved = WiFiLink(interface: 5, host: Target.parse("10.0.0.18")!, mask: mask, gateways: ["10.0.0.1"])
        var setup = SurveySetup()
        precondition(link.gateway == site.target.address && unknown.gateway == nil)
        precondition(setup.site(on: link) == site && setup.issue(on: link) == nil)
        precondition(setup.site(on: unknown) == nil && setup.issue(on: unknown) != nil)
        precondition(setup.site(on: nil) == nil && setup.issue(on: nil) != nil)
        precondition(setup.site(on: moved)?.target.address == "10.0.0.1")
        setup = SurveySetup(site)
        precondition(!setup.useRouter && setup.site(on: moved) == site)
        precondition(setup.issue(on: moved) != nil && setup.issue(on: nil) != nil)
        precondition(setup.issue(on: unknown) == nil)
        setup.port = "0"
        precondition(setup.issue(on: link) != nil)
        setup.port = "80"
        precondition(setup.site(on: link)?.target.port == 80)
        setup.address = "192.168.8.101"
        precondition(setup.issue(on: link) != nil)
        setup.address = "192.168.8.35"
        setup.name = " "
        precondition(setup.issue(on: link) != nil)
        print("PASS passive gateway eligibility, setup validation, manual control and pinned saved destinations")
    }

    static func comparisonTests(site: Site, other: Site, alternate: Site) throws {
        var history = History()
        let quick = Array(repeating: Attempt.connected(3), count: 10)
        let slow = Array(repeating: Attempt.connected(26), count: 10)
        let first = Reading(site: site, room: "Office", samples: slow, date: Date(timeIntervalSince1970: 100))
        let second = Reading(site: site, room: "OFFICE", samples: quick, date: Date(timeIntervalSince1970: 20))
        let kitchen = Reading(site: site, room: "Kitchen", samples: slow)
        let unreliable = Reading(site: site, room: "Hall", samples: [.timedOut] + quick.dropFirst())
        let failed = Reading(site: site, room: "Porch", samples: Array(repeating: .timedOut, count: 10))
        for reading in [first, kitchen, unreliable, failed,
                        Reading(site: other, room: "Office", samples: quick),
                        Reading(site: alternate, room: "Office", samples: quick), second] {
            history.insert(reading)
        }
        precondition(history.sites == [site, alternate, other])
        precondition(history.previous(to: first) == nil && history.previous(to: second) == first)
        precondition(history.rankedRooms(at: site) == [second, kitchen, unreliable, failed])
        precondition(history.comparison(at: site) == .recheck(room: "Porch", failed: 10))
        precondition(history.comparison(at: other) == nil)
        var complete = History()
        complete.insert(second)
        complete.insert(kitchen)
        precondition(complete.comparison(at: site) == .spread(faster: "OFFICE", slower: "Kitchen", difference: 23))
        complete.insert(Reading(site: site, room: "Kitchen", samples: quick))
        precondition(complete.comparison(at: site) == .similar)
        precondition(history.matching(site, query: "  office ") == [second, first])
        precondition(history.matching(nil, query: ":80").count == 1)
        precondition(history.matching(nil, query: "Library").count == 1)
        precondition(history.suggestedRooms(at: site).filter { $0.lowercased() == "office" } == ["OFFICE"])
        let delta = Change(second.summary, since: first.summary)
        precondition(delta.median == -23 && delta.failed == 0)
        let lost = Change(failed.summary, since: unreliable.summary)
        precondition(lost.median == nil && lost.failed == 9)
        history.remove(second.id)
        precondition(history.rankedRooms(at: site).contains(first))
        let demo = History.example()
        precondition(demo.sites.count == 1 && demo.records.count == 4)
        precondition(demo.records.allSatisfy { $0.samples.count == 10 })
        precondition(demo.rankedRooms(at: demo.sites[0]).map(\.room) == ["Near router", "Office", "Porch"])
        let repeatRoom = demo.records[0]
        precondition(demo.previous(to: repeatRoom)?.summary.failed == 1 && repeatRoom.summary.failed == 0)
        print("PASS history filters, clock changes, tie ordering, repeated rooms, deltas, failure priority and sample data")
    }

    static func exportTests() {
        let site = Site(name: "A, \"B\"", target: Target(address: "192.168.1.1", port: "80"))!
        let samples: [Attempt] = [.connected(2.25), .timedOut, .refused, .unavailable,
                                  .connected(4), .connected(5), .connected(6), .connected(7), .connected(8), .connected(9)]
        let row = Reading(site: site, room: "=1+1", samples: samples, date: Date(timeIntervalSince1970: 0))
        let failed = Reading(site: site, room: "@test", samples: Array(repeating: .timedOut, count: 10))
        let csv = String(decoding: SurveyCSV.data([row, failed]), as: UTF8.self)
        let lines = csv.components(separatedBy: "\r\n")
        precondition(lines.count == 4 && lines.last == "" && lines[0].split(separator: ",").count == 19)
        precondition(lines[1] == "1970-01-01T00:00:00.000Z,\"A, \"\"B\"\"\",\"'=1+1\",\"192.168.1.1\",80,6.000,9.000,3,10,2.250,timeout,refused,unavailable,4.000,5.000,6.000,7.000,8.000,9.000")
        precondition(lines[2].contains("\"'@test\",\"192.168.1.1\",80,,,10,10,timeout"))
        precondition(csv == String(decoding: SurveyCSV.data([row, failed]), as: UTF8.self))
        print("PASS CSV quoting, formula protection, UTC dates, ten outcomes and empty all-failure times")
    }

    static func migrationTests() throws {
        let legacy = #"""
        {"records":[{"id":"1B38233E-34D1-4D2A-8ACE-1B283F361431","date":12345,"site":{"name":"Home","target":{"address":"10.0.0.1","port":443}},"room":"Hall","samples":[{"connected":{"_0":4.5}},{"timedOut":{}},{"refused":{}},{"unavailable":{}},{"connected":{"_0":7}},{"connected":{"_0":8}},{"connected":{"_0":7}},{"connected":{"_0":9}},{"connected":{"_0":5}},{"connected":{"_0":3}}]}]}
        """#
        let history = try JSONDecoder().decode(History.self, from: Data(legacy.utf8))
        precondition(history.records.count == 1 && history.records[0].summary.failed == 3)
        precondition(history.sites[0].target.display == "10.0.0.1:443")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(legacy.utf8).write(to: file)
        let loaded = try History.read(file)
        precondition(loaded == history)
        for malformed in [legacy.replacingOccurrences(of: "4.5", with: "-4.5"),
                          legacy.replacingOccurrences(of: "10.0.0.1", with: "1.1.1.1"),
                          legacy.replacingOccurrences(of: #"{"timedOut":{}},"#, with: "")] {
            let data = Data(malformed.utf8)
            try data.write(to: file)
            do {
                _ = try History.read(file)
                fatalError("Invalid history accepted")
            } catch is DecodingError {}
            let preserved = try Data(contentsOf: file)
            precondition(preserved == data)
        }
        print("PASS existing history file format and rejection of malformed readings without overwriting")
    }
}
