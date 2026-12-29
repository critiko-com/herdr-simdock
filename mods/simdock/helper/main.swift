import AppKit
import CoreImage
import Foundation
import Network
import ObjectiveC
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func object(_ target: AnyObject, _ name: String) -> AnyObject? {
    let sel = NSSelectorFromString(name)
    guard target.responds(to: sel) else { return nil }
    return target.perform(sel)?.takeUnretainedValue()
}

let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")!

func number(_ target: AnyObject, _ name: String) -> UInt32? {
    let sel = NSSelectorFromString(name)
    guard target.responds(to: sel) else { return nil }
    typealias Fn = @convention(c) (AnyObject, Selector) -> UInt32
    return unsafeBitCast(msgSend, to: Fn.self)(target, sel)
}

func symbol<T>(_ name: String, as type: T.Type) -> T? {
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
}

enum Simulator {
    static let developerDir: String = {
        if let dir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !dir.isEmpty { return dir }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = out
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    static func load() {
        for path in [
            "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
            "\(developerDir)/../SharedFrameworks/SimulatorKit.framework/SimulatorKit",
            "\(developerDir)/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit",
        ] { _ = dlopen(path, RTLD_NOW) }
    }

    static func device(_ udid: String) throws -> NSObject {
        guard let cls = NSClassFromString("SimServiceContext") as? NSObject.Type,
              let context = cls.perform(NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"),
                                        with: developerDir, with: nil)?.takeUnretainedValue() as? NSObject,
              let set = context.perform(NSSelectorFromString("defaultDeviceSetWithError:"), with: nil)?
                .takeUnretainedValue() as? NSObject,
              let devices = set.value(forKey: "devices") as? [NSObject]
        else { throw Failure("CoreSimulator isn't available. Is Xcode installed and selected?") }
        guard let device = devices.first(where: { ($0.value(forKey: "UDID") as? NSUUID)?.uuidString == udid })
        else { throw Failure("No simulator \(udid)") }
        guard device.value(forKey: "stateString") as? String == "Booted" else { throw Failure("The simulator is off") }
        return device
    }

    static func typeIdentifier(_ device: NSObject) -> String {
        (device.value(forKey: "deviceType") as? NSObject)?.value(forKey: "identifier") as? String ?? ""
    }
}

extension Simulator {
    static func scale(_ device: NSObject) -> Double {
        guard let type = device.value(forKey: "deviceType") as? NSObject,
              let n = (type.value(forKey: "mainScreenScale") as? NSNumber)?.doubleValue, n > 0 else { return 3 }
        return n
    }

    static func takeOver(_ view: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simdock-\(getuid())-\(view).pid")
        if let text = try? String(contentsOf: file, encoding: .utf8), let pid = pid_t(text), pid != getpid() {
            var path = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &path, 4096) > 0, String(cString: path).hasSuffix("/simdockd") { kill(pid, SIGTERM) }
        }
        try? String(getpid()).write(to: file, atomically: true, encoding: .utf8)
    }
}

enum Turn: Int { case none = 0, right, half, left }

final class Panel {
    let descriptor: AnyObject
    let callback = UUID()

    init(_ descriptor: AnyObject) { self.descriptor = descriptor }

    var properties: AnyObject? { object(descriptor, "screenProperties") }
    var id: UInt32 { properties.flatMap { number($0, "screenID") } ?? 0 }
    var on: Bool { properties.flatMap { number($0, "powerState") } == 1 }
    var orientation: UInt32 { properties.flatMap { number($0, "uiOrientation") } ?? 1 }
    var deviceName: String { properties.flatMap { object($0, "deviceName") } as? String ?? "" }
    var surface: IOSurface? { object(descriptor, "framebufferSurface").map { unsafeBitCast($0, to: IOSurface.self) } }

    var width: Int { surface.map(IOSurfaceGetWidth) ?? 0 }
    var height: Int { surface.map(IOSurfaceGetHeight) ?? 0 }

    var turn: Turn {
        switch orientation {
        case 2: return .half
        case 3: return .right
        case 4: return .left
        default: return .none
        }
    }
}

@objc protocol ScreenCallbacks {
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func register(_ id: UUID, queue: DispatchQueue, frame: @convention(block) @escaping () -> Void,
                  surfaces: @convention(block) @escaping () -> Void, properties: @convention(block) @escaping () -> Void)
}

struct Bend: Equatable {
    let w, h, tilt: Double

    var rim: Double { max(5, min(w, h) * 0.024) }
    var across: Bool { w > h }
    var long: Double { max(w, h) + 2 * rim }
    var short: Double { min(w, h) + 2 * rim }
    private var eye: Double { long * 1.9 }

    init?(size: CGSize, angle: Double) {
        guard angle < 176 else { return nil }
        (w, h, tilt) = (size.width, size.height, (180 - max(angle, 40)) / 2 * .pi / 180)
    }

