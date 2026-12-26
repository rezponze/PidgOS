import dnssd
import Foundation

struct SRVRecord {
    let priority: UInt16
    let weight: UInt16
    let port: UInt16
    let target: String
}

private final class SRVBox {
    var records: [SRVRecord] = []
    var more = false
    var done = false
}

private let srvCallback: DNSServiceQueryRecordReply = { _, flags, _, errorCode, _, _, _, rdlen, rdata, _, context in
    guard let context else { return }
    let box = Unmanaged<SRVBox>.fromOpaque(context).takeUnretainedValue()
    guard errorCode == DNSServiceErrorType(kDNSServiceErr_NoError), let rdata, rdlen >= 7 else {
        box.done = true
        return
    }
    let p = rdata.assumingMemoryBound(to: UInt8.self)
    let b = Array(UnsafeBufferPointer(start: p, count: Int(rdlen)))
    func u16(_ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
    var labels: [String] = []
    var i = 6
    while i < b.count {
        let len = Int(b[i])
        if len == 0 || i + 1 + len > b.count { break }
        labels.append(String(decoding: b[(i + 1)...(i + len)], as: UTF8.self))
        i += 1 + len
    }
    box.records.append(SRVRecord(priority: u16(0), weight: u16(2), port: u16(4), target: labels.joined(separator: ".")))
    box.more = flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) != 0
    if !box.more { box.done = true }
}

enum SRVResolver {
    /// Blocking SRV lookup; call off the main thread.
    static func resolve(_ name: String, timeout: TimeInterval = 4) -> [SRVRecord] {
        let box = SRVBox()
        var ref: DNSServiceRef?
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let err = DNSServiceQueryRecord(&ref, 0, 0, name, UInt16(kDNSServiceType_SRV), UInt16(kDNSServiceClass_IN), srvCallback, ctx)
        guard err == DNSServiceErrorType(kDNSServiceErr_NoError), let ref else { return [] }
        defer { DNSServiceRefDeallocate(ref) }
        let fd = DNSServiceRefSockFD(ref)
        let deadline = Date().addingTimeInterval(timeout)
        while !box.done {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            if ms <= 0 || poll(&pfd, 1, ms) <= 0 { break }
            if DNSServiceProcessResult(ref) != DNSServiceErrorType(kDNSServiceErr_NoError) { break }
        }
        return withExtendedLifetime(box) {
            box.records.sorted { $0.priority != $1.priority ? $0.priority < $1.priority : $0.weight > $1.weight }
        }
    }
}
