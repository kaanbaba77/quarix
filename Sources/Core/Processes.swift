import Foundation
import Darwin

/// A running process, with the TCP ports it listens on (dev servers like `localhost:3000`) and its working folder.
public struct ProcInfo {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let path: String          // executable
    public let args: String          // full command line
    public var cpu: Double           // % of one core (ps)
    public var rssKB: Int64          // memory as Activity Monitor shows it (footprint), falling back to resident size
    public var seconds: Int          // running time
    public var ports: [UInt16] = []
    public var exposed = false       // a port is reachable from other machines (bound to all interfaces)
    public var cwd = ""

    /// "node", "python3", "Google Chrome Helper"…
    public var name: String { (path as NSString).lastPathComponent }

    /// The command line without the long executable path: "node server.js --port 3000".
    public var shortCommand: String {
        let a = args.trimmingCharacters(in: .whitespaces)
        if !path.isEmpty, a.hasPrefix(path) { return (name + a.dropFirst(path.count)).trimmingCharacters(in: .whitespaces) }
        if let sp = a.firstIndex(of: " "), a.hasPrefix("/") {
            return ((String(a[..<sp]) as NSString).lastPathComponent + a[sp...]).trimmingCharacters(in: .whitespaces)
        }
        return a.hasPrefix("/") ? (a as NSString).lastPathComponent : a
    }
}

public enum Processes {
    /// Every process (yours only unless `allUsers`), with listening ports and working folders filled in.
    public static func snapshot(allUsers: Bool = false) -> [ProcInfo] {
        let me = getuid()
        var list = parsePS(run("/bin/ps", ["-axww", "-o", "pid=,ppid=,uid=,pcpu=,rss=,etime=,args="]))
        if !allUsers { list.removeAll { $0.uid != me } }
        let ports = listeningPorts()
        for i in list.indices {
            if let kb = footprintKB(list[i].pid) { list[i].rssKB = kb }
            if let p = ports[list[i].pid] { list[i].ports = p.ports; list[i].exposed = p.exposed }
            if !list[i].ports.isEmpty { list[i].cwd = cwd(list[i].pid) ?? "" }
        }
        return list
    }

    static func parsePS(_ out: String) -> [ProcInfo] {
        var r: [ProcInfo] = []
        for line in out.split(separator: "\n") {
            var rest = Substring(line)
            var f: [Substring] = []
            for _ in 0..<6 {
                rest = rest.drop { $0 == " " }
                guard let sp = rest.firstIndex(of: " ") else { break }
                f.append(rest[..<sp]); rest = rest[sp...]
            }
            guard f.count == 6, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = UInt32(f[2]) else { continue }
            let args = String(rest.drop { $0 == " " })
            r.append(ProcInfo(pid: pid, ppid: ppid, uid: uid, path: exePath(pid) ?? firstToken(args), args: args,
                              cpu: Double(f[3].replacingOccurrences(of: ",", with: ".")) ?? 0, rssKB: Int64(f[4]) ?? 0,
                              seconds: parseEtime(String(f[5]))))
        }
        return r
    }

    private static func firstToken(_ s: String) -> String { String(s.split(separator: " ").first ?? "") }

    /// ps etime: [[dd-]hh:]mm:ss
    public static func parseEtime(_ s: String) -> Int {
        var days = 0, rest = s
        if let d = s.firstIndex(of: "-") { days = Int(s[..<d]) ?? 0; rest = String(s[s.index(after: d)...]) }
        let parts = rest.split(separator: ":").compactMap { Int($0) }
        var secs = 0
        for p in parts { secs = secs * 60 + p }
        return days * 86400 + secs
    }

    public static func exePath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// Physical footprint (what Activity Monitor calls Memory) — shared pages aren't counted again per process.
    public static func footprintKB(_ pid: Int32) -> Int64? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Int64(info.ri_phys_footprint / 1024) : nil
    }

    public static func cwd(_ pid: Int32) -> String? {
        var vpi = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, size) == size else { return nil }
        let s = withUnsafePointer(to: &vpi.pvi_cdir.vip_path) { p in
            p.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return s.isEmpty ? nil : s
    }

    /// pid → TCP ports in LISTEN state (read straight from the kernel, no lsof).
    public static func listeningPorts() -> [Int32: (ports: [UInt16], exposed: Bool)] {
        var pids = [Int32](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        var out: [Int32: (ports: [UInt16], exposed: Bool)] = [:]
        let fdSize = MemoryLayout<proc_fdinfo>.stride
        let siSize = Int32(MemoryLayout<socket_fdinfo>.size)
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / fdSize + 8)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * fdSize))
            guard got > 0 else { continue }
            var ports = Set<UInt16>(), exposed = false
            for fd in fds.prefix(Int(got) / fdSize) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var si = socket_fdinfo()
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, siSize) == siSize,
                      si.psi.soi_kind == SOCKINFO_TCP else { continue }
                let tcp = si.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
                let ini = tcp.tcpsi_ini
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                guard port > 0 else { continue }
                ports.insert(port)
                if !isLoopback(ini) { exposed = true }
            }
            if !ports.isEmpty { out[pid] = (ports.sorted(), exposed) }
        }
        return out
    }

    private static func isLoopback(_ ini: in_sockinfo) -> Bool {
        if ini.insi_vflag & UInt8(INI_IPV4) != 0 {
            let a = UInt32(bigEndian: ini.insi_laddr.ina_46.i46a_addr4.s_addr)
            return a >> 24 == 127
        }
        var addr = ini.insi_laddr.ina_6
        return withUnsafeBytes(of: &addr) { b in b.prefix(15).allSatisfy { $0 == 0 } && b[15] == 1 }   // ::1
    }

    private static func run(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// "3s", "12m", "2h 5m", "4d"
    public static func formatUptime(_ s: Int) -> String {
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return "\(s / 86400)d \(s % 86400 / 3600)h"
    }
}
