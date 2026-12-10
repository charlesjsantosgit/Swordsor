// Networking, wire-compatible with the Mac app (Net.swift, Online.swift, Combo.swift).
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace Swordsor;

/// Everything game-related runs on one thread. Network threads post here; the frame loop drains it.
public static class MainQueue
{
    static readonly ConcurrentQueue<Action> q = new();
    static readonly List<(double at, Action a)> timers = new();
    static readonly Stopwatch clock = Stopwatch.StartNew();
    public static double Now => clock.Elapsed.TotalSeconds;
    public static void Post(Action a) => q.Enqueue(a);
    public static void After(double seconds, Action a) { lock (timers) timers.Add((Now + seconds, a)); }
    public static void Drain()
    {
        while (q.TryDequeue(out var a)) Run(a);
        List<Action> due = null;
        lock (timers)
        {
            var now = Now;
            for (int i = timers.Count - 1; i >= 0; i--)
                if (timers[i].at <= now) { (due ??= new()).Add(timers[i].a); timers.RemoveAt(i); }
        }
        if (due != null) for (int i = due.Count - 1; i >= 0; i--) Run(due[i]);
    }
    static void Run(Action a) { try { a(); } catch (Exception e) { OnError?.Invoke(e); } }
    public static Action<Exception> OnError;
}

public static class NetUtil
{
    /// IPv4 addresses of interfaces that are up (Wi-Fi/Ethernet first, no loopback).
    public static List<string> LocalIPs()
    {
        var list = new List<(int rank, string ip)>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                var name = (ni.Name + " " + ni.Description).ToLowerInvariant();
                // host-side virtual switches (WSL, Hyper-V vEthernet, VMware) rank last but still count: inside a VM they're the only NIC
                var virt = name.Contains("virtual") || name.Contains("vmware") || name.Contains("hyper-v") || name.Contains("vethernet") || name.Contains("wsl");
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    var s = ua.Address.ToString();
                    if (s.StartsWith("169.254.") || s.StartsWith("127.")) continue;
                    int rank = virt ? 3 : ni.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 ? 0 : ni.NetworkInterfaceType == NetworkInterfaceType.Ethernet ? 1 : 2;
                    list.Add((rank, s));
                }
            }
        }
        catch { }
        return list.OrderBy(x => x.rank).Select(x => x.ip).Distinct().ToList();
    }

    /// Directed broadcast addresses for every up IPv4 interface (plus 255.255.255.255).
    public static List<IPAddress> Broadcasts()
    {
        var res = new List<IPAddress> { IPAddress.Broadcast };
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork || ua.IPv4Mask == null) continue;
                    var a = ua.Address.GetAddressBytes(); var m = ua.IPv4Mask.GetAddressBytes();
                    var b = new byte[4]; for (int i = 0; i < 4; i++) b[i] = (byte)(a[i] | ~m[i]);
                    var ip = new IPAddress(b);
                    if (!res.Contains(ip) && b[0] != 169) res.Add(ip);
                }
            }
        }
        catch { }
        return res;
    }
}

/// Nearby play. The Mac finds Macs with Bonjour; to find Macs (and PCs) from Windows we broadcast a "knock"
/// to UDP 47474. A Mac's listener adopts any sender that says something valid and answers it, so the knock is
/// all it takes. Same protocol as Net.swift: one JSON Msg per datagram.
public sealed class LanLink : ILink
{
    public const int DefaultPort = 47474;
    public Action<Msg> OnMessage { get; set; }
    public Action<string> Log;
    public readonly string MyId;
    Socket sock;
    public int ListenPort { get; private set; }
    IPEndPoint active;
    double lastHeard = -100;
    readonly Dictionary<string, (IPEndPoint ep, double seen)> candidates = new();
    readonly List<IPEndPoint> manual = new();
    public int Sent, Received;
    volatile bool closed;
    readonly bool broadcast;

    public bool Connected => active != null && MainQueue.Now - lastHeard < 3;
    public string PeerEndpoint => active?.ToString() ?? "-";

    public LanLink(string id, int port = DefaultPort, bool broadcast = true)
    {
        MyId = id; this.broadcast = broadcast;
        sock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        sock.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        sock.EnableBroadcast = true;
        try { if (OperatingSystem.IsWindows()) sock.IOControl(-1744830452 /* SIO_UDP_CONNRESET */, new byte[] { 0 }, null); } catch { }
        try { sock.Bind(new IPEndPoint(IPAddress.Any, port)); }
        catch { sock.Bind(new IPEndPoint(IPAddress.Any, 0)); }
        ListenPort = ((IPEndPoint)sock.LocalEndPoint).Port;
        MainQueue.Post(() => Log?.Invoke($"listening on udp/{ListenPort}"));
        new Thread(ReceiveLoop) { IsBackground = true, Name = "lan-rx" }.Start();
        new Thread(KnockLoop) { IsBackground = true, Name = "lan-knock" }.Start();
    }