    private func seen(_ u: Double, _ v: Double) -> (Double, Double) {
        let s = eye / (eye - abs(u) * sin(tilt))
        return (u * cos(tilt) * s, v * s)
    }

    private func flat(_ x: Double, _ y: Double) -> (Double, Double) {
        let u = abs(x) * eye / (eye * cos(tilt) + abs(x) * sin(tilt))
        return (u * (x < 0 ? -1 : 1), y * (eye - u * sin(tilt)) / eye)
    }

    var size: CGSize {
        let (a, b) = seen(long / 2, short / 2)
        return across ? CGSize(width: 2 * a, height: 2 * b) : CGSize(width: 2 * b, height: 2 * a)
    }

    func onPicture(_ p: CGPoint) -> CGPoint {
        let x = (p.x - 0.5) * w, y = (p.y - 0.5) * h
        let (a, b) = across ? seen(x, y) : seen(y, x)
        return CGPoint(x: (across ? a : b) / size.width + 0.5, y: (across ? b : a) / size.height + 0.5)
    }

    func onScreen(_ p: CGPoint) -> CGPoint {
        let x = (p.x - 0.5) * size.width, y = (p.y - 0.5) * size.height
        let (a, b) = across ? flat(x, y) : flat(y, x)
        return CGPoint(x: (across ? a : b) / w + 0.5, y: (across ? b : a) / h + 0.5)
    }

    func corner(_ u: Double, _ v: Double) -> CIVector {
        let (a, b) = seen(u, v)
        return across ? CIVector(x: size.width / 2 + a, y: size.height / 2 + b) : CIVector(x: size.width / 2 + b, y: size.height / 2 + a)
    }
}

final class Screen {
    let queue = DispatchQueue(label: "simdock.screen", qos: .userInteractive)
    private let device: NSObject
    private let frames: URL, view: String
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private(set) var panels: [Panel] = []
    private var inner = false
    private var last: (surface: UInt32, seed: UInt32, turn: Int, size: Int)?
    private var angle: Double?, body: (size: CGSize, image: CIImage, hole: CIImage)?
    private(set) var bend: Bend?
    var behind = CIColor(red: 0.094, green: 0.098, blue: 0.11)
    private var slot: Int, due = false
    var nextAt = DispatchTime.now()

    static let ring = 12
    var slow = false
    var longEdge = 1200
    var paused = true
    var onFrame: (([String: Any]) -> Void)?

    init(device: NSObject, frames: URL, view: String, slot: Int) throws {
        self.device = device
        self.slot = slot % Self.ring
        self.frames = frames
        self.view = view
        guard let io = object(device, "io") else { throw Failure("The simulator has no screen") }
        _ = object(io, "updateIOPorts")
        let ports = object(io, "deviceIOPorts") as? [AnyObject] ?? []
        for port in ports {
            guard let id = object(port, "portIdentifier"), "\(id)" == "com.apple.framebuffer.display",
                  let descriptor = object(port, "descriptor"),
                  descriptor.responds(to: NSSelectorFromString("framebufferSurface")) else { continue }
            let panel = Panel(descriptor)
            if panel.deviceName.hasPrefix("primary") { panels.append(panel) }
        }
        if panels.isEmpty { throw Failure("The simulator has no built-in screen") }
        for panel in panels {
            unsafeBitCast(panel.descriptor, to: ScreenCallbacks.self).register(
                panel.callback, queue: queue,
                frame: { [weak self] in self?.changed() },
                surfaces: { [weak self] in self?.changed() },
                properties: { [weak self] in self?.changed() })
        }
    }

    func stop() {
        let sel = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        for panel in panels where panel.descriptor.responds(to: sel) { _ = panel.descriptor.perform(sel, with: panel.callback) }
    }

    var active: Panel { (inner ? panels.max { $0.id < $1.id } : panels.min { $0.id < $1.id })! }

    func hinge(_ degrees: Double) {
        guard degrees != angle else { return }
        if angle == nil { inner = degrees >= 90 }
        angle = degrees
        refresh()
    }

