import Foundation

let agentHelp = """
simdock - use this space's iOS simulator, the one SimDock shows in Herdr

  simdock use <name or UDID>       choose this space's simulator and start it
  simdock status                   the device, its size in points, its UDID
  simdock devices                  every simulator, and which space uses it
  simdock show                     open SimDock beside you

  simdock screenshot [file.png]    save the screen and print the file's path
  simdock tap <x> <y>              --hold <ms> for a long press
  simdock swipe <x> <y> <x2> <y2>  --ms <time>, 300 by default
  simdock scroll up|down [points]  drag the middle of the screen
  simdock type <text>              into the focused field; any language
  simdock key <key>...             enter, tab, escape, backspace, left, cmd-a ...
  simdock home | lock | siri | volume-up | volume-down | keyboard
  simdock rotate                   a quarter turn to the left
  simdock fold closed|book|open    iPhone Duo

Each Herdr space has its own simulator, and it works whether or not the space is
on screen. --device <name or UDID> uses another one just this once.

x and y are points from the top left. Screenshots are one pixel per point, so
a position in one is where to tap (--full saves every pixel instead).
Add --shot to any action to wait until the screen is still and get a screenshot
of the result. For apps, use the UDID from `status` with xcrun simctl:
install, launch, terminate, openurl, get_app_container.
"""

final class Caller {
    private let fd: Int32
    private var buffer = Data()

    init?(_ to: Running) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(to.port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { return nil }
        var limit = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        raw("\(to.token) agent")
    }

    private func raw(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
    }

    func send(_ t: String, _ more: [String: Any] = [:]) {
        let body = more.merging(["t": t]) { a, _ in a }
        if let data = try? JSONSerialization.data(withJSONObject: body) { raw(String(decoding: data, as: UTF8.self)) }
    }

    func wait(_ kind: String) -> [String: Any] {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            while let end = buffer.firstIndex(of: 10) {
                let m = (try? JSONSerialization.jsonObject(with: buffer[..<end])) as? [String: Any] ?? [:]
                buffer = Data(buffer[(end + 1)...])
                switch m["t"] as? String {
                case kind: return m
                case "error": fail("The simulator didn't do that: \(m["what"] ?? "unknown")")
                case "off": fail("The simulator was shut down.")
                default: continue
                }
            }
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { fail("The simulator stopped answering. Try again.") }
            buffer.append(contentsOf: chunk[..<n])
        }
    }

    func finish() { send("sync"); _ = wait("done") }
}