    public void Connect(string host, int port = DefaultPort)
    {
        try
        {
            var ip = IPAddress.TryParse(host, out var a) ? a : Dns.GetHostAddresses(host).First(x => x.AddressFamily == AddressFamily.InterNetwork);
            var ep = new IPEndPoint(ip, port);
            lock (manual) if (!manual.Contains(ep)) manual.Add(ep);
            Log?.Invoke($"manual connect to {ep}");
            Knock(ep);
        }
        catch (Exception e) { Log?.Invoke($"can't resolve {host}: {e.Message}"); }
    }

    void Knock(IPEndPoint ep) => Raw(ep, new Msg { fx = new FxEvent { kind = FxKind.hello, owner = MyId, text = "knock" } });

    void KnockLoop()
    {
        while (!closed)
        {
            if (!Connected)
            {
                if (broadcast) foreach (var b in NetUtil.Broadcasts()) Knock(new IPEndPoint(b, DefaultPort));
                lock (manual) foreach (var ep in manual) Knock(ep);
            }
            Thread.Sleep(2000);
        }
    }

    void ReceiveLoop()
    {
        var buf = new byte[65536];
        while (!closed)
        {
            EndPoint from = new IPEndPoint(IPAddress.Any, 0);
            int n;
            try { n = sock.ReceiveFrom(buf, ref from); }
            catch (ObjectDisposedException) { return; }
            catch (SocketException) { if (closed) return; continue; }
            if (n <= 0) continue;
            var m = Wire.Decode(buf.AsSpan(0, n));
            if (m == null) continue;
            var ep = (IPEndPoint)from;
            MainQueue.Post(() => Handle(m, ep));
        }
    }

    bool IsSelf(IPEndPoint ep) => ep.Port == ListenPort && (IPAddress.IsLoopback(ep.Address) ? false : NetUtil.LocalIPs().Contains(ep.Address.ToString()));

    void Handle(Msg m, IPEndPoint ep)
    {
        if (m.fx?.kind == FxKind.hello && m.fx.owner == MyId) return;           // my own broadcast echo
        if (m.hello?.id == MyId) return;
        Received++;
        var now = MainQueue.Now;
        if (active == null || !active.Equals(ep))
        {
            if (active == null || !(now - lastHeard < 0.5))
            {
                active = ep;
                lastHeard = now;
                Log?.Invoke($"peer link up via {ep}");
                // say hi straight away so a Mac that only heard our broadcast adopts this socket
                Knock(ep);
            }
        }
        if (active.Equals(ep))
        {
            lastHeard = now;
            if (!(m.fx?.kind == FxKind.hello && m.fx.text == "knock")) OnMessage?.Invoke(m);
        }
    }

    public void Send(Msg m)
    {
        var a = active;
        if (a == null) return;
        Raw(a, m);
    }

    void Raw(IPEndPoint ep, Msg m)
    {
        if (closed) return;
        try { sock.SendTo(Wire.Encode(m), ep); Sent++; } catch { }
    }

    public void Close()
    {
        if (active != null) Raw(active, new Msg { bye = true });
        closed = true;
        try { sock.Close(); } catch { }
    }
}

/// The game talks to ONE link; this rides on whichever path works (internet link wins when connected).
public sealed class ComboLink : ILink
{
    public Action<Msg> OnMessage { get; set; }
    public Action<string> Log = _ => { };
    public readonly ILink Lan;
    ILink online;
    string lastActive;
    public ComboLink(ILink lan)
    {
        Lan = lan;
        if (lan != null) lan.OnMessage = m => Deliver(m, "nearby");
    }
    public ILink Online
    {
        get => online;
        set { online = value; if (online != null) online.OnMessage = m => Deliver(m, "internet"); lastActive = null; }
    }
    public string Active => online?.Connected == true ? "internet" : Lan?.Connected == true ? "nearby" : null;
    public bool Connected => Active != null;
    public void Send(Msg m)
    {
        switch (Active)
        {
            case "internet": online.Send(m); break;
            case "nearby": Lan.Send(m); break;
            default: Lan?.Send(m); online?.Send(m); break;
        }
    }
    void Deliver(Msg m, string path)
    {
        var a = Active;
        if (a != lastActive && a != null) { Log($"talking over the {a} link"); lastActive = a; }
        if (a == null || a == path) OnMessage?.Invoke(m);
    }
}

