import Foundation

let agentHelp = """
simdock - use the iOS simulator that SimDock is showing in Herdr

  simdock show                     open SimDock if it isn't, and wait for it
  simdock status                   the device, its size in points, its UDID
  simdock devices                  every simulator, the shown one marked
  simdock use <name or UDID>       show another one, starting it if it's off

  simdock screenshot [file.png]    save the screen and print the file's path
  simdock tap <x> <y>              --hold <ms> for a long press
  simdock swipe <x> <y> <x2> <y2>  --ms <time>, 300 by default
  simdock scroll up|down [points]  drag the middle of the screen
  simdock type <text>              into the focused field; any language
  simdock key <key>...             enter, tab, escape, backspace, left, cmd-a ...
  simdock home | lock | siri | volume-up | volume-down | keyboard
  simdock rotate                   a quarter turn to the left
  simdock fold closed|book|open    iPhone Duo

x and y are points from the top left. Screenshots are one pixel per point, so
a position in one is where to tap (--full saves every pixel instead).
Add --shot to any action to wait until the screen is still and get a screenshot
of the result. For apps, use the UDID from `status` with xcrun simctl:
install, launch, terminate, openurl, get_app_container.
"""

let runFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/herdr-simdock/run")

struct Running {
    let file: URL, port: Int, token: String, pid: pid_t, udid: String, view: String

    static func file(_ view: String) -> URL { runFolder.appendingPathComponent("\(view).json") }

    static func write(view: String, port: Int, token: String, udid: String) {
        let manager = FileManager.default
        try? manager.createDirectory(at: runFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let body: [String: Any] = ["port": port, "token": token, "pid": Int(getpid()), "udid": udid, "view": view]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        let path = file(view).path
        try? manager.removeItem(atPath: path)
        manager.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    static func remove(view: String) {
        if let mine = all().first(where: { $0.view == view }), mine.pid == getpid() { try? FileManager.default.removeItem(at: mine.file) }
    }

    static func all() -> [Running] {
        let files = (try? FileManager.default.contentsOfDirectory(at: runFolder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> Running? in
            guard let data = try? Data(contentsOf: url), let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let port = m["port"] as? Int, let token = m["token"] as? String, let pid = m["pid"] as? Int,
                  let udid = m["udid"] as? String, let view = m["view"] as? String, kill(pid_t(pid), 0) == 0 else { return nil }
            return Running(file: url, port: port, token: token, pid: pid_t(pid), udid: udid, view: view)
        }.sorted { ($0.view == "panel" ? 1 : 0, $0.pid) > ($1.view == "panel" ? 1 : 0, $1.pid) }
    }
}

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
            guard n > 0 else { fail("SimDock stopped answering. Try: simdock show") }
            buffer.append(contentsOf: chunk[..<n])
        }
    }

    func finish() { send("sync"); _ = wait("done") }
}

private func shell(_ tool: String, _ arguments: [String]) -> (ok: Bool, out: String) {
    let p = Process(), out = Pipe()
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

private func ownPane() -> String? {
    guard let me = ProcessInfo.processInfo.environment["HC_TERMINAL_ID"] else { return nil }
    let all = (try? JSONSerialization.jsonObject(with: Data(shell("herdr-app", ["ls"]).out.utf8))) as? [String: Any]
    for space in all?["spaces"] as? [[String: Any]] ?? [] {
        for tab in space["tabs"] as? [[String: Any]] ?? [] {
            for t in tab["terminals"] as? [[String: Any]] ?? [] where t["terminal"] as? String == me { return t["pane"] as? String }
        }
    }
    return nil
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

func agent(_ input: [String]) -> Never {
    var words: [String] = [], flags: [String: String] = [:], rest = input[...]
    while let word = rest.popFirst() {
        switch word {
        case "--shot", "--full": flags[word] = ""
        case "--hold", "--ms": flags[word] = rest.popFirst() ?? ""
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

    if command == "devices" {
        let shown = Running.all().first?.udid
        for d in devices() { print("\(d.id == shown ? "*" : " ") \(d.name)  \(d.os)  \(d.on ? "on " : "off")  \(d.id)") }
        exit(0)
    }
    if command == "show", Running.all().isEmpty {
        if shell("herdr-app", ["status"]).out.contains("\"layout\": \"simdock\"") { _ = shell("herdr-app", ["do", "layout.show", "--id", "simdock"]) }
        else if !shell("herdr-app", ["do", "pane.split", "--direction", "right", "--mod", "simdock"] + (ownPane().map { ["--pane", $0] } ?? [])).ok { fail("Couldn't open SimDock. Is Herdr running?") }
        let until = Date().addingTimeInterval(20)
        while Running.all().isEmpty { if Date() > until { fail("SimDock is open, but its simulator is off or it isn't on screen: Herdr rests what is in a tab nobody is looking at. Start one with: simdock use <name>") }; usleep(300_000) }
    }
    func find(_ seconds: Double) -> (Running, Caller)? {
        let until = Date().addingTimeInterval(seconds)
        while true {
            if let r = Running.all().first, let c = Caller(r) { return (r, c) }
            if Date() > until { return nil }
            usleep(200_000)
        }
    }
    var wanted: Listed?
    if command == "use" {
        let want = arguments.joined(separator: " "), list = devices()
        wanted = list.first { $0.id == want } ?? list.first { $0.name == want && $0.on } ?? list.first { $0.name == want }
        guard let d = wanted else { fail("No simulator called \"\(want)\". See: simdock devices") }
        if find(2) == nil {
            try? FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? d.id.write(to: runFolder.appendingPathComponent("pick"), atomically: true, encoding: .utf8)
            _ = shell("xcrun", ["simctl", "bootstatus", d.id, "-b"])
        }
    }
    guard var (running, caller) = find(command == "use" ? 15 : 4) else {
        try? FileManager.default.removeItem(at: runFolder.appendingPathComponent("pick"))
        fail("SimDock isn't on screen with a running simulator. Run: simdock show, then: simdock use <name>")
    }

    if let d = wanted {
        if running.udid != d.id {
            caller.send("pick", ["udid": d.id])
            if !d.on { _ = shell("xcrun", ["simctl", "bootstatus", d.id, "-b"]) }
            let until = Date().addingTimeInterval(120)
            while true {
                if let now = Running.all().first(where: { $0.view == running.view }), now.udid == d.id, let c = Caller(now) { (running, caller) = (now, c); break }
                if Date() > until { fail("\(d.name) didn't start in time.") }
                usleep(300_000)
            }
        }
    }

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
            let folder = runFolder.deletingLastPathComponent().appendingPathComponent("screenshots")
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
        print("\(state["name"] ?? "")  \(state["udid"] ?? "")\n\(Int(width)) x \(Int(height)) points\((state["duo"] as? Bool ?? false) ? ", \(state["pose"] ?? "")" : "")")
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
