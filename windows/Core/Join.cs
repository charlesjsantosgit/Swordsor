// Port of Sources/Join.swift — one-tap join links + the ntfy.sh relay. Byte-compatible with the Mac app.
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Swordsor;

public sealed class JoinAnswer { public string code = "", name = "", app = ""; }

public sealed class JoinLink
{
    public string HostCode, Room, HostName;

    public static JoinLink Make(string hostCode, string hostName)
    {
        var room = new string(Enumerable.Range(0, 16).Select(_ => OnlineLink.Alphabet[RandomNumberGenerator.GetInt32(32)]).ToArray());
        return new JoinLink { HostCode = OnlineLink.Normalize(hostCode), Room = room, HostName = hostName };
    }

    public string Url => $"swordsor://join/{HostCode}/{Room}?n={Uri.EscapeDataString(HostName ?? "")}";

    public static JoinLink Parse(string s)
    {
        s = (s ?? "").Trim();
        const string pre = "swordsor://join/";
        if (!s.StartsWith(pre, StringComparison.OrdinalIgnoreCase)) return null;
        var rest = s[pre.Length..];
        string query = "";
        var q = rest.IndexOf('?');
        if (q >= 0) { query = rest[(q + 1)..]; rest = rest[..q]; }
        var parts = rest.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2) return null;
        var code = OnlineLink.Normalize(Uri.UnescapeDataString(parts[0]));
        var room = OnlineLink.Normalize(Uri.UnescapeDataString(parts[1]));
        if (OnlineLink.Decode(code) == null || room.Length != 16) return null;
        var name = "your friend";
        foreach (var kv in query.Split('&'))
        {
            var i = kv.IndexOf('=');
            if (i > 0 && kv[..i] == "n") name = Uri.UnescapeDataString(kv[(i + 1)..]);
        }
        if (name.Length > 40) name = name[..40];
        return new JoinLink { HostCode = code, Room = room, HostName = name };
    }

    public string Topic => "swordsor-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("topic" + Room))).ToLowerInvariant()[..28];
    byte[] Key => SHA256.HashData(Encoding.UTF8.GetBytes("key" + Room));

    /// AES-GCM "combined" format as CryptoKit writes it: nonce(12) | ciphertext | tag(16), base64.
    public string Seal(JoinAnswer a)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(a, WireJson.Default.JoinAnswer);
        var nonce = RandomNumberGenerator.GetBytes(12);
        var ct = new byte[json.Length]; var tag = new byte[16];
        using var g = new AesGcm(Key, 16);
        g.Encrypt(nonce, json, ct, tag);
        return Convert.ToBase64String(nonce.Concat(ct).Concat(tag).ToArray());
    }

    public JoinAnswer Open(string s)
    {
        try
        {
            var d = Convert.FromBase64String(s.Trim());
            if (d.Length < 28) return null;
            var nonce = d[..12]; var tag = d[^16..]; var ct = d[12..^16];
            var pt = new byte[ct.Length];
            using var g = new AesGcm(Key, 16);
            g.Decrypt(nonce, ct, tag, pt);
            return JsonSerializer.Deserialize(pt, WireJson.Default.JoinAnswer);
        }
        catch { return null; }
    }

    public const string MacInstall = "curl -fsSL https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.sh | sh";
    public const string WinInstall = "irm https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.ps1 | iex";

    /// What gets pasted into a chat. Covers both a Mac friend and a Windows friend.
    public string Message(bool includeInstall = true)
    {
        var t = $"⚔️ {HostName} challenges you to a cursor sword fight. Tap to join:\n{Url}";
        if (includeInstall)
            t += $"\n\nNo Swordsor yet? Install it first, then tap the link.\nMac (Terminal):\n{MacInstall}\nWindows (PowerShell):\n{WinInstall}";
        return t;
    }
}

/// Tiny ntfy.sh client: publish one message, or stream a topic.
public sealed class Relay
{
    public static string Base = "https://ntfy.sh";
    static readonly HttpClient http = new() { Timeout = Timeout.InfiniteTimeSpan };
    public Action<string> Log = _ => { };
    CancellationTokenSource cts;
    string lastId;

