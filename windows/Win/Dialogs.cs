// Small WinForms dialogs: settings file, text prompt, online-code swap.
using System.Text.Json;

namespace Swordsor.Win;

sealed class Settings
{
    public string Name;
    public int Color = -1;
    public bool FriendOnRight = true, IdleSword = true, Announcer = true, Sound = true, AutoUpdate = true, SeenIntro;
    public double LastUpdateCheck;
    public string SkippedVersion;

    public static string Dir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Swordsor");
    static string FilePath => Path.Combine(Dir, "settings.json");
    static readonly JsonSerializerOptions opts = new() { IncludeFields = true, WriteIndented = true };

    public static Settings Load()
    {
        try { if (File.Exists(FilePath)) return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), opts) ?? new(); } catch { }
        return new Settings();
    }
    public void Save()
    {
        try { Directory.CreateDirectory(Dir); File.WriteAllText(FilePath, JsonSerializer.Serialize(this, opts)); } catch { }
    }
}

static class Dialogs
{
    static Form Base(string title, int w, int h)
    {
        var f = new Form
        {
            Text = title, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false,
            StartPosition = FormStartPosition.CenterScreen, ClientSize = new System.Drawing.Size(w, h), TopMost = true,
            Font = new System.Drawing.Font("Segoe UI", 10f), AutoScaleMode = AutoScaleMode.Dpi, ShowInTaskbar = true,
        };
        try { f.Icon = App.Icon; } catch { }
        return f;
    }

    public static string Prompt(string title, string text, string value = "", string ok = "OK")
    {
        using var f = Base(title, 420, 150);
        var l = new Label { Text = text, Left = 14, Top = 12, Width = 392, Height = 44 };
        var tb = new TextBox { Left = 14, Top = 62, Width = 392, Text = value };
        var bOk = new Button { Text = ok, Left = 220, Top = 104, Width = 90, DialogResult = DialogResult.OK };
        var bCancel = new Button { Text = "Cancel", Left = 316, Top = 104, Width = 90, DialogResult = DialogResult.Cancel };
        f.Controls.AddRange(new Control[] { l, tb, bOk, bCancel });
        f.AcceptButton = bOk; f.CancelButton = bCancel;
        f.Shown += (_, _) => { f.Activate(); tb.Focus(); tb.SelectAll(); };
        return App.Modal(() => f.ShowDialog()) == DialogResult.OK ? tb.Text.Trim() : null;
    }

    /// Returns the friend's code, or null if cancelled.
    public static string OnlineCodes(string myCode, string natWarning, Func<string, string> validate)
    {
        using var f = Base("Sword fight someone on another network", 470, natWarning == null ? 300 : 350);
        var info = new Label
        {
            Left = 14, Top = 10, Width = 442, Height = 86,
            Text = "1. Send your friend YOUR code (Discord, iMessage, carrier pigeon).\n2. Paste THEIR code below and press Connect. They do the same with yours.\n\n" +
                   "Press Connect within a couple of minutes of each other.",
        };
        var mineL = new Label { Text = "Your code:", Left = 14, Top = 100, Width = 200 };
        var mine = new TextBox { Text = myCode, ReadOnly = true, Left = 14, Top = 122, Width = 330, Font = new System.Drawing.Font("Consolas", 15f, System.Drawing.FontStyle.Bold) };
        var copy = new Button { Text = "Copy", Left = 352, Top = 122, Width = 104, Height = 32 };
        copy.Click += (_, _) => { try { Clipboard.SetText(myCode); copy.Text = "Copied!"; } catch { } };
        var theirsL = new Label { Text = "Friend's code:", Left = 14, Top = 168, Width = 200 };
        var theirs = new TextBox { Left = 14, Top = 190, Width = 442, Font = new System.Drawing.Font("Consolas", 13f), PlaceholderText = "XXXXXX-XXXXXX-XXXXXX" };
        var y = 236;
        if (natWarning != null)
        {
            f.Controls.Add(new Label { Text = "⚠ " + natWarning, Left = 14, Top = 228, Width = 442, Height = 48, ForeColor = System.Drawing.Color.DarkOrange });
            y = 284;
        }
        var bOk = new Button { Text = "Connect", Left = 270, Top = y + 10, Width = 90 };
        var bCancel = new Button { Text = "Cancel", Left = 366, Top = y + 10, Width = 90, DialogResult = DialogResult.Cancel };
        string result = null;
        bOk.Click += (_, _) =>
        {
            var err = validate(theirs.Text);
            if (err != null) { App.Modal(() => MessageBox.Show(f, err, "Hmm.", MessageBoxButtons.OK, MessageBoxIcon.Warning)); return; }
            result = theirs.Text; f.DialogResult = DialogResult.OK;
        };
        f.Controls.AddRange(new Control[] { info, mineL, mine, copy, theirsL, theirs, bOk, bCancel });
        f.AcceptButton = bOk; f.CancelButton = bCancel;
        f.Shown += (_, _) => { f.Activate(); theirs.Focus(); };
        return App.Modal(() => f.ShowDialog()) == DialogResult.OK ? result : null;
    }
}
