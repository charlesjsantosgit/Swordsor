import AppKit

let args = CommandLine.arguments
setvbuf(stdout, nil, _IOLBF, 0)

if args.contains("--selftest") {
    exit(Harness.selftest())
}
if let i = args.firstIndex(of: "--snapshot") {
    let dir = i + 1 < args.count ? args[i + 1] : "snapshots"
    _ = NSApplication.shared
    Harness.snapshot(dir: dir)
    exit(0)
}
if let i = args.firstIndex(of: "--icon"), i + 1 < args.count {
    _ = NSApplication.shared
    Harness.icon(path: args[i + 1]); exit(0)
}
for mode in ["--update-check", "--update-dryrun", "--update-now"] where args.contains(mode) {
    _ = NSApplication.shared
    let feed = args.firstIndex(of: "--feed").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? Updater.defaultFeed
    Updater.runCommandLine(mode: mode, feed: feed)
}
if let i = args.firstIndex(of: "--export-sounds"), i + 1 < args.count { Audio.exportWavs(to: args[i + 1]); exit(0) }
if args.contains("--version") { print(Updater.currentVersion); exit(0) }
if args.contains("--stun") { Harness.stun() }
if let i = args.firstIndex(of: "--jointest"), i + 2 < args.count {
    Harness.nettest(role: args[i + 1], port: 0, onlineDir: args[i + 2], viaLink: true)
}
if let i = args.firstIndex(of: "--onlinetest"), i + 2 < args.count {
    Harness.nettest(role: args[i + 1], port: 0, onlineDir: args[i + 2])
}
if let i = args.firstIndex(of: "--nettest"), i + 2 < args.count {
    Harness.nettest(role: args[i + 1], port: UInt16(args[i + 2]) ?? 47600)
}

if args.contains("--serve-invite") {      // headless: just hand out the installer
    let s = InviteServer(bundlePath: Bundle.main.bundlePath, hostName: NSFullUserName().split(separator: " ").first.map(String.init) ?? "Someone")
    s.log = { print($0) }
    s.start()
    dispatchMain()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
