import Foundation

func programPath(_ pid: pid_t) -> String? {
    var path = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &path, 4096) > 0 ? String(cString: path) : nil
}

struct Place {
    let home: URL
    let program = programPath(getpid()) ?? CommandLine.arguments[0]

    var frames: URL { home.appendingPathComponent("mods/simdock-frames") }
    var data: URL { home.appendingPathComponent("data/simdock") }
    var run: URL { data.appendingPathComponent("run") }
    var guest: String? {
        let path = (program as NSString).deletingLastPathComponent + "/guest"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static func name(_ udid: String) -> String { String(udid.prefix(8)) }

    func tidy() {
        let files = (try? FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files where f.pathExtension == "jpg" {
            let age = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { -$0.timeIntervalSinceNow } ?? 0
            if age > 86_400 { try? FileManager.default.removeItem(at: f) }
        }
    }

    func simulators() -> [String: String] {
        let file = data.appendingPathComponent("spaces.json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: String] ?? [:]
    }

    func remember(_ udid: String, for space: String) throws {
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try locked("spaces") {
            var all = simulators()
            all[space] = udid
            let text = try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys])
            try text.write(to: data.appendingPathComponent("spaces.json"), options: .atomic)
        }
    }

    func locked<T>(_ name: String, _ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(run.appendingPathComponent("\(name).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Failure("Can't write to \(run.path)") }
        defer { close(lock) }
        flock(lock, LOCK_EX)
        return try work()
    }
}

struct Running: Codable {
    let udid: String, port: Int, token: String, pid: pid_t, program: String

    private static func file(_ udid: String, _ place: Place) -> URL { place.run.appendingPathComponent("\(udid).json") }

    static func find(_ udid: String, _ place: Place) -> Running? {
        guard let data = try? Data(contentsOf: file(udid, place)), let r = try? JSONDecoder().decode(Running.self, from: data), kill(r.pid, 0) == 0 else { return nil }
        return programPath(r.pid) == r.program ? r : nil
    }

    static func all(_ place: Place) -> [Running] {
        ((try? FileManager.default.contentsOfDirectory(atPath: place.run.path)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { find(String($0.dropLast(5)), place) }
    }

    static func remove(_ udid: String, _ place: Place) {
        if find(udid, place)?.pid == getpid() { try? FileManager.default.removeItem(at: file(udid, place)) }
    }

    func write(_ place: Place) {
        let path = Self.file(udid, place).path
        try? FileManager.default.removeItem(atPath: path)
        FileManager.default.createFile(atPath: path, contents: try? JSONEncoder().encode(self), attributes: [.posixPermissions: 0o600])
    }

    static func start(_ udid: String, _ place: Place) throws -> Running {
        try place.locked(udid) {
            if let old = find(udid, place) {
                if old.program == place.program { return old }
                kill(old.pid, SIGTERM)
                for _ in 0..<20 where kill(old.pid, 0) == 0 { usleep(50_000) }
                if kill(old.pid, 0) == 0 { kill(old.pid, SIGKILL) }
            }
            let child = Process(), out = Pipe(), err = Pipe()
            child.executableURL = URL(fileURLWithPath: place.program)
            child.arguments = ["serve", "--home", place.home.path, "--udid", udid]
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = out
            child.standardError = err
            try child.run()
            var wait = pollfd(fd: out.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&wait, 1, 20_000) > 0 else {
                child.terminate()
                throw Failure("The simulator didn't answer in time")
            }
            guard !out.fileHandleForReading.availableData.isEmpty, let new = find(udid, place) else {
                child.terminate()
                let why = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw Failure(why.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return new
        }
    }
}