    public static void Publish(string topic, string text, Action<bool> done, int attempt = 0)
    {
        Task.Run(async () =>
        {
            bool ok;
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Post, $"{Base}/{topic}") { Content = new StringContent(text, Encoding.UTF8) };
                req.Headers.Add("Cache", "1h");
                using var c = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                using var r = await http.SendAsync(req, c.Token);
                ok = (int)r.StatusCode == 200;
            }
            catch { ok = false; }
            if (!ok && attempt < 3) MainQueue.After(1.5, () => Publish(topic, text, done, attempt + 1));
            else MainQueue.Post(() => done(ok));
        });
    }

    /// Streams /topic/json with since= so nothing is missed between reconnects. Messages arrive on the main queue.
    public void Subscribe(string topic, Action<string> onMessage)
    {
        cts = new CancellationTokenSource();
        var tok = cts.Token;
        Task.Run(async () =>
        {
            while (!tok.IsCancellationRequested)
            {
                try
                {
                    var url = $"{Base}/{topic}/json?since={Uri.EscapeDataString(lastId ?? "10m")}";
                    using var resp = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, tok);
                    using var stream = await resp.Content.ReadAsStreamAsync(tok);
                    using var reader = new StreamReader(stream);
                    while (!tok.IsCancellationRequested)
                    {
                        var readTask = reader.ReadLineAsync(tok).AsTask();
                        var line = await readTask.WaitAsync(TimeSpan.FromSeconds(90), tok);
                        if (line == null) break;
                        try
                        {
                            using var doc = JsonDocument.Parse(line);
                            var o = doc.RootElement;
                            if (o.TryGetProperty("event", out var ev) && ev.GetString() == "message" && o.TryGetProperty("id", out var id))
                            {
                                lastId = id.GetString();
                                if (o.TryGetProperty("message", out var m)) { var s = m.GetString(); MainQueue.Post(() => onMessage(s)); }
                            }
                        }
                        catch (JsonException) { }
                    }
                    MainQueue.Post(() => Log("relay stream ended (closed); reconnecting"));
                }
                catch (Exception e) when (!tok.IsCancellationRequested) { var msg = e.Message; MainQueue.Post(() => Log($"relay stream ended ({msg}); reconnecting")); }
                catch { return; }
                try { await Task.Delay(2000, tok); } catch { return; }
            }
        });
    }

    public void Stop() { try { cts?.Cancel(); } catch { } }
}

/// Host: STUN, mint a link, wait on the relay for a joiner, punch. Joiner: STUN, post my code, punch.
public sealed class LinkSession
{
    public readonly OnlineLink Online = new();
    public readonly Relay Relay = new();
    public JoinLink Link { get; private set; }
    public bool IsHost { get; private set; }
    public Action<string> OnJoinerArrived;
    Action<string> log = _ => { };
    public Action<string> Log { get => log; set { log = value; Online.Log = value; Relay.Log = value; } }

    public void Host(string name, string lanIP, Action<JoinLink, OnlineError> ready)
    {
        IsHost = true;
        Online.Start(lanIP, (code, err) =>
        {
            if (code == null) { ready(null, err); return; }
            var l = JoinLink.Make(code, name);
            Link = l;
            Relay.Subscribe(l.Topic, text =>
            {
                var a = l.Open(text);
                if (a == null) return;
                if (Online.Punching || Online.Connected) return;
                log($"joiner {a.name} (Swordsor {a.app}) answered the link");
                var e = Online.Connect(a.code);
                if (e != OnlineError.None) { log($"bad joiner code: {e}"); return; }
                OnJoinerArrived?.Invoke(a.name);
            });
            ready(l, OnlineError.None);
        });
    }

    public void Join(JoinLink l, string myName, string lanIP, Action<OnlineError> done)
    {
        Link = l;
        Online.Start(lanIP, (code, err) =>
        {
            if (code == null) { done(err); return; }
            var e = Online.Connect(l.HostCode);
            if (e != OnlineError.None) { done(e); return; }
            var sealedMsg = l.Seal(new JoinAnswer { code = code, name = myName, app = Game.AppVersion });
            Relay.Publish(l.Topic, sealedMsg, ok =>
            {
                log(ok ? $"answered {l.HostName}'s link via relay" : "relay publish failed");
                done(ok ? OnlineError.None : OnlineError.NoInternet);
            });
        });
    }

    public void Close() { Relay.Stop(); Online.Close(); }
}