    func isLit(_ panel: Panel) -> Bool {
        guard let surface = panel.surface else { return false }
        let image = CIImage(ioSurface: surface), peak = image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(peak, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return pixel[0] > 6 || pixel[1] > 6 || pixel[2] > 6
    }

    private func follow() {
        guard panels.count > 1, let other = panels.first(where: { $0 !== active }), !isLit(active), isLit(other) else { return }
        inner.toggle()
        last = nil
    }

    func changed() {
        guard !paused, !due else { return }
        due = true
        let now = DispatchTime.now()
        nextAt = max(now, nextAt)
        queue.asyncAfter(deadline: nextAt) { [self] in
            due = false
            nextAt = .now() + .milliseconds(slow ? 1000 : 33)
            if !paused { write() }
        }
    }

    func refresh() { last = nil; changed() }

    func upright(_ panel: Panel) -> CIImage? {
        guard let surface = panel.surface else { return nil }
        let image = CIImage(ioSurface: surface, options: [.colorSpace: space])
        switch panel.turn {
        case .none: return image
        case .right: return image.oriented(.right)
        case .half: return image.oriented(.down)
        case .left: return image.oriented(.left)
        }
    }

    private func write() {
        follow()
        let panel = active
        guard let surface = panel.surface else { return }
        let stamp = (IOSurfaceGetID(surface), IOSurfaceGetSeed(surface), panel.turn.rawValue, longEdge)
        if let last, last == stamp { return }
        guard var image = upright(panel) else { return }
        last = stamp
        let scale = min(1, CGFloat(longEdge) / max(image.extent.width, image.extent.height))
        image = image.samplingLinear().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var full = Double(max(panel.width, panel.height))
        bend = panels.count > 1 && inner ? Bend(size: image.extent.size, angle: angle ?? 180) : nil
        if let bend {
            full *= max(bend.size.width, bend.size.height) / max(image.extent.width, image.extent.height)
            image = folded(image, bend)
        }
        let size = CGRect(x: 0, y: 0, width: floor(image.extent.width), height: floor(image.extent.height))
        let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85]
        guard let jpeg = context.jpegRepresentation(of: image.cropped(to: size), colorSpace: space, options: options)
        else { return }
        let name = "\(view)-\(slot).jpg"
        do { try jpeg.write(to: frames.appendingPathComponent(name)) } catch { return }
        onFrame?(["slot": slot, "w": Int(size.width), "h": Int(size.height), "panel": panel.id, "turn": panel.turn.rawValue, "full": full, "bent": bend != nil])
        slot = (slot + 1) % Self.ring
    }

    private func shell(_ size: CGSize, _ rim: Double) -> (image: CIImage, hole: CIImage) {
        if let body, body.size == size { return (body.image, body.hole) }
        let outer = CGRect(x: 0, y: 0, width: size.width + 2 * rim, height: size.height + 2 * rim), radius = min(size.width, size.height) * 0.115
        func canvas() -> CGContext {
            CGContext(data: nil, width: Int(outer.width.rounded(.up)), height: Int(outer.height.rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let c = canvas(), mask = canvas()
        mask.addPath(CGPath(roundedRect: outer.insetBy(dx: rim - 1, dy: rim - 1), cornerWidth: radius, cornerHeight: radius, transform: nil))
        mask.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        mask.fillPath()
        c.addPath(CGPath(roundedRect: outer.insetBy(dx: 1.5, dy: 1.5), cornerWidth: radius + rim, cornerHeight: radius + rim, transform: nil))
        c.addPath(CGPath(roundedRect: outer.insetBy(dx: rim, dy: rim), cornerWidth: radius, cornerHeight: radius, transform: nil))
        c.setFillColor(CGColor(srgbRed: 0.106, green: 0.106, blue: 0.114, alpha: 1))
        c.fillPath(using: .evenOdd)
        c.addPath(CGPath(roundedRect: outer.insetBy(dx: 1.5, dy: 1.5), cornerWidth: radius + rim, cornerHeight: radius + rim, transform: nil))
        c.setStrokeColor(CGColor(srgbRed: 0.357, green: 0.357, blue: 0.376, alpha: 1))
        c.setLineWidth(3)
        c.strokePath()
        let image = CIImage(cgImage: c.makeImage()!), hole = CIImage(cgImage: mask.makeImage()!)
        body = (size, image, hole)
        return (image, hole)
    }

    private func folded(_ screen: CIImage, _ bend: Bend) -> CIImage {
        let rim = bend.rim, (frame, hole) = shell(screen.extent.size, rim)
        let glass = screen.transformed(by: CGAffineTransform(translationX: rim, y: rim)).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: hole])
        let device = frame.composited(over: glass)
        let whole = CGRect(x: 0, y: 0, width: screen.extent.width + 2 * rim, height: screen.extent.height + 2 * rim)
        let l = bend.long / 2, s = bend.short / 2, deep = sin(bend.tilt) / sin(.pi / 4)
        let canvas = CGRect(x: 0, y: 0, width: bend.size.width.rounded(.up), height: bend.size.height.rounded(.up))
        var picture = CIImage(color: behind).cropped(to: canvas)
        for far in [false, true] {
            let part = bend.across ? CGRect(x: far ? l : 0, y: 0, width: l, height: whole.height) : CGRect(x: 0, y: far ? l : 0, width: whole.width, height: l)
            let crease = bend.across ? CGPoint(x: l, y: 0) : CGPoint(x: 0, y: l), reach = (far ? 1.0 : -1.0) * l * 0.35
            let shade = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: crease), "inputPoint1": CIVector(x: crease.x + (bend.across ? reach : 0), y: crease.y + (bend.across ? 0 : reach)),
                "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0.34 * deep), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: (far ? 0.03 : 0.1) * deep),
            ])!.outputImage!.cropped(to: whole)
            let half = shade.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: device]).cropped(to: part)
            let (u0, u1) = far ? (0, l) : (-l, 0)
            let corners = bend.across
                ? [bend.corner(u0, s), bend.corner(u1, s), bend.corner(u1, -s), bend.corner(u0, -s)]
                : [bend.corner(u1, -s), bend.corner(u1, s), bend.corner(u0, s), bend.corner(u0, -s)]
            picture = half.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": corners[0], "inputTopRight": corners[1], "inputBottomRight": corners[2], "inputBottomLeft": corners[3],
            ]).composited(over: picture)
        }
        return picture.cropped(to: canvas)
    }

    func png(scale: Double) -> Data? {
        follow()
        guard var image = upright(active) else { return nil }
        if scale < 1 {
            let w = (image.extent.width * scale).rounded(), h = (image.extent.height * scale).rounded()
            image = image.samplingLinear().transformed(by: CGAffineTransform(scaleX: w / image.extent.width, y: h / image.extent.height))
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return context.pngRepresentation(of: image, format: .RGBA8, colorSpace: space)
    }
}