private func shell(_ tool: String, _ arguments: [String], _ more: [String: String] = [:]) -> (ok: Bool, out: String) {
    let p = Process(), out = Pipe()
    p.environment = ProcessInfo.processInfo.environment.merging(more) { _, b in b }
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = [tool] + arguments
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (false, "") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

private struct Spaces {
    var names: [String: String] = [:], mine: String?, pane: String?, shown: String?

    init(_ place: Place) {
        let me = ProcessInfo.processInfo.environment["HC_TERMINAL_ID"]
        let all = (try? JSONSerialization.jsonObject(with: Data(herdr(place, "ls").out.utf8))) as? [String: Any]
        for space in all?["spaces"] as? [[String: Any]] ?? [] {
            guard let id = space["id"] as? String else { continue }
            names[id] = space["name"] as? String ?? id
            if space["active"] as? Bool == true { shown = id }
            for tab in space["tabs"] as? [[String: Any]] ?? [] {
                for t in tab["terminals"] as? [[String: Any]] ?? [] where me != nil && t["terminal"] as? String == me { (mine, pane) = (id, t["pane"] as? String) }
            }
        }
    }
}

private func herdr(_ place: Place, _ arguments: String...) -> (ok: Bool, out: String) {
    shell("herdr-app", arguments, ["HERDR_APP_HOME": place.home.path])
}

private struct Listed { let id: String, name: String, os: String, on: Bool }

private func devices() -> [Listed] {
    let text = shell("xcrun", ["simctl", "list", "devices", "available", "-j"]).out
    let all = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    return (all?["devices"] as? [String: [[String: Any]]] ?? [:]).flatMap { runtime, list -> [Listed] in
        guard let tail = runtime.components(separatedBy: ".iOS-").dropFirst().first else { return [] }
        return list.map { Listed(id: $0["udid"] as? String ?? "", name: $0["name"] as? String ?? "",
                                 os: "iOS " + tail.replacingOccurrences(of: "-", with: "."), on: $0["state"] as? String == "Booted") }
    }.sorted { ($0.os, $0.name) > ($1.os, $1.name) }
}

private let named: [String: Int] = [
    "enter": 40, "return": 40, "escape": 41, "esc": 41, "backspace": 42, "tab": 43, "space": 44, "home": 74, "pageup": 75,
    "delete": 76, "end": 77, "pagedown": 78, "right": 79, "left": 80, "down": 81, "up": 82,
]
private let modifiers = ["ctrl": 224, "shift": 225, "alt": 226, "option": 226, "cmd": 227]

private func usage(_ c: Character) -> (code: Int, shift: Bool)? {
    guard let a = c.asciiValue else { return nil }
    switch a {
    case 97...122: return (Int(a) - 97 + 4, false)
    case 65...90: return (Int(a) - 65 + 4, true)
    case 49...57: return (Int(a) - 49 + 30, false)
    case 48: return (39, false)
    case 10, 13: return (40, false)
    case 9: return (43, false)
    case 32: return (44, false)
    default: break
    }
    let plain = Array("-=[]\\;'`,./"), codes = [45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56]
    if let i = plain.firstIndex(of: c) { return (codes[i], false) }
    if let i = Array("_+{}|:\"~<>?").firstIndex(of: c) { return (codes[i], true) }
    if let i = Array("!@#$%^&*()").firstIndex(of: c) { return (30 + i, true) }
    return nil
}

func agent(_ input: [String], _ place: Place) -> Never {
    var words: [String] = [], flags: [String: String] = [:], rest = input[...]
    while let word = rest.popFirst() {
        switch word {
        case "--shot", "--full", "--share": flags[word] = ""
        case "--hold", "--ms", "--device": flags[word] = rest.popFirst() ?? ""
        case "--": words += rest; rest = []
        default: words.append(word)
        }
    }
    guard let command = words.first, !["help", "--help", "-h"].contains(command) else { print(agentHelp); exit(0) }
    let arguments = Array(words.dropFirst())
    func number(_ i: Int) -> Double {
        guard arguments.indices.contains(i), let n = Double(arguments[i]), n.isFinite else { fail("simdock \(command) needs numbers. See: simdock help") }
        return n
    }
    func ms(_ flag: String, _ usual: Double) -> Double { min(10_000, max(0, Double(flags[flag] ?? "") ?? usual)) }

    let spaces = Spaces(place), space = spaces.mine ?? spaces.shown, chosen = place.simulators()
    func users(_ udid: String) -> [String] {
        let theirs = chosen.filter { $0.value == udid }.compactMap { $0.key.split(separator: "/").first.map(String.init) }
        return Set(theirs).subtracting([space ?? ""]).compactMap { spaces.names[$0] }.sorted()
    }
    func simulator(_ want: String) -> Listed {
        let list = devices()
        guard let d = list.first(where: { $0.id == want }) ?? list.first(where: { $0.name == want && $0.on }) ?? list.first(where: { $0.name == want })
        else { fail("No simulator called \"\(want)\". See: simdock devices") }
        return d
    }

    if command == "devices" {
        for d in devices() {
            let others = users(d.id).joined(separator: ", ")
            print("\(space.flatMap { chosen[$0] } == d.id ? "*" : " ") \(d.name)  \(d.os)  \(d.on ? "on " : "off")  \(d.id)\(others.isEmpty ? "" : "  used by \(others)")")
        }
        exit(0)
    }
    if command == "show" {
        if spaces.mine == nil || spaces.mine == spaces.shown {
            if herdr(place, "status").out.contains("\"layout\": \"simdock\"") { _ = herdr(place, "do", "layout.show", "--id", "simdock") }
            else if !herdr(place, "do", "simdock.here").ok {
                let beside = spaces.pane.map { ["--pane", $0] } ?? []
                guard shell("herdr-app", ["do", "pane.split", "--direction", "right", "--mod", "simdock"] + beside, ["HERDR_APP_HOME": place.home.path]).ok
                else { fail("Couldn't open SimDock. Is Herdr running?") }
            }
        } else { print("This space isn't on screen, so there's nothing to open. Every other command works anyway.") }
    }

    var udid = flags["--device"].map { simulator($0).id } ?? space.flatMap { chosen[$0] }
    if command == "use" {
        let d = simulator(arguments.joined(separator: " ")), others = users(d.id)
        if !others.isEmpty, flags["--share"] == nil {
            fail("\(d.name) is used by \(others.joined(separator: ", ")). Use another (simdock devices), make one (xcrun simctl create), or add --share to use it together.")
        }
        guard let space else { fail("Herdr shows no space to choose a simulator for.") }
        do { try place.remember(d.id, for: space) } catch { fail("\(error)") }
        if !d.on { _ = shell("xcrun", ["simctl", "bootstatus", d.id, "-b"]) }
        udid = d.id
    }
    guard let udid else {
        fail(command == "show" ? "This space has no simulator yet. Run: simdock use <name>" : "This space has no simulator yet. See: simdock devices, then: simdock use <name>")
    }
    func connect() -> Caller {
        var why = "The simulator doesn't answer"
        for _ in 0..<3 {
            do { if let c = Caller(try Running.start(udid, place)) { return c } } catch { why = "\(error)" }
            if why == Simulator.off { break }
            usleep(300_000)
        }
        guard let d = devices().first(where: { $0.id == udid }) else { fail("This space's simulator was deleted. See: simdock devices, then: simdock use <name>") }
        fail(why == Simulator.off ? "\(d.name) is off. Start it with: simdock use \(udid)" : why)
    }
    let caller = connect()

    caller.send("state")
    let state = caller.wait("state")
    let width = state["w"] as? Double ?? 1, height = state["h"] as? Double ?? 1
    func at(_ x: Double, _ y: Double) -> [Double] {
        guard (0...width).contains(x), (0...height).contains(y) else { fail("\(Int(x)), \(Int(y)) is off the screen, which is \(Int(width)) x \(Int(height)) points.") }
        return [x / width, y / height]
    }
    func finger(_ p: [Double], _ down: Bool, edge: Bool = false) { caller.send("touch", ["p": [p], "down": down, "edge": edge]) }
    func drag(_ a: [Double], _ b: [Double], _ time: Double) {
        let steps = max(4, Int(time / 14)), edge = a[1] > 0.985
        finger(a, true, edge: edge)
        for i in 1...steps { usleep(useconds_t(time * 1000 / Double(steps))); let k = Double(i) / Double(steps); finger([a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k], true, edge: edge) }
        finger(b, false, edge: edge)
    }
    func press(_ code: Int, _ mods: [Int]) { caller.send("key", ["usage": code, "mods": mods]); usleep(12_000) }
    func shoot(_ path: String?, still: Bool) {
        var file = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        if file == nil {
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/herdr-simdock/screenshots")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
            file = folder.appendingPathComponent("agent-\(f.string(from: Date())).png")
        }
        caller.send("screenshot", ["path": file!.path, "points": flags["--full"] == nil, "still": still, "quiet": true])
        _ = caller.wait("screenshot")
        print(file!.path)
    }

    switch command {
    case "show", "status", "use":
        print("\(state["name"] ?? "")  \(state["udid"] ?? "")\n\(Int(width)) x \(Int(height)) points\((state["pose"] as? String).flatMap { state["duo"] as? Bool == true && !$0.isEmpty ? ", " + $0 : nil } ?? "")")
    case "screenshot": shoot(arguments.first, still: false); exit(0)
    case "tap":
        let p = at(number(0), number(1))
        finger(p, true); usleep(useconds_t(ms("--hold", 60) * 1000)); finger(p, false)
    case "swipe": drag(at(number(0), number(1)), at(number(2), number(3)), ms("--ms", 300))
    case "scroll":
        guard let way = arguments.first, ["up", "down"].contains(way) else { fail("simdock scroll up or down") }
        let far = min(0.7, max(0.02, (arguments.count > 1 ? number(1) : height / 2) / height)), sign = way == "down" ? -1.0 : 1.0
        let from = [0.5, 0.5 - sign * far / 2], to = [0.5, 0.5 + sign * far / 2]
        drag(from, to, 350)
    case "type":
        let text = arguments.joined(separator: " ")
        guard !text.isEmpty else { fail("simdock type needs text") }
        if text.allSatisfy({ usage($0) != nil }) { for c in text { let u = usage(c)!; press(u.code, u.shift ? [225] : []) } }
        else { caller.send("text", ["text": text]) }
    case "key":
        guard !arguments.isEmpty else { fail("simdock key needs a key") }
        for chord in arguments {
            var parts = chord.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if chord.hasSuffix("-") { parts = parts.dropLast(2) + ["-"] }
            guard let last = parts.last, let code = named[last] ?? (last.count == 1 ? usage(last.first!)?.code : nil) else { fail("No key called \(chord)") }
            press(code, parts.dropLast().map { m in modifiers[m] ?? { fail("No key called \(chord)") }() })
        }
    case "home", "lock", "siri", "volume-up", "volume-down", "keyboard": caller.send("button", ["name": command])
    case "rotate": caller.send("turn")
    case "fold":
        guard state["duo"] as? Bool == true else { fail("Only an iPhone Duo folds.") }
        guard let pose = arguments.first, ["closed", "book", "open"].contains(pose) else { fail("simdock fold closed, book or open") }
        caller.send("pose", ["name": pose])
    default: fail("No command called \(command). See: simdock help")
    }
    caller.finish()
    if flags["--shot"] != nil { shoot(nil, still: true) }
    exit(0)
}