public enum OnlineError { None, Socket, NoInternet, BadCode, OwnCode }

public static class OnlineErrors
{
    public static string Describe(OnlineError e) => e switch
    {
        OnlineError.Socket => "Couldn't open a network socket.",
        OnlineError.NoInternet => "Couldn't reach the internet to find your address. Are you online?",
        OnlineError.BadCode => "That code doesn't look right. It should be 18 letters/numbers like 4F7K2M-9QXA0D-PZ3H8R. Check for a typo.",
        OnlineError.OwnCode => "That's YOUR code. Paste your friend's code instead.",
        _ => "",
    };
}

/// Internet play with no server: STUN tells us our public address, codes carry it, both sides punch. (Online.swift)
public sealed class OnlineLink : ILink
{
    public Action<Msg> OnMessage { get; set; }
    public Action<string> OnConnectedVia;
    public Action<string> Log;
    public static (string host, int port)[] StunServers = { ("stun.l.google.com", 19302), ("stun.cloudflare.com", 3478), ("stun1.l.google.com", 19302) };

    public int LocalPort { get; private set; }
    public string PublicIP { get; private set; }
    public int PublicPort { get; private set; }
    public string LanIP { get; private set; }
    public string MyCode { get; private set; }
    public string NatWarning { get; private set; }
    public string Via { get; private set; } = "";
    public bool UseLANCandidate = true;
    public bool PeerSharesRouter { get; private set; }
    public int Sent, Received;

    Socket sock;
    readonly Dictionary<string, (string ip, int port)> mapped = new();
    readonly Dictionary<string, IPEndPoint> stunTx = new();
    List<IPEndPoint> stunAddrs = new();
    string peerCode;
    List<IPEndPoint> candidates = new();
    IPEndPoint peer;
    bool heardGameFromPeer, punching, closed;
    double punchStarted, lastHeard = -100;

    public bool Connected => peer != null && MainQueue.Now - lastHeard < 3;
    public bool Punching => punching;
    public string PeerDescription => peer?.ToString() ?? "-";
    public bool GaveUp => peer == null && !punching && peerCode != null;