final class Input {
    private typealias Mouse = @convention(c) (UnsafePointer<CGPoint>, UnsafePointer<CGPoint>?, UInt32, Int32, CGFloat, CGFloat, UInt32) -> UnsafeMutableRawPointer?
    private typealias Button = @convention(c) (Int32, Int32, Int32) -> UnsafeMutableRawPointer?
    private typealias Key = @convention(c) (UInt32, UInt32) -> UnsafeMutableRawPointer?
    private typealias Usage = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?

    let queue = DispatchQueue(label: "simdock.input", qos: .userInteractive)
    private let device: NSObject
    private let client: AnyObject
    private let mouse = symbol("IndigoHIDMessageForMouseNSEvent", as: Mouse.self)
    private let button = symbol("IndigoHIDMessageForButton", as: Button.self)
    private let key = symbol("IndigoHIDMessageForKeyboardArbitrary", as: Key.self)
    private let usage = symbol("IndigoHIDMessageForHIDArbitrary", as: Usage.self)
    let guest: Guest?
    private var touching: Bool?
    private enum Landed { case plain, edge, beside }
    private var bent: Landed?

    init(device: NSObject, guest: Guest?) throws {
        self.device = device
        self.guest = guest
        guard let cls = NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient") as? NSObject.Type
        else { throw Failure("This Xcode has no simulator input client") }
        typealias Alloc = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>
        typealias Init = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject, UnsafeMutablePointer<NSError?>) -> Unmanaged<AnyObject>?
        let raw = unsafeBitCast(msgSend, to: Alloc.self)(cls, NSSelectorFromString("alloc"))
        var error: NSError?
        guard let made = withUnsafeMutablePointer(to: &error, {
            unsafeBitCast(msgSend, to: Init.self)(raw, NSSelectorFromString("initWithDevice:error:"), device, $0)
        }) else { throw Failure(error?.localizedDescription ?? "Couldn't connect to the simulator's input") }
        client = made.takeRetainedValue()
    }

    private func send(_ message: UnsafeMutableRawPointer?) {
        guard let message else { return }
        typealias Send = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer, ObjCBool, AnyObject?, AnyObject?) -> Void
        let sel = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
        unsafeBitCast(msgSend, to: Send.self)(client, sel, message, true, nil, nil)
    }

    private func native(_ p: CGPoint, _ turn: Turn) -> CGPoint {
        switch turn {
        case .none: return p
        case .right: return CGPoint(x: p.y, y: 1 - p.x)
        case .half: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case .left: return CGPoint(x: 1 - p.y, y: p.x)
        }
    }

    func touch(_ points: [CGPoint], down: Bool, edge: Bool, panel: Panel, duo: Bool) {
        guard var a = points.first, down || touching != nil else { return }
        let turn = panel.turn, lands = touching == nil
        let ours = touching ?? (guest?.soon() == true)
        touching = down ? ours : nil
        if lands, !ours { guest?.revive() }
        if ours {
            let edges: [UInt32] = [0x104_0000, 0x404_0000, 0x204_0000, 0x804_0000]
            let at = points.prefix(2).map { let p = native($0, turn); return "\(p.x) \(p.y)" }.joined(separator: " ")
            guest?.post("touch \(panel.deviceName) \(!down ? 2 : lands ? 0 : 1) \(edge && points.count == 1 ? edges[turn.rawValue] : 0) \(at)")
            return
        }
        guard let mouse else { return }
        let target: UInt32 = duo ? 0x4000_0000 | panel.id : 0x32
        let edges: [UInt32] = [3, 4, 1, 2]
        a = native(a, turn)
        if points.count > 1 {
            var b = native(points[1], turn)
            send(mouse(&a, &b, target, down ? 1 : 2, 1, 1, 0))
        } else {
            send(mouse(&a, nil, target, down ? 1 : 2, 1, 1, edge ? edges[turn.rawValue] : 0))
        }
    }

    func touchBent(_ points: [CGPoint], down: Bool, panel: Panel) {
        guard let p = points.first else { return }
        if bent == nil {
            guard down else { return }
            let near = (-0.02...1.02).contains(p.x) && (-0.02...1.02).contains(p.y)
            bent = near ? (p.y > 0.965 ? .edge : .plain) : .beside
        }
        let kind = bent
        if !down { bent = nil }
        guard kind != .beside else { return }
        let inside = points.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) }
        touch(inside, down: down, edge: kind == .edge, panel: panel, duo: true)
    }

    func press(usage code: UInt32, modifiers: [UInt32]) {
        if let guest, guest.soon() {
            for m in modifiers { guest.post("key 7 \(m) 1") }
            guest.post("key 7 \(code) 1")
            usleep(8_000)
            guest.post("key 7 \(code) 0")
            for m in modifiers.reversed() { guest.post("key 7 \(m) 0") }
            return
        }
        guard let key else { return }
        for m in modifiers { send(key(m, 1)) }
        send(key(code, 1))
        send(key(code, 2))
        for m in modifiers.reversed() { send(key(m, 2)) }
    }

    func hardware(page: UInt32, _ code: UInt32, hold: useconds_t = 120_000) {
        if let guest, guest.isReady {
            _ = guest.send("key \(page) \(code) 1"); usleep(hold); _ = guest.send("key \(page) \(code) 0")
        } else if let usage {
            send(usage(0x32, page, code, 1)); usleep(60_000); send(usage(0x32, page, code, 2))
        }
    }

    func named(_ source: Int32, hold: useconds_t = 40_000) {
        guard let button else { return }
        send(button(source, 1, 0x33)); usleep(hold); send(button(source, 2, 0x33))
    }

    func orientation(_ value: UInt32, duo: Bool) -> Bool {
        if duo, let guest { return guest.send("orientation \(value)") }
        typealias Lookup = @convention(c) (AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> mach_port_t
        let port = unsafeBitCast(msgSend, to: Lookup.self)(device, NSSelectorFromString("lookup:error:"), "PurpleWorkspacePort", nil)
        guard port != 0 else { return false }
        var bytes = [UInt32](repeating: 0, count: 28)
        bytes[0x18 / 4] = 50 | 0x20000
        bytes[0x48 / 4] = 4
        bytes[0x4C / 4] = value
        return bytes.withUnsafeMutableBytes { raw in
            let header = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
            header.pointee = mach_msg_header_t(msgh_bits: mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND), msgh_size: 108,
                                               msgh_remote_port: port, msgh_local_port: 0, msgh_voucher_port: 0, msgh_id: 0x7B)
            return mach_msg_send(header) == KERN_SUCCESS
        }
    }
}

