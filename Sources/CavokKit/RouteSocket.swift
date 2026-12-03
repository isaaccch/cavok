import CavokSys
import Darwin
import Foundation

public enum RouteSocket {
    public static let publicDestination = RouteQuery.ipv4Destination

    public static func available() -> Bool {
        cavok_route_socket_ok()
    }

    /// Interface for one literal address. Nil when the socket is blocked or the address is not a literal.
    public static func interface(for address: String) -> String? {
        guard PacketDrop.isIPLiteral(address) else { return nil }
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        let code = address.withCString { cavok_route_interface($0, &name, Int32(name.count)) }
        guard code == 0 else { return nil }
        let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    /// Interface for `1.1.1.1`, and whether that interface is a street door.
    /// A 100.64 address counts. Unknown is not physical: a failed read must not quit anything.
    public static func publicRoute(carrierGrade: Set<String>? = nil) -> (interface: String?, physical: Bool) {
        let grade = carrierGrade ?? CarrierGradeNat.liveInterfaces()
        let name = interface(for: publicDestination)
        return (name, kind(interface: name, carrierGrade: grade) == .physical)
    }

    /// Route kind for a destination. A missing literal uses the public address, the same lookup as `route -n get 1.1.1.1`.
    /// A `utun` with a 100.64 address is physical.
    public static func kind(for address: String?) -> PacketDrop.RouteKind {
        if let address, PacketDrop.isLoopbackAddress(address) { return .loopback }
        let literal = address.flatMap { PacketDrop.isIPLiteral($0) ? $0 : nil } ?? publicDestination
        return kind(interface: interface(for: literal), carrierGrade: CarrierGradeNat.liveInterfaces())
    }

    /// `nil` is unknown. A name in `carrierGrade` is physical even when the name is `utun`.
    public static func kind(interface name: String?, carrierGrade: Set<String>) -> PacketDrop.RouteKind {
        guard let name else { return .unknown }
        if carrierGrade.contains(name) { return .physical }
        return PacketDrop.kind(interface: name)
    }
}

public enum ProcessTable {
    /// Start time only. Used to reuse a cached protect decision without reading arguments.
    public static func startTime(_ pid: Int32) -> (UInt64, UInt64)? {
        var sec: UInt64 = 0
        var usec: UInt64 = 0
        guard cavok_proc_start(pid, &sec, &usec) == 0 else { return nil }
        return (sec, usec)
    }

    public static func snap(_ pid: Int32) -> ProcSnap? {
        var ppid: Int32 = 0
        var startSec: UInt64 = 0
        var startUsec: UInt64 = 0
        var command = [CChar](repeating: 0, count: 4096)
        guard cavok_proc_read(pid, &ppid, &startSec, &startUsec, &command, Int32(command.count)) == 0 else { return nil }
        return ProcSnap(
            pid: pid,
            ppid: ppid,
            startSec: startSec,
            startUsec: startUsec,
            command: String(decoding: command.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        )
    }

    public static func allSnaps() -> [Int32: ProcSnap] {
        var capacity = max(Int(cavok_proc_count()) + 64, 64)
        var chosen: [Int32] = []
        for _ in 0..<6 {
            var buffer = [Int32](repeating: 0, count: capacity)
            let got = Int(cavok_proc_pids(&buffer, Int32(buffer.count)))
            let count = min(max(got, 0), buffer.count)
            chosen = Array(buffer.prefix(count))
            if got < capacity { break }
            capacity *= 2
        }
        var snaps: [Int32: ProcSnap] = [:]
        for pid in chosen where pid > 1 {
            if let snap = snap(pid) { snaps[pid] = snap }
        }
        return snaps
    }

    /// Pids Guard should force-quit, including descendants. Pid 1 is never included.
    public static func protectedPids() -> [Int32] {
        let snaps = allSnaps()
        return snaps.keys.filter { PacketDrop.isProtected(pid: $0, snaps: snaps) }.sorted()
    }

    public static func pid(from token: Data?) -> Int32? {
        guard let token else { return nil }
        let value = token.withUnsafeBytes { raw in
            cavok_pid_from_audit_token(raw.baseAddress, Int32(raw.count))
        }
        return value > 1 ? value : nil
    }
}
