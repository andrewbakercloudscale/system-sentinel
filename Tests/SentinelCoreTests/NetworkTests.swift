import XCTest
@testable import SentinelCore

final class NetworkTests: XCTestCase {
    // Real `netstat -anv` lines, trimmed of the trailing columns that are not read.
    let tcp = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options
    tcp4       0    377  192.168.0.90.57004     17.253.111.203.443     ESTABLISHED       402866        21713  131072  131404  softwareupdated:8008   00102 00020000
    tcp4       0      0  127.0.0.1.57039        127.0.0.1.17777        SYN_SENT               0            0  131072  131072             curl:1200   00104 00000008
    tcp4       0      0  172.20.10.2.64745      17.253.111.203.80      CLOSE_WAIT          4512          248  131072  131412           trustd:406    00122 00020000
    tcp4       0      0  192.168.0.90.60000     142.251.155.119.443    ESTABLISHED         9000         4000  131072  131404  Google Chrome He:8224   00102 00020000
    tcp4       0      0  *.22                   *.*                    LISTEN                 0            0  131072  131072           launchd:1      00102 00020000
    """
    let udp = """
    Proto Recv-Q Send-Q  Local Address          Foreign Address        rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options
    udp4       0      0  192.168.0.90.49592     142.251.155.119.443     17196         6588 1048576   29040 Google Chrome He:8224   00102 00000000
    """

    func testParsesNetstat() {
        let c = NetParse.netstat(tcp)
        XCTAssertEqual(c.count, 4, "LISTEN lines are left out")
        XCTAssertEqual(c[0].remoteHost, "17.253.111.203")
        XCTAssertEqual(c[0].remotePort, 443)
        XCTAssertEqual(c[0].rx, 402866)
        XCTAssertEqual(c[0].tx, 21713)
        XCTAssertEqual(c[0].pid, 8008)
        XCTAssertEqual(c[0].process, "softwareupdated")
        XCTAssertTrue(c[1].isLocal)
        XCTAssertFalse(c[2].isOpen, "CLOSE_WAIT is finished")
        XCTAssertEqual(c[3].process, "Google Chrome He", "names with spaces")
        XCTAssertEqual(c[3].pid, 8224)
        let u = NetParse.netstat(udp)
        XCTAssertEqual(u.first?.proto, .udp)
        XCTAssertEqual(u.first?.rx, 17196)
        XCTAssertEqual(u.first?.pid, 8224)
    }

    func testParsesNettopInItsColumnOrder() {
        let t = NetParse.nettop("""
        ,packets_in,bytes_in,packets_out,bytes_out,
        launchd.1,0,0,0,0,
        apsd.364,2278,3244954,4038,4394383,
        Google Chrome H.8224,10,5000,4,600,
        """)
        XCTAssertEqual(t[364]?.bytesIn, 3244954)
        XCTAssertEqual(t[364]?.bytesOut, 4394383)
        XCTAssertEqual(t[364]?.packetsIn, 2278)
        XCTAssertEqual(t[8224]?.name, "Google Chrome H")
        XCTAssertEqual(t[8224]?.packetsOut, 4)
    }

    func testDNSServers() {
        XCTAssertEqual(NetParse.dnsServers("""
        resolver #1
          nameserver[0] : 100.64.0.1
          nameserver[1] : 100.64.0.2
        resolver #2
          nameserver[0] : 1.1.1.1
          nameserver[1] : 100.64.0.1
        """), ["100.64.0.1", "100.64.0.2", "1.1.1.1"])
    }

    private func conn(_ local: String, _ host: String, _ port: Int = 443, _ state: String = "ESTABLISHED",
                      rx: UInt64 = 0, tx: UInt64 = 0, pid: Int32 = 10, name: String = "app") -> NetConn {
        NetConn(proto: .tcp, local: local, remoteHost: host, remotePort: port, state: state, rx: rx, tx: tx, pid: pid, process: name)
    }

    func testShortTLSSessionsAreCaught() {
        let t = ConnectionTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        t.update([], at: t0)
        // Opens and is gone 3 s later with 2 KB received: a failed handshake.
        t.update([conn("a.1", "9.9.9.9", rx: 2000, tx: 517)], at: t0.addingTimeInterval(3))
        t.update([], at: t0.addingTimeInterval(6))
        // Opened and closed between two samples: first seen already in TIME_WAIT.
        t.update([conn("a.2", "9.9.9.9", 443, "TIME_WAIT", rx: 1500, tx: 517)], at: t0.addingTimeInterval(9))
        // A healthy one: lives long and receives plenty.
        t.update([conn("a.3", "8.8.8.8", rx: 500_000)], at: t0.addingTimeInterval(12))
        t.update([conn("a.3", "8.8.8.8", rx: 900_000)], at: t0.addingTimeInterval(60))
        t.update([], at: t0.addingTimeInterval(63))
        // A reachability probe: connects and closes, sends nothing. Not a handshake.
        t.update([conn("a.5", "1.1.1.1", 443, "TIME_WAIT")], at: t0.addingTimeInterval(64))
        // Plain HTTP that drops is not TLS.
        t.update([conn("a.4", "7.7.7.7", 80, rx: 10)], at: t0.addingTimeInterval(66))
        t.update([], at: t0.addingTimeInterval(69))
        let short = t.events.filter { $0.kind == .shortTLS }
        XCTAssertEqual(short.map(\.host), ["9.9.9.9", "9.9.9.9"])
        let grouped = ConnectionProblem.group(t.events, since: t0)
        XCTAssertEqual(grouped.first?.count, 2)
        XCTAssertEqual(grouped.first?.host, "9.9.9.9")
    }

    func testUnansweredConnects() {
        let t = ConnectionTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        t.update([conn("b.1", "10.0.0.5", 8443, "SYN_SENT")], at: t0)
        t.update([conn("b.1", "10.0.0.5", 8443, "SYN_SENT")], at: t0.addingTimeInterval(3))
        XCTAssertTrue(t.events.isEmpty, "not yet: under 5 s")
        t.update([conn("b.1", "10.0.0.5", 8443, "SYN_SENT")], at: t0.addingTimeInterval(6))
        t.update([conn("b.1", "10.0.0.5", 8443, "SYN_SENT")], at: t0.addingTimeInterval(9))
        XCTAssertEqual(t.events.map(\.kind), [.noAnswer], "reported once")
    }

    func testFlowsCountOnlyNewBytes() {
        let t = ConnectionTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_020)
        t.update([conn("c.1", "5.5.5.5", rx: 1000, tx: 100)], at: t0)
        t.update([conn("c.1", "5.5.5.5", rx: 4000, tx: 300)], at: t0.addingTimeInterval(3))
        t.update([conn("c.1", "5.5.5.5", rx: 4000, tx: 300), conn("c.2", "5.5.5.5", rx: 500, tx: 0)], at: t0.addingTimeInterval(6))
        let f = t.flows(since: t0.addingTimeInterval(-60))
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(f.first?.rx, 4500)
        XCTAssertEqual(f.first?.tx, 300)
        XCTAssertEqual(t.open.count, 2)
    }

    func testThroughput() {
        var tp = Throughput(keep: 60)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        tp.record(rx: 1_000, tx: 1_000, at: t0)
        XCTAssertNil(tp.latest, "needs two readings")
        tp.record(rx: 31_000, tx: 4_000, at: t0.addingTimeInterval(3))
        XCTAssertEqual(tp.latest?.down, 10_000)
        XCTAssertEqual(tp.latest?.up, 1_000)
        tp.record(rx: 10, tx: 10, at: t0.addingTimeInterval(6))
        XCTAssertEqual(tp.points.count, 1, "a counter reset gives no reading")
        tp.record(rx: 3_010, tx: 10, at: t0.addingTimeInterval(100))
        XCTAssertEqual(tp.points.count, 1, "old readings drop out")
    }

    func testInterfaceCountersRead() {
        let c = InterfaceCounters.read()
        XCTAssertNotNil(c["lo0"], "loopback is always there")
    }

    func testWiFiQuality() {
        XCTAssertEqual(WiFiInfo(rssi: -50, noise: -95, txRate: 800).quality, .excellent)
        XCTAssertEqual(WiFiInfo(rssi: -65, noise: -92, txRate: 400).quality, .good)
        XCTAssertEqual(WiFiInfo(rssi: -72, noise: -90, txRate: 100).quality, .fair)
        XCTAssertEqual(WiFiInfo(rssi: -80, noise: -90, txRate: 20).quality, .poor)
        XCTAssertEqual(WiFiInfo(rssi: -60, noise: -70, txRate: 100).quality, .poor, "strong signal, but drowned in noise")
    }

    func testLinkKind() {
        XCTAssertEqual(NetworkLink().kind, "Offline")
        XCTAssertEqual(NetworkLink(interface: "en0", gateway: "172.20.10.1").kind, "Personal Hotspot")
        XCTAssertEqual(NetworkLink(interface: "en0", wifi: WiFiInfo(rssi: -50, noise: -90, txRate: 300)).kind, "Wi-Fi")
        XCTAssertEqual(NetworkLink(interface: "en5").kind, "Ethernet")
        XCTAssertEqual(NetworkLink.vpn(processNames: ["Finder", "ZscalerTunnel"]), "Zscaler")
        XCTAssertNil(NetworkLink.vpn(processNames: ["Finder"]))
        XCTAssertEqual(NetworkLink.vpn(processNames: ["Finder", "FortiTray"]), "FortiClient", "found by part of its name")
        XCTAssertEqual(NetworkLink.vpn(processNames: ["nesessionmanager", "ZscalerTunnel"]), "Zscaler", "the named client, not the generic service")
    }

    func testInsights() {
        let now = Date()
        let wifi = NetworkLink(interface: "en0", gateway: "192.168.0.1", wifi: WiFiInfo(rssi: -82, noise: -90, txRate: 24, channel: 6, band: 2.4))
        let problem = ConnectionProblem(kind: .shortTLS, process: "Slack", pids: [42], host: "slack.com", port: 443, count: 40, last: now)
        let apps = [NetworkAnalysis.AppRow(key: "bzserv", name: "Backblaze", pids: [7], down: 0, up: 2_000_000,
                                           totalIn: 1 << 20, totalOut: 5 << 30, connections: 4, hourIn: 1 << 20, hourOut: 1 << 30)]
        let health = LinkHealth(routerMs: 80, routerLoss: 10, internetMs: 120, internetLoss: 10, dnsMs: 40, at: now)
        let ids = NetworkAnalysis.insights(link: wifi, health: health, problems: [problem], apps: apps, at: now).map(\.id)
        XCTAssertTrue(ids.contains("net-wifi-weak"))
        XCTAssertTrue(ids.contains("net-wifi-24"))
        XCTAssertTrue(ids.contains("net-wifi-rate"))
        XCTAssertTrue(ids.contains("net-router"), "a bad router link is blamed on the room, not the internet")
        XCTAssertFalse(ids.contains("net-internet"))
        XCTAssertTrue(ids.contains("net-tls-Slack"))
        XCTAssertTrue(ids.contains("net-uploading"))
        XCTAssertTrue(ids.contains("net-bigsender"))

        // Zscaler, Netskope and other tunnels carry everyone's traffic: never the sender, uploader or connection hog.
        for name in ["Zscaler", "ZscalerTunnel", "Netskope Client", "stAgentSvc", "Cloudflare WARP", "GlobalProtect"] {
            let t = [NetworkAnalysis.AppRow(key: name, name: name, pids: [8], down: 0, up: 9_000_000,
                                            totalIn: 5 << 30, totalOut: 5 << 30, connections: 900, hourIn: 2 << 30, hourOut: 2 << 30)]
            let tid = NetworkAnalysis.insights(link: wifi, health: nil, problems: [], apps: t, at: now).map(\.id)
            XCTAssertFalse(tid.contains { ["net-uploading", "net-bigsender", "net-manyconns"].contains($0) }, name)
        }
        XCTAssertFalse(NetworkAnalysis.isTunnel("Google Chrome"))
        // Sent long ago, not in the last hour: not reported.
        let old = [NetworkAnalysis.AppRow(key: "x", name: "Backup", pids: [3], down: 0, up: 0, totalIn: 0, totalOut: 9 << 30, connections: 1)]
        XCTAssertFalse(NetworkAnalysis.insights(link: wifi, health: nil, problems: [], apps: old, at: now).map(\.id).contains("net-bigsender"))

        // Failures against several hosts by one app make one insight that names them.
        let many = ["1.1.1.1", "8.8.8.8", "9.9.9.9"].map {
            ConnectionProblem(kind: .shortTLS, process: "burst", pids: [9], host: $0, port: 443, count: 9, last: now)
        }
        let tls = NetworkAnalysis.insights(link: NetworkLink(interface: "en5"), health: nil, problems: many, apps: [], at: now)
        XCTAssertEqual(tls.map(\.id), ["net-tls-burst"])
        XCTAssertTrue(tls[0].title.hasSuffix("3 hosts"))
        XCTAssertTrue(tls[0].detail.contains("27 secure connections"))

        // A healthy router but slow internet behind a VPN points at the VPN.
        let vpn = NetworkLink(interface: "en0", gateway: "192.168.0.1", vpn: "Zscaler")
        let slow = LinkHealth(routerMs: 3, routerLoss: 0, internetMs: 220, internetLoss: 0, dnsMs: 20, at: now)
        let i = NetworkAnalysis.insights(link: vpn, health: slow, problems: [], apps: [], at: now)
        XCTAssertEqual(i.map(\.id), ["net-internet"])
        XCTAssertTrue(i[0].detail.contains("Zscaler"))

        XCTAssertEqual(NetworkAnalysis.insights(link: NetworkLink(), health: nil, problems: [], apps: [], at: now).map(\.id), ["net-offline"])
    }

    func testPathMTU() {
        // A VPN that lets 1400-byte packets through, payload 1372.
        var tries = 0
        let p = PathMTU.find(interfaceMTU: 1500) { tries += 1; return $0 <= 1372 }
        XCTAssertEqual(p, 1400)
        XCTAssertLessThanOrEqual(tries, 9, "a binary search, not a scan")
        XCTAssertEqual(PathMTU.find(interfaceMTU: 1500) { _ in true }, 1500)
        XCTAssertNil(PathMTU.find(interfaceMTU: 1500) { _ in false })

        let now = Date()
        let h = LinkHealth(routerMs: 2, routerLoss: 0, internetMs: 20, internetLoss: 0, dnsMs: 20, pathMTU: 1380, interfaceMTU: 1500, at: now)
        XCTAssertTrue(h.fragments)
        let i = NetworkAnalysis.insights(link: NetworkLink(interface: "en0", vpn: "Zscaler"), health: h, problems: [], apps: [], at: now)
        XCTAssertEqual(i.map(\.id), ["net-mtu"])
        XCTAssertEqual(i[0].tone, .warning, "under 1400 hurts")
        XCTAssertTrue(i[0].detail.contains("Zscaler"))
        let fine = LinkHealth(pathMTU: 1500, interfaceMTU: 1500, at: now)
        XCTAssertFalse(fine.fragments)
        // Security agents have other apps' inspected traffic counted under them: never a top sender.
        let falcon = NetworkAnalysis.AppRow(key: "/Library/SystemExtensions/X/com.crowdstrike.falcon.Agent.systemextension", name: "Falcon Sensor",
                                            pids: [627], down: 0, up: 0, totalIn: 0, totalOut: 0, connections: 3, hourIn: 159 << 20, hourOut: 13 << 30)
        XCTAssertTrue(falcon.carriesOthers)
        // 1492 (PPPoE) is normal: no finding, and the packets insight stays healthy.
        let pppoe = LinkHealth(routerMs: 2, routerLoss: 0, internetMs: 20, internetLoss: 0, dnsMs: 20, pathMTU: 1492, interfaceMTU: 1500, at: now)
        XCTAssertFalse(pppoe.fragments)
        XCTAssertTrue(NetworkAnalysis.insights(link: NetworkLink(interface: "en0"), health: pppoe, problems: [], apps: [], at: now).isEmpty)
        var withPackets = pppoe
        withPackets.packets = PacketHealth(resentPercent: 0.1)
        let x = NetworkAnalysis.packetInsight(link: NetworkLink(interface: "en0"), health: withPackets, packets: withPackets.packets!)
        XCTAssertNotEqual(x.tone, .warning)
        XCTAssertFalse(x.title.contains("not healthy"))
    }

    func testPacketHealth() {
        let now = Date()
        let ztn = NetworkLink(interface: "en0", gateway: "192.168.0.1", vpn: "Zscaler")
        // Zscaler's 1300-byte tunnel over a 1500 path: fits.
        let fits = PacketHealth.TunnelPath(name: "Zscaler", interface: "utun4", mtu: 1300, edge: "136.226.217.240", underlayMTU: 1500)
        XCTAssertEqual(fits.fits, true)
        XCTAssertEqual(fits.fittingMTU, 1420)
        var h = LinkHealth(routerMs: 3, routerLoss: 0, internetMs: 30, internetLoss: 0, dnsMs: 20, interfaceMTU: 1500, icmpBlocked: true,
                           packets: PacketHealth(resentPercent: 0.3, tunnel: fits), at: now)
        var i = NetworkAnalysis.packetInsight(link: ztn, health: h, packets: h.packets!)
        XCTAssertEqual(i.tone, .good)
        XCTAssertTrue(i.title.hasPrefix("Packets healthy"), i.title)
        XCTAssertTrue(i.title.contains("no fragmentation"))
        XCTAssertTrue(NetworkAnalysis.insights(link: ztn, health: h, problems: [], apps: [], at: now).map(\.id).contains("net-packets"))

        // A 1500 tunnel over a 1492 PPPoE line does not: say the size and the command.
        let big = PacketHealth.TunnelPath(name: "Zscaler", interface: "utun4", mtu: 1500, underlayMTU: 1492)
        h.packets = PacketHealth(resentPercent: 3.5, tunnel: big)
        i = NetworkAnalysis.packetInsight(link: ztn, health: h, packets: h.packets!)
        XCTAssertEqual(i.tone, .warning)
        XCTAssertTrue(i.title.hasPrefix("Packets not healthy"))
        XCTAssertTrue(i.title.contains("3.5% of data resent"))
        XCTAssertTrue(i.steps.contains { $0.contains("1412") }, "1492 less 80 for the wrapping")
        XCTAssertEqual(i.fixes, [.copy(text: "sudo ifconfig utun4 mtu 1412", label: "Copy tunnel MTU command")])

        // No tunnel, path smaller than the interface: set the Mac's MTU, clamp MSS.
        let plain = NetworkLink(interface: "en0")
        let small = LinkHealth(internetMs: 20, internetLoss: 2, pathMTU: 1452, interfaceMTU: 1500, packets: PacketHealth(fragmentsLost: 4), at: now)
        i = NetworkAnalysis.packetInsight(link: plain, health: small, packets: small.packets!)
        XCTAssertTrue(i.title.contains("2% packet loss"))
        XCTAssertTrue(i.title.contains("packets over 1452 bytes get split"))
        XCTAssertTrue(i.title.contains("4 packet pieces lost"))
        XCTAssertTrue(i.steps.contains { $0.contains("networksetup -setMTU en0 1452") })
        XCTAssertTrue(i.steps.contains { $0.contains("1412") }, "MSS is MTU less 40")

        // Nothing measurable: not called healthy.
        let blind = LinkHealth(internetLoss: 0, icmpBlocked: true, packets: PacketHealth(), at: now)
        i = NetworkAnalysis.packetInsight(link: ztn, health: blind, packets: blind.packets!)
        XCTAssertEqual(i.tone, .info)
        XCTAssertTrue(i.title.contains("not measured"))
    }

    func testPacketCounters() {
        let ip = """
        ip:
        \t451 fragments received
        \t\t3 dropped (dup or out of space)
        \t\t2 dropped after timeout
        \t\t224 reassembled ok
        \t247 output datagrams fragmented
        \t497 fragments created
        """
        let c = PacketHealth.fragmentCounters(ip)
        XCTAssertEqual(c.made, 247)
        XCTAssertEqual(c.lost, 5)
        // netstat's singular form for 0 or 1.
        XCTAssertEqual(PacketHealth.fragmentCounters("\t1 output datagram fragmented\n").made, 1)

        let f = NetWatch.Fragments.parse(ip + "\n\t30 datagrams that can't be fragmented\n")
        XCTAssertEqual(f, NetWatch.Fragments(received: 451, lost: 5, made: 247, tooBig: 30))
        XCTAssertEqual(NetWatch.Fragments.parse("\t1 fragment received\n\t0 output datagram fragmented\n\t1 datagram that can't be fragmented\n"),
                       NetWatch.Fragments(received: 1, lost: 0, made: 0, tooBig: 1))
        var w = NetWatch.Watch()
        w.add([], at: Date(), fragments: f)
        w.add([], at: Date(), fragments: NetWatch.Fragments(received: 461, lost: 6, made: 247, tooBig: 32))
        XCTAssertEqual(w.totals.fragments, NetWatch.Fragments(received: 10, lost: 1, made: 0, tooBig: 2))

        let t = NetParse.nettop(",bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,\napsd.364,242943,652523,1248,0,9444,\n")
        XCTAssertEqual(t[364]?.resent, 9444)
        let a = [Int32(1): AppTraffic(pid: 1, name: "a", bytesOut: 1000, resent: 10)]
        let b = [Int32(1): AppTraffic(pid: 1, name: "a", bytesOut: 101_000, resent: 2010), 2: AppTraffic(pid: 2, name: "new", bytesOut: 5000)]
        let r = PacketHealth.resent(from: a, to: b)
        XCTAssertEqual(r.sent, 100_000, "a process not in the first reading is skipped")
        XCTAssertEqual(r.resent, 2000)
    }

    func testZeroTrust() {
        XCTAssertEqual(NetworkLink.vpn(processNames: ["tailscaled", "ZscalerTunnel"]), "Zscaler", "the zero trust client wins")
        XCTAssertTrue(NetworkLink(interface: "en0", vpn: "Zscaler").zeroTrust)
        XCTAssertFalse(NetworkLink(interface: "en0", vpn: "Tailscale").zeroTrust)
        XCTAssertFalse(NetworkLink(interface: "en0").zeroTrust)

        let now = Date()
        let ztn = NetworkLink(interface: "en0", gateway: "192.168.0.1", vpn: "Zscaler")
        let tcp = LinkHealth(routerMs: 4, routerLoss: 0, internetMs: 30, internetLoss: 0, dnsMs: 20, icmpBlocked: true, at: now)
        let i = NetworkAnalysis.insights(link: ztn, health: tcp, problems: [], apps: [], at: now)
        XCTAssertEqual(i.map(\.id), ["net-ztn"], "pings blocked but TCP fine is not an outage")
        XCTAssertEqual(i[0].tone, .info)
        XCTAssertTrue(i[0].title.contains("Zscaler"))

        let down = LinkHealth(routerMs: 4, routerLoss: 0, internetLoss: 100, at: now)
        let d = NetworkAnalysis.insights(link: ztn, health: down, problems: [], apps: [], at: now)
        XCTAssertEqual(d.first?.id, "net-down")
        XCTAssertTrue(d.first?.detail.contains("Zscaler is connected") ?? false)
        // The outage is one finding: no "100% packet loss" or "lookups failing" beside it.
        var off = LinkHealth(routerMs: 4, routerLoss: 0, internetLoss: 100, dnsOK: false, at: now)
        off.packets = PacketHealth()
        let o = NetworkAnalysis.insights(link: ztn, health: off, problems: [], apps: [], at: now).map(\.id)
        XCTAssertTrue(o.contains("net-down"))
        XCTAssertFalse(o.contains("net-packets") || o.contains("net-dns"), "\(o)")
    }

    func testTCPPing() throws {
        // A listening socket on loopback answers the handshake without accept().
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) == 0 && Darwin.listen(fd, 8) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        try XCTSkipUnless(bound, "no loopback socket")
        let port = UInt16(bigEndian: addr.sin_port)
        let r = TCPPing.ping("127.0.0.1", port: port, count: 3, interval: 0)
        XCTAssertEqual(r.loss, 0)
        XCTAssertLessThan(r.avg ?? 999, 100)
        close(fd)
        XCTAssertNil(TCPPing.handshake("127.0.0.1", port: port, timeout: 1), "refused once nothing listens")
        XCTAssertNil(TCPPing.handshake("not-an-ip"))
    }

    func testNettopSocketsReplaceNetstat() {
        let out = [
            ",state,bytes_in,bytes_out,",
            "launchd.1,,0,0,",
            "tcp4 127.0.0.1:8021<->*:*,Listen,,,",
            "sshd.88,,0,0,",
            "tcp6 *.22<->*.*,Listen,,,",
            "Google Chrome H.1065,,330030848,1767522,",
            "tcp4 10.71.0.180:49601<->104.26.14.47:443,Established,2731,3715,",
            "tcp6 2a00::1.50000<->2a00::2.80,SynReceived,0,0,",
            "udp4 *:*<->*:*,,,,",
            "udp4 10.0.0.2:5000<->8.8.8.8:53,,100,50,",
        ].joined(separator: "\n")
        let all = NetParse.nettopSockets(out)
        let conns = NetParse.nettopConnections(out)
        XCTAssertEqual(conns.count, 3)
        XCTAssertEqual(conns[0], NetConn(proto: .tcp, local: "10.71.0.180:49601", remoteHost: "104.26.14.47", remotePort: 443,
                                         state: "ESTABLISHED", rx: 2731, tx: 3715, pid: 1065, process: "Google Chrome H"))
        XCTAssertEqual(conns[1].state, "SYN_RCVD")
        XCTAssertEqual(conns[1].remoteHost, "2a00::2")
        XCTAssertEqual(conns[1].remotePort, 80)
        XCTAssertTrue(conns[1].isOpen)
        XCTAssertEqual(conns[2].proto, .udp)
        XCTAssertEqual(conns[2].rx, 100)
        let l = CheckParse.listeners(all)
        XCTAssertEqual(l.map(\.port), [8021, 22])
        XCTAssertEqual(l.map(\.exposed), [false, true])
        XCTAssertEqual(l.map(\.process), ["launchd", "sshd"])
        XCTAssertEqual(NetParse.netstatState("FinWait2"), "FIN_WAIT_2")
        XCTAssertEqual(NetParse.netstatState("CloseWait"), "CLOSE_WAIT")
        XCTAssertEqual(NetParse.netstatState("TimeWait"), "TIME_WAIT")
    }
}