final class Guest {
    private let udid: String, path: String
    private var process: Process?, input: FileHandle?
    private let lock = NSLock(), state = NSCondition()
    private var ready = false, count = 0, answered = (id: 0, ok: false)
    var onAngle: ((Double) -> Void)?

    init(udid: String, path: String) { self.udid = udid; self.path = path }

    var isReady: Bool { state.lock(); defer { state.unlock() }; return ready }

    func start() {
        guard process?.isRunning != true else { return }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl", "spawn", udid, path]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        ready = false
        do { try p.run() } catch { return }
        process = p
        input = i.fileHandleForWriting
        let output = o.fileHandleForReading
        Thread.detachNewThread { [self] in
            var buffer = Data()
            while case let data = output.availableData, !data.isEmpty {
                buffer.append(data)
                while let end = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<end], as: UTF8.self)
                    buffer = Data(buffer[(end + 1)...])
                    if line.hasPrefix("angle "), let degrees = Double(line.dropFirst(6)) { onAngle?(degrees) }
                    else {
                        let words = line.split(separator: " ")
                        state.lock()
                        if line == "ready" { ready = true }
                        else if words.count == 2, let id = Int(words[1]) { answered = (id, words[0] == "OK") }
                        state.broadcast()
                        state.unlock()
                    }
                }
            }
            state.lock()
            if process === p { ready = false }
            state.unlock()
        }
    }

    func soon() -> Bool { isReady || (process?.isRunning == true && wait(2) { self.ready }) }

    func revive() { lock.lock(); defer { lock.unlock() }; start() }

    func post(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        try? input?.write(contentsOf: Data("0 \(line)\n".utf8))
    }

    func send(_ line: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        start()
        guard wait(20, { self.ready }), let input else { return false }
        count += 1
        let id = count
        guard (try? input.write(contentsOf: Data("\(id) \(line)\n".utf8))) != nil else { return false }
        return wait(4) { self.answered.id == id } && answered.ok
    }

    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(seconds)
        state.lock(); defer { state.unlock() }
        while !done() { if !state.wait(until: until) { return done() } }
        return true
    }

    func stop() { try? input?.close(); process?.terminate() }
}

