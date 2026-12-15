import Foundation
import Security
import SentinelCore

// Proof of concept: certificate -> temporary AWS credentials -> one upload -> checks that
// everything else is refused. Not part of the app. metrics/README.md shows how to run it.
setvbuf(stdout, nil, _IOLBF, 0)
var opt: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() { if a.hasPrefix("--"), let v = it.next() { opt[String(a.dropFirst(2))] = v } }
func need(_ k: String) -> String { guard let v = opt[k] else { print("missing --\(k)"); exit(2) }; return v }
func fail(_ step: String, _ e: Error) -> Never { print("FAIL  \(step): \(e)"); exit(1) }

// --collect SECONDS: the fleet report from this Mac's real readings, every 5 s, then printed
// with its compressed size. Uploads nothing.
if let secs = opt["collect"].flatMap(Double.init) {
    let c = FleetCollector()
    let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    let end = Date().addingTimeInterval(secs)
    while Date() < end {
        let ps = (try? ProcessSampler.sample()) ?? []
        let usage = ProcessUsage.readAll(ps.map(\.pid))
        c.observe(.init(at: Date(), cpu: ps.reduce(0) { $0 + $1.cpu } / cores, memory: MemoryStatus.read(),
                        gpu: GPUReader.read()?.busy ?? GPUReader.utilization(), battery: PowerReader.read(),
                        thermal: ProcessInfo.processInfo.thermalState.rawValue, chipC: ChipTemperature.read()?.die,
                        processes: ps.map { p in
                            let k = AppIdentity.groupKey(of: p.path)
                            return .init(pid: p.pid, key: k, name: AppIdentity.bundlePath(of: k) != nil ? AppIdentity.appName(of: k) : p.name,
                                         path: p.path, cpu: p.cpu, memory: usage[p.pid]?.footprint ?? UInt64(p.rssKB) * 1024, pageins: usage[p.pid]?.pageins)
                        }))
        c.observe(link: .init(at: Date(), link: "wifi"))
        Thread.sleep(forTimeInterval: 5)
    }
    let dev = FleetReport.Device(model: "probe", chip: "", memoryGB: 0, diskGB: 0, macOS: "", app: "probe", uptimeHours: 0)
    let d = DiskSpace.read()
    let st = d.map { FleetReport.Storage(totalGB: Fleet.gb($0.total), freeGB: Fleet.gb($0.available), growthGBPerDay: nil, daysUntilFull: nil, scan: nil) }
    guard let r = c.draft(device: dev, storage: st, crashes: []) else { print("no report"); exit(1) }
    let e = FleetReport.encoder
    e.outputFormatting = [.sortedKeys, .prettyPrinted]
    print(String(decoding: try e.encode(r), as: UTF8.self))
    let raw = try FleetReport.encoder.encode(r)
    print("json \(raw.count) bytes, gzipped \(try AWSDeviceAuth.gzip(raw).count) bytes")
    exit(0)
}

// --check FILE: every line of a report file (unzipped, one JSON object a line) must read as a
// FleetReport. For metrics/fake-fleet.py's output.
if let f = opt["check"] {
    let text = (try? String(contentsOfFile: f, encoding: .utf8)) ?? ""
    var ok = 0
    for line in text.split(separator: "\n") {
        do { _ = try FleetReport.decoder.decode(FleetReport.self, from: Data(line.utf8)); ok += 1 } catch { print("FAIL  \(error)"); exit(1) }
    }
    print("ok    \(ok) reports read")
    exit(ok > 0 ? 0 : 1)
}

let region = need("region"), bucket = need("bucket"), device = need("device"), issuer = need("issuer")
// --local is the test server on this Mac; anything else goes to AWS itself.
let local = opt["local"].flatMap(Int.init)
let signIn = URL(string: local.map { "http://127.0.0.1:\($0)" } ?? "https://rolesanywhere.\(region).amazonaws.com")!
let store = URL(string: local.map { "http://127.0.0.1:\($0)/\(bucket)" } ?? "https://\(bucket).s3.\(region).amazonaws.com")!

// Never show a keychain prompt: a background upload that needs one has failed.
SecKeychainSetUserInteractionAllowed(false)
var chains: [SecKeychain]?
if let p = opt["keychain"] { var k: SecKeychain?; SecKeychainOpen(p, &k); chains = k.map { [$0] } }

func send(_ r: URLRequest) async throws -> (Int, Data) {
    let (d, resp) = try await URLSession(configuration: .ephemeral).data(for: r)
    return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
}

let id: SecIdentity
do { id = try AWSDeviceAuth.identity(issuer: issuer, device: device, keychains: chains); print("ok    certificate found for \(device)") } catch { fail("certificate", error) }
let creds: AWSDeviceAuth.Credentials
do {
    let r = try AWSDeviceAuth.sessionRequest(endpoint: signIn, region: region, trustAnchor: need("trust-anchor"), profile: need("profile"), role: need("role"), identity: id)
    print("ok    signed with its private key, no prompt")
    let (s, d) = try await send(r)
    guard s == 200 || s == 201 else { throw AWSDeviceAuth.Failure.http(step: "AWS sign-in", status: s, body: String(decoding: d, as: UTF8.self)) }
    creds = try AWSDeviceAuth.credentials(from: d)
    print("ok    temporary credentials, until \(creds.expires.formatted(.iso8601))")
} catch { fail("AWS sign-in", error) }

var bad = 0
@MainActor func attempt(_ what: String, _ method: String, _ path: String, query: String? = nil, body: Data = Data(), allowed: Bool) async {
    var c = URLComponents(url: store, resolvingAgainstBaseURL: false)!
    c.path += "/" + path; c.query = query
    do {
        let (s, d) = try await send(AWSDeviceAuth.s3Request(method: method, url: c.url!, region: region, body: body, credentials: creds))
        // A refusal must be 403: a 404 or 400 would mean the request failed for some other reason.
        let good = allowed ? s == 200 : s == 403
        print("\(good ? "ok   " : "FAIL ") \(what): \(s)\(good ? "" : " " + String(decoding: d.prefix(300), as: UTF8.self))")
        if !good { bad += 1 }
    } catch { print("FAIL  \(what): \(error)"); bad += 1 }
}
let sample = try AWSDeviceAuth.gzip(Data(#"{"v":1,"test":true,"device":"\#(device)"}"#.utf8))
let key = AWSDeviceAuth.objectKey(device: device, at: Date())
let other = AWSDeviceAuth.objectKey(device: "SOMEONE-ELSE", at: Date())
await attempt("upload its own file", "PUT", key, body: sample, allowed: true)
await attempt("upload as another Mac is refused", "PUT", other, body: sample, allowed: false)
await attempt("read its own file back is refused", "GET", key, allowed: false)
await attempt("delete its own file is refused", "DELETE", key, allowed: false)
await attempt("list the bucket is refused", "GET", "", query: "list-type=2", allowed: false)
print(bad == 0 ? "PASS" : "\(bad) check(s) failed")
exit(bad == 0 ? 0 : 1)
