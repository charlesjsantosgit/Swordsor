// Release feed logic shared with the Mac app (GitHub releases/latest). The Windows build is the
// "Swordsor-Windows.exe" asset; the Mac app only ever looks at the .zip, so they never mix up.
using System.Net.Http;
using System.Text.Json;

namespace Swordsor;

public sealed class ReleaseInfo { public string Version, Title, Notes, AssetUrl, AssetName; public long Size; }

public static class UpdateFeed
{
    public const string Repo = "charlesjsantosgit/Swordsor";
    public const string DefaultFeed = "https://api.github.com/repos/" + Repo + "/releases/latest";
    public const string WindowsAsset = "Swordsor-Windows.exe";

    public static bool IsNewer(string a, string b) => Compare(a, b) > 0;
    public static int Compare(string a, string b)
    {
        static int[] Parts(string s) => (s ?? "").Split('.', '-').Select(p => int.TryParse(new string(p.Where(char.IsDigit).ToArray()), out var v) ? v : 0).ToArray();
        var pa = Parts(a); var pb = Parts(b);
        for (int i = 0; i < Math.Max(pa.Length, pb.Length); i++)
        {
            var x = i < pa.Length ? pa[i] : 0; var y = i < pb.Length ? pb[i] : 0;
            if (x != y) return x > y ? 1 : -1;
        }
        return 0;
    }

    public static ReleaseInfo Parse(string json, string assetName = WindowsAsset)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var o = doc.RootElement;
            var tag = o.GetProperty("tag_name").GetString() ?? "";
            var version = tag.StartsWith("v", StringComparison.OrdinalIgnoreCase) ? tag[1..] : tag;
            if (!o.TryGetProperty("assets", out var assets)) return null;
            foreach (var a in assets.EnumerateArray())
            {
                var name = a.GetProperty("name").GetString() ?? "";
                if (!string.Equals(name, assetName, StringComparison.OrdinalIgnoreCase)) continue;
                return new ReleaseInfo
                {
                    Version = version,
                    Title = o.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "",
                    Notes = o.TryGetProperty("body", out var b) ? b.GetString() ?? "" : "",
                    AssetUrl = a.GetProperty("browser_download_url").GetString(),
                    AssetName = name,
                    Size = a.TryGetProperty("size", out var sz) ? sz.GetInt64() : 0,
                };
            }
        }
        catch { }
        return null;
    }

    static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(60) };

    public static async Task<ReleaseInfo> FetchLatest(string currentVersion, string feed = DefaultFeed)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, feed);
        req.Headers.Add("Accept", "application/vnd.github+json");
        req.Headers.Add("User-Agent", $"Swordsor/{currentVersion} (Windows)");
        using var r = await http.SendAsync(req);
        r.EnsureSuccessStatusCode();
        return Parse(await r.Content.ReadAsStringAsync());
    }

    public static async Task Download(ReleaseInfo info, string path, IProgress<double> progress = null)
    {
        using var r = await http.GetAsync(info.AssetUrl, HttpCompletionOption.ResponseHeadersRead);
        r.EnsureSuccessStatusCode();
        var total = r.Content.Headers.ContentLength ?? info.Size;
        await using var src = await r.Content.ReadAsStreamAsync();
        await using var dst = File.Create(path);
        var buf = new byte[1 << 16]; long got = 0; int n;
        while ((n = await src.ReadAsync(buf)) > 0)
        {
            await dst.WriteAsync(buf.AsMemory(0, n)); got += n;
            if (total > 0) progress?.Report((double)got / total);
        }
    }
}