    public void Start(string lanIP, Action<string, OnlineError> completion)
    {
        LanIP = lanIP;
        try
        {
            sock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            try { if (OperatingSystem.IsWindows()) sock.IOControl(-1744830452, new byte[] { 0 }, null); } catch { }
            sock.Bind(new IPEndPoint(IPAddress.Any, 0));
            LocalPort = ((IPEndPoint)sock.LocalEndPoint).Port;
        }
        catch { completion(null, OnlineError.Socket); return; }
        Log?.Invoke($"online socket on udp/{LocalPort}");
        new Thread(ReceiveLoop) { IsBackground = true, Name = "online-rx" }.Start();
        Task.Run(() =>
        {
            var addrs = new List<IPEndPoint>();
            foreach (var (h, p) in StunServers)
            {
                try { var ip = Dns.GetHostAddresses(h).FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork); if (ip != null) addrs.Add(new IPEndPoint(ip, p)); } catch { }
            }
            MainQueue.Post(() =>
            {
                stunAddrs = addrs;
                if (addrs.Count == 0) { completion(null, OnlineError.NoInternet); return; }
                int tries = 0;
                void Finish()
                {
                    var seen = mapped.Values.ToList();
                    var first = seen[0];
                    PublicIP = first.ip; PublicPort = first.port;
                    if (seen.Select(x => x.port).Distinct().Count() > 1 || seen.Select(x => x.ip).Distinct().Count() > 1)
                        NatWarning = "Your router gives each destination a different port (strict NAT). This works only if your friend's router is relaxed. If it fails, try a phone hotspot.";
                    Log?.Invoke($"public address {first.ip}:{first.port} (seen by {seen.Count} STUN servers{(NatWarning == null ? "" : ", STRICT NAT")})");
                    MyCode = Encode(first.ip, first.port, LanIP);
                    StartKeepalive();
                    completion(MyCode, OnlineError.None);
                }
                void Ask()
                {
                    foreach (var a in addrs) if (!mapped.ContainsKey(a.Address.ToString())) SendStun(a);
                    tries++;
                    MainQueue.After(0.35, () =>
                    {
                        if (closed) return;
                        if (mapped.Count >= Math.Min(2, addrs.Count) || (tries >= 7 && mapped.Count > 0)) Finish();
                        else if (tries >= 7) completion(null, OnlineError.NoInternet);
                        else Ask();
                    });
                }
                Ask();
            });
        });
    }

    public OnlineError Connect(string code)
    {
        var info = Decode(code);
        if (info == null) return OnlineError.BadCode;
        if (Normalize(code) == Normalize(MyCode ?? "")) return OnlineError.OwnCode;
        peerCode = Normalize(code);
        PeerSharesRouter = info.Value.ip == PublicIP;
        candidates = new();
        candidates.Add(new IPEndPoint(IPAddress.Parse(info.Value.ip), info.Value.port));
        if (UseLANCandidate && info.Value.lan != null && info.Value.ip == PublicIP)
            candidates.Add(new IPEndPoint(IPAddress.Parse(info.Value.lan), info.Value.port));
        Log?.Invoke("punching toward " + string.Join(", ", candidates));
        punchStarted = MainQueue.Now;
        punching = true;
        PunchTick();
        return OnlineError.None;
    }

    void PunchTick()
    {
        if (closed) { punching = false; return; }
        if (heardGameFromPeer || MainQueue.Now - punchStarted > 150) { punching = false; return; }
        var pkt = Tagged("SWP", Encoding.UTF8.GetBytes(MyCode ?? ""));
        if (peer != null) SendRaw(pkt, peer); else foreach (var c in candidates) SendRaw(pkt, c);
        MainQueue.After(0.12, PunchTick);
    }

    public void Send(Msg m)
    {
        if (peer == null) return;
        Sent++;
        SendRaw(Tagged("SWM", Wire.Encode(m)), peer);
    }

    public void Close()
    {
        if (peer != null) Send(new Msg { bye = true });
        closed = true; punching = false;
        try { sock?.Close(); } catch { }
    }

    static byte[] Tagged(string tag, byte[] body) { var b = new byte[3 + body.Length]; Encoding.ASCII.GetBytes(tag, 0, 3, b, 0); body.CopyTo(b, 3); return b; }

    void ReceiveLoop()
    {
        var buf = new byte[65536];
        while (!closed)
        {
            EndPoint from = new IPEndPoint(IPAddress.Any, 0);
            int n;
            try { n = sock.ReceiveFrom(buf, ref from); }
            catch (ObjectDisposedException) { return; }
            catch (SocketException) { if (closed) return; continue; }
            if (n <= 0) continue;
            var d = buf.AsSpan(0, n).ToArray();
            var ep = (IPEndPoint)from;
            MainQueue.Post(() => Handle(d, ep));
        }
    }

    void Handle(byte[] d, IPEndPoint from)
    {
        if (d.Length >= 20 && d[4] == 0x21 && d[5] == 0x12 && d[6] == 0xA4 && d[7] == 0x42) { HandleStun(d, from); return; }
        if (d.Length < 3) return;
        var tag = Encoding.ASCII.GetString(d, 0, 3);
        var body = d.AsSpan(3);
        switch (tag)
        {
            case "SWP":
                if (peerCode == null || Normalize(Encoding.UTF8.GetString(body)) != peerCode) return;
                Lock(from);
                if (from.Equals(peer)) lastHeard = MainQueue.Now;
                SendRaw(Tagged("SWP", Encoding.UTF8.GetBytes(MyCode ?? "")), from);
                break;
            case "SWM":
                if (peer != null ? !from.Equals(peer) : !candidates.Any(c => c.Equals(from))) return;
                Lock(from);
                lastHeard = MainQueue.Now; Received++;
                heardGameFromPeer = true;
                var m = Wire.Decode(body);
                if (m != null) OnMessage?.Invoke(m);
                break;
            case "SWK":
                if (from.Equals(peer)) lastHeard = MainQueue.Now;
                break;
        }
    }

    void Lock(IPEndPoint from)
    {
        if (peer != null) return;
        peer = from; lastHeard = MainQueue.Now;
        var lan = candidates.Count > 1 && from.Equals(candidates[1]);
        Via = lan ? "same network" : "internet";
        Log?.Invoke($"online link up via {from} ({Via}) after {MainQueue.Now - punchStarted:0.0}s");
        OnConnectedVia?.Invoke(Via);
    }

    void SendStun(IPEndPoint a)
    {
        var tx = new byte[12]; Random.Shared.NextBytes(tx);
        stunTx[Convert.ToHexString(tx)] = a;
        var req = new byte[20] { 0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        tx.CopyTo(req, 8);
        SendRaw(req, a);
    }

    void HandleStun(byte[] b, IPEndPoint from)
    {
        if (b[0] != 0x01 || b[1] != 0x01) return;
        var tx = Convert.ToHexString(b, 8, 12);
        if (!stunTx.Remove(tx)) return;
        int i = 20; (string, int)? found = null;
        while (i + 4 <= b.Length)
        {
            int type = b[i] << 8 | b[i + 1], len = b[i + 2] << 8 | b[i + 3];
            int v = i + 4;
            if (v + len > b.Length) break;
            if ((type == 0x0020 || type == 0x0001) && len >= 8 && b[v + 1] == 0x01)
            {
                int port = b[v + 2] << 8 | b[v + 3];
                var ip = new[] { b[v + 4], b[v + 5], b[v + 6], b[v + 7] };
                if (type == 0x0020) { port ^= 0x2112; ip = new[] { (byte)(ip[0] ^ 0x21), (byte)(ip[1] ^ 0x12), (byte)(ip[2] ^ 0xA4), (byte)(ip[3] ^ 0x42) }; }
                found = (string.Join(".", ip), port);
                if (type == 0x0020) break;
            }
            i = v + ((len + 3) & ~3);
        }
        if (found is not (string, int) f) return;
        var key = from.Address.ToString();
        if (!mapped.ContainsKey(key)) mapped[key] = f;
        if (PublicIP != null && (f.Item2 != PublicPort || f.Item1 != PublicIP)) Log?.Invoke($"router changed our public address to {f.Item1}:{f.Item2}");
    }

    void StartKeepalive()
    {
        void Tick()
        {
            if (closed) return;
            if (peer != null) SendRaw(Encoding.ASCII.GetBytes("SWK"), peer);
            else if ((int)MainQueue.Now % 12 == 0 && stunAddrs.Count > 0) SendStun(stunAddrs[0]);
            MainQueue.After(1, Tick);
        }
        MainQueue.After(1, Tick);
    }

    void SendRaw(byte[] d, IPEndPoint to) { if (closed || sock == null) return; try { sock.SendTo(d, to); } catch { } }

    // MARK: codes — 11 bytes (public ip, port, lan ip, check) as 18 Crockford base-32 chars

    public const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

    public static string Encode(string ip, int port, string lan)
    {
        static byte[] Quad(string s)
        {
            var p = (s ?? "0.0.0.0").Split('.').Select(x => byte.TryParse(x, out var v) ? (int)v : -1).Where(v => v >= 0).Select(v => (byte)v).ToArray();
            return p.Length == 4 ? p : new byte[4];
        }
        var bytes = Quad(ip).Concat(new[] { (byte)(port >> 8), (byte)(port & 0xFF) }).Concat(Quad(lan)).ToList();
        byte check = 0x5A; foreach (var b in bytes) check = unchecked((byte)(check + b * 7));
        bytes.Add(check);
        int bits = 0, acc = 0; var sb = new StringBuilder();
        foreach (var b in bytes)
        {
            acc = (acc << 8) | b; bits += 8;
            while (bits >= 5) { bits -= 5; sb.Append(Alphabet[(acc >> bits) & 31]); }
            acc &= 0xFFFF;
        }
        if (bits > 0) sb.Append(Alphabet[(acc << (5 - bits)) & 31]);
        var o = sb.ToString();
        var chunks = new List<string>();
        for (int i = 0; i < o.Length; i += 6) chunks.Add(o.Substring(i, Math.Min(6, o.Length - i)));
        return string.Join("-", chunks);
    }

    public static string Normalize(string s)
    {
        var sb = new StringBuilder();
        foreach (var c0 in (s ?? "").ToUpperInvariant())
        {
            var c = c0 switch { 'O' => '0', 'I' or 'L' => '1', 'U' => 'V', _ => c0 };
            if (Alphabet.IndexOf(c) >= 0) sb.Append(c);
        }
        return sb.ToString();
    }

    public static (string ip, int port, string lan)? Decode(string code)
    {
        var s = Normalize(code);
        if (s.Length != 18) return null;
        int bits = 0, acc = 0; var bytes = new List<byte>();
        foreach (var c in s)
        {
            var v = Alphabet.IndexOf(c); if (v < 0) return null;
            acc = (acc << 5) | v; bits += 5;
            if (bits >= 8) { bits -= 8; bytes.Add((byte)((acc >> bits) & 0xFF)); }
            acc &= 0xFFFF;
        }
        if (bytes.Count < 11) return null;
        byte check = 0x5A; for (int i = 0; i < 10; i++) check = unchecked((byte)(check + bytes[i] * 7));
        if (check != bytes[10]) return null;
        var ip = string.Join(".", bytes.Take(4));
        var port = bytes[4] << 8 | bytes[5];
        var lan = string.Join(".", bytes.Skip(6).Take(4));
        return (ip, port, lan == "0.0.0.0" ? null : lan);
    }
}