final class Server {
    private let udid: String, device: NSObject, screen: Screen, input: Input, duo: Bool
    private let token = UUID().uuidString
    private let queue = DispatchQueue(label: "simdock.server")
    private var listener: NWListener!
    private let view: String
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var agents: Set<ObjectIdentifier> = []
    private var holding: Int?
    private var pose = "", angle = 0.0, recorder: Process?, leaving: DispatchWorkItem?

    init(udid: String, frames: URL, view: String, slot: Int, guest: String?) throws {
        Simulator.load()
        self.udid = udid
        self.view = view
        device = try Simulator.device(udid)
        duo = Simulator.typeIdentifier(device).hasSuffix(".iPhone-Duo")
        screen = try Screen(device: device, frames: frames, view: view, slot: slot)
        input = try Input(device: device, guest: guest.map { Guest(udid: udid, path: $0) })
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        (parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        listener = try NWListener(using: parameters)
        input.guest?.onAngle = { [weak self] in self?.hinge($0) }
        input.guest?.start()
        screen.onFrame = { [weak self] picture in self?.tell(picture.merging(["t": "frame"]) { a, _ in a }) }
    }

    private func hinge(_ degrees: Double) {
        screen.queue.async { self.screen.hinge(degrees) }
        queue.async { [self] in
            angle = degrees
            let name = degrees < 45 ? "closed" : degrees < 160 ? "book" : "open"
            if name != pose { pose = name; tell(["t": "pose", "name": name]) }
        }
    }

    func run() {
        listener.newConnectionHandler = { [self] c in c.start(queue: queue); greet(c, Data()) }
        listener.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                Running.write(view: view, port: Int(listener.port!.rawValue), token: token, udid: udid)
                let ready: [String: Any] = ["port": Int(listener.port!.rawValue), "token": token]
                print(String(decoding: try! JSONSerialization.data(withJSONObject: ready), as: UTF8.self))
                fflush(stdout)
                freopen("/dev/null", "w", stdout)
                leaveSoon()
            case .failed(let error): fail("\(error)")
            default: break
            }
        }
        listener.start(queue: queue)
        let watch = DispatchSource.makeTimerSource(queue: queue)
        watch.schedule(deadline: .now() + 2, repeating: 2)
        watch.setEventHandler { [self] in
            if device.value(forKey: "stateString") as? String != "Booted" { tell(["t": "off"]); queue.asyncAfter(deadline: .now() + 0.2) { self.quit() } }
        }
        watch.resume()
        withExtendedLifetime(watch) { dispatchMain() }
    }

    private func quit() -> Never {
        recorder?.interrupt(); recorder?.waitUntilExit()
        screen.stop(); input.guest?.stop()
        Running.remove(view: view)
        exit(0)
    }

    private func leaveSoon() {
        leaving?.cancel()
        let work = DispatchWorkItem { [self] in if panels.isEmpty { quit() } }
        leaving = work
        queue.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private var panels: [NWConnection] { clients.filter { !agents.contains($0.key) }.map(\.value) }

    private func tell(_ message: [String: Any], only: NWConnection? = nil) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        let picture = message["t"] as? String == "frame"
        queue.async { [self] in
            for c in only.map({ [$0] }) ?? (picture ? panels : Array(clients.values)) { c.send(content: data, completion: .idempotent) }
        }
    }

    private func greet(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, done, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.firstIndex(of: 10) else {
                if done || error != nil || buffer.count > 256 { c.cancel() } else { greet(c, buffer) }
                return
            }
            let hello = String(decoding: buffer[..<end], as: UTF8.self)
            guard hello == token || hello == "\(token) agent" else { return c.cancel() }
            clients[ObjectIdentifier(c)] = c
            if hello != token {
                agents.insert(ObjectIdentifier(c))
                return listen(c, Data(buffer[(end + 1)...]))
            }
            leaving?.cancel()
            tell(["t": "hello", "duo": duo, "pad": Simulator.typeIdentifier(device).contains(".iPad"), "ring": Screen.ring, "pose": pose, "scale": Simulator.scale(device)])
            screen.queue.async { [self] in screen.paused = false; screen.refresh() }
            listen(c, Data(buffer[(end + 1)...]))
        }
    }

    private func listen(_ c: NWConnection, _ buffer: Data) {
        var buffer = buffer
        while let end = buffer.firstIndex(of: 10) {
            if let m = try? JSONSerialization.jsonObject(with: buffer[..<end]) as? [String: Any] { handle(m, c) }
            buffer = Data(buffer[(end + 1)...])
        }
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
            if let data { listen(c, buffer + data); return }
            if done || error != nil {
                c.cancel()
                clients[ObjectIdentifier(c)] = nil
                if agents.remove(ObjectIdentifier(c)) == nil, panels.isEmpty { screen.queue.async { self.screen.paused = true }; leaveSoon() }
            }
        }
    }

    private func handle(_ m: [String: Any], _ from: NWConnection) {
        let isAgent = agents.contains(ObjectIdentifier(from))
        let act = m["t"] as? String ?? ""
        func value(_ k: String) -> Double { (m[k] as? NSNumber)?.doubleValue ?? 0 }
        switch act {
        case "view":
            screen.queue.async { [self] in
                screen.paused = m["paused"] as? Bool ?? false
                screen.slow = m["slow"] as? Bool ?? false
                screen.nextAt = .now()
                let edge = Int(value("edge"))
                if edge > 0 { screen.longEdge = min(3000, max(300, edge)) }
                if let hex = m["behind"] as? String, let n = UInt32(hex.dropFirst().prefix(6), radix: 16) {
                    screen.behind = CIColor(red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
                }
                screen.refresh()
            }
        case "touch":
            let points = (m["p"] as? [[Double]] ?? []).filter { $0.count == 2 }.map {
                CGPoint(x: min(1, max(0, $0[0])), y: min(1, max(0, $0[1])))
            }
            let down = m["down"] as? Bool ?? false, edge = m["edge"] as? Bool ?? false
            screen.queue.async { [self] in
                let bend = screen.bend
                if isAgent, let p = points.first {
                    let seen = bend?.onPicture(p) ?? p
                    tell(["t": "finger", "p": [seen.x, seen.y], "down": down])
                }
                guard !isAgent, let bend else {
                    return input.queue.async { [self] in input.touch(points, down: down, edge: edge, panel: screen.active, duo: duo) }
                }
                let spots = points.map(bend.onScreen)
                input.queue.async { [self] in input.touchBent(spots, down: down, panel: screen.active) }
            }
        case "key":
            let mods = (m["mods"] as? [Int] ?? []).map(UInt32.init)
            input.queue.async { [self] in input.press(usage: UInt32(value("usage")), modifiers: mods) }
        case "text":
            let hex = (m["text"] as? String ?? "").utf8.map { String(format: "%02x", $0) }.joined()
            input.queue.async { [self] in if input.guest?.send("text \(hex)") != true { tell(["t": "error", "what": "text"]) } }
        case "clip-in": clipIn(paste: m["paste"] as? Bool ?? false)
        case "clip-out": queue.async { [self] in
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["simctl", "pbpaste", udid]
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return tell(["t": "error", "what": "clipboard"]) }
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard !text.isEmpty else { return tell(["t": "error", "what": "clipboard"]) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            tell(["t": "clip", "way": "out"])
        }
        case "button": input.queue.async { [self] in press(m["name"] as? String ?? "") }
        case "orientation":
            input.queue.async { [self] in if !input.orientation(UInt32(value("value")), duo: duo) { tell(["t": "error", "what": "rotate"]) } }
        case "turn": input.queue.async { [self] in
            let panel = screen.active
            let inner = duo && panel.id != 1, now = holding ?? (panel.turn.rawValue + (inner ? 3 : 0)) % 4
            let next = now == 3 && !inner && !Simulator.typeIdentifier(device).contains(".iPad") ? 1 : (now + 3) % 4
            if input.orientation([1, 4, 2, 3][next], duo: duo) { holding = next } else { tell(["t": "error", "what": "rotate"]) }
        }
        case "pick": tell(["t": "pick", "udid": m["udid"] as? String ?? ""])
        case "sync": input.queue.async { [self] in tell(["t": "done"], only: from) }
        case "pose":
            let name = m["name"] as? String ?? ""
            guard duo, let to = ["closed": 0, "book": 130, "open": 180][name] else { return }
            let from = angle
            input.queue.async { [self] in
                if input.guest?.send("sweep \(from) \(to) 500") != true { tell(["t": "error", "what": "pose"]) }
            }
        case "screenshot": screenshot(m, for: isAgent ? from : nil)
        case "record": record(m["path"] as? String)
        case "state":
            let panel = screen.active, scale = Simulator.scale(device), across = panel.turn == .left || panel.turn == .right
            let size = (across ? (panel.height, panel.width) : (panel.width, panel.height))
            tell(["t": "state", "angle": angle, "pose": pose, "duo": duo, "udid": udid, "name": device.value(forKey: "name") as? String ?? "",
                  "w": (Double(size.0) / scale).rounded(), "h": (Double(size.1) / scale).rounded(), "active": panel.id,
                  "panels": screen.panels.map { ["id": $0.id, "name": $0.deviceName, "on": $0.on, "lit": screen.isLit($0), "orientation": $0.orientation] as [String: Any] }], only: from)
        default: break
        }
    }

    private func screenshot(_ m: [String: Any], for agent: NWConnection?, since: Date = Date(), last: UInt32? = nil, calm: Int = 0) {
        screen.queue.asyncAfter(deadline: .now() + (last == nil ? 0 : 0.08)) { [self] in
            if m["still"] as? Bool == true, Date().timeIntervalSince(since) < 4 {
                let seed = screen.active.surface.map(IOSurfaceGetSeed), calm = seed == last ? calm + 1 : 0
                if calm < 6 { return screenshot(m, for: agent, since: since, last: seed ?? 0, calm: calm) }
            }
            let scale = m["points"] as? Bool == true ? 1 / Simulator.scale(device) : 1
            guard let path = m["path"] as? String, let data = screen.png(scale: scale),
                  (try? data.write(to: URL(fileURLWithPath: path))) != nil else { return tell(["t": "error", "what": "screenshot"], only: agent) }
            if m["copy"] as? Bool == true {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([URL(fileURLWithPath: path) as NSURL])
            }
            tell(["t": "screenshot", "path": path, "for": m["for"] as? String ?? ""], only: agent)
        }
    }

    private func clipIn(paste: Bool) {
        let board = NSPasteboard.general
        var type = "public.utf8-plain-text", data = board.string(forType: .string).map { Data($0.utf8) }
        if data == nil {
            type = "public.png"
            data = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        }
        input.queue.async { [self] in
            if let data {
                let digits = Array("0123456789abcdef".utf8)
                let hex = String(decoding: data.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
                guard input.guest?.send("clip \(type) \(hex)") == true else { return tell(["t": "error", "what": "clipboard"]) }
            }
            if paste { usleep(50_000); input.press(usage: 25, modifiers: [227]) }
            else { tell(data == nil ? ["t": "error", "what": "clipboard"] : ["t": "clip", "way": "in"]) }
        }
    }

    private func press(_ name: String) {
        switch name {
        case "home":
            typealias Launch = @convention(c) (AnyObject, Selector, NSString, NSDictionary, UnsafeMutablePointer<pid_t>, UnsafeMutablePointer<NSError?>?) -> ObjCBool
            var pid: pid_t = 0
            _ = unsafeBitCast(msgSend, to: Launch.self)(device, NSSelectorFromString("launchApplicationWithID:options:pid:error:"),
                                                       "com.apple.springboard", [:], &pid, nil)
        case "lock": if input.guest?.isReady == true { input.hardware(page: 0x0C, 0x30) } else { input.named(1) }
        case "siri": if input.guest?.isReady == true { input.hardware(page: 0x0C, 0x30, hold: 1_300_000) } else { input.named(0x40_0002, hold: 300_000) }
        case "volume-up": input.hardware(page: 0x0C, 0xE9)
        case "volume-down": input.hardware(page: 0x0C, 0xEA)
        case "keyboard": if input.guest?.isReady == true { input.hardware(page: 0x0C, 0x1AE) } else { input.named(0x3F0) }
        default: break
        }
    }

    private func record(_ path: String?) {
        if let path, recorder == nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["simctl", "io", udid, "recordVideo", "--display=\(screen.active.id)", "--force", path]
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [self] p in
                queue.async { self.recorder = nil }
                let ok = FileManager.default.fileExists(atPath: path)
                tell(ok ? ["t": "recorded", "path": path] : ["t": "error", "what": "record"])
            }
            do { try p.run(); recorder = p; tell(["t": "recording"]) } catch { tell(["t": "error", "what": "record"]) }
        } else if path == nil { recorder?.interrupt() }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.dropFirst().first == "do" { agent(Array(CommandLine.arguments.dropFirst(2))) }
var options: [String: String] = [:]
var rest = Array(CommandLine.arguments.dropFirst(2))
while rest.count >= 2 { options[String(rest[0].dropFirst(2))] = rest[1]; rest.removeFirst(2) }
guard let udid = options["udid"], let frames = options["frames"], let view = options["view"] else {
    fail("usage: simdockd start --udid <UDID> --frames <dir> --view <name> [--guest <program>]")
}

switch CommandLine.arguments[1] {
case "start":
    let child = Process(), out = Pipe(), err = Pipe()
    child.executableURL = Bundle.main.executableURL
    child.arguments = ["serve"] + CommandLine.arguments.dropFirst(2)
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = out
    child.standardError = err
    do { try child.run() } catch { fail("\(error)") }
    let line = out.fileHandleForReading.availableData
    if line.isEmpty {
        fail(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    FileHandle.standardOutput.write(line)
case "serve":
    setsid()
    Simulator.takeOver(view)
    do { try Server(udid: udid, frames: URL(fileURLWithPath: frames), view: view, slot: Int(options["slot"] ?? "") ?? 0, guest: options["guest"]).run() } catch { fail("\(error)") }
default: fail("Unknown command \(CommandLine.arguments[1])")
}
