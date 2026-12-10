// Sound out through waveOut (works on every Windows since forever, no dependencies) + the announcer through SAPI.
using System.Runtime.InteropServices;
using System.Speech.Synthesis;
using static Swordsor.Win.Native;

namespace Swordsor.Win;

sealed class WinAudio : ISoundSink, IDisposable
{
    public readonly SoundBank Bank;
    public readonly Mixer Mix;
    public bool Enabled { get => Mix.Enabled; set => Mix.Enabled = value; }
    public bool Running { get; private set; }
    public string Status = "off";
    public Action<string> Log = _ => { };

    IntPtr wave;
    const int Frames = 441, Buffers = 4;      // 10 ms buffers, ~30-40 ms latency
    readonly IntPtr[] hdrs = new IntPtr[Buffers];
    readonly IntPtr[] data = new IntPtr[Buffers];
    readonly AutoResetEvent ev = new(false);
    Thread thread;
    volatile bool stop;
    SpeechSynthesizer speech;
    readonly HashSet<string> voices = new(StringComparer.OrdinalIgnoreCase);

    public WinAudio()
    {
        Bank = new SoundBank();
        Mix = new Mixer(Bank);
        try { Open(); } catch (Exception e) { Status = "no audio: " + e.Message; }
        try
        {
            speech = new SpeechSynthesizer();
            speech.SetOutputToDefaultAudioDevice();
            foreach (var v in speech.GetInstalledVoices()) if (v.Enabled) voices.Add(v.VoiceInfo.Name);
        }
        catch (Exception e) { speech = null; Log("speech unavailable: " + e.Message); }
    }

    public IReadOnlyCollection<string> Voices => voices;

    void Open()
    {
        var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 2, nSamplesPerSec = SoundBank.SR, wBitsPerSample = 16, nBlockAlign = 4, nAvgBytesPerSec = SoundBank.SR * 4 };
        var r = waveOutOpen(out wave, WAVE_MAPPER, ref fmt, ev.SafeWaitHandle.DangerousGetHandle(), IntPtr.Zero, CALLBACK_EVENT);
        if (r != 0) { Status = $"waveOutOpen failed ({r})"; wave = IntPtr.Zero; return; }
        var hsz = Marshal.SizeOf<WAVEHDR>();
        for (int i = 0; i < Buffers; i++)
        {
            data[i] = Marshal.AllocHGlobal(Frames * 4);
            hdrs[i] = Marshal.AllocHGlobal(hsz);
            Marshal.StructureToPtr(new WAVEHDR { lpData = data[i], dwBufferLength = Frames * 4 }, hdrs[i], false);
            waveOutPrepareHeader(wave, hdrs[i], hsz);
        }
        Running = true; Status = "waveOut 44.1 kHz";
        thread = new Thread(Pump) { IsBackground = true, Name = "audio", Priority = ThreadPriority.AboveNormal };
        thread.Start();
    }

    void Pump()
    {
        var hsz = Marshal.SizeOf<WAVEHDR>();
        var f = new float[Frames * 2];
        var s = new short[Frames * 2];
        void Fill(int i)
        {
            Mix.Render(f, Frames);
            for (int k = 0; k < f.Length; k++) s[k] = (short)(f[k] * 32767);
            Marshal.Copy(s, 0, data[i], s.Length);
            waveOutWrite(wave, hdrs[i], hsz);
        }
        for (int i = 0; i < Buffers; i++) Fill(i);
        while (!stop)
        {
            ev.WaitOne(50);
            for (int i = 0; i < Buffers && !stop; i++)
            {
                var flags = (uint)Marshal.ReadInt32(hdrs[i], (int)Marshal.OffsetOf<WAVEHDR>("dwFlags"));
                if ((flags & WHDR_DONE) != 0) Fill(i);
            }
        }
    }

    double lastOpenTry;
    public void Play(Sfx sfx, float volume, float pan)
    {
        // no speakers at launch (unplugged headphones, RDP)? try again now and then
        if (!Running && wave == IntPtr.Zero && MainQueue.Now - lastOpenTry > 10)
        {
            lastOpenTry = MainQueue.Now;
            try { Open(); if (Running) Log("audio: " + Status); } catch { }
        }
        Mix.Play(sfx, volume, pan);
    }
    public void Hum(int slot, float level, float pitch) => Mix.Hum(slot, level, pitch);

    /// The Mac voices, re-created with the Windows voices and SSML pitch/rate.
    static readonly Dictionary<string, (string gender, string pitch, double rate)> voiceMap = new()
    {
        ["Ralph"] = ("male", "x-low", 0.9), ["Fred"] = ("male", "default", 1.0), ["Junior"] = ("male", "x-high", 1.1),
        ["Zarvox"] = ("male", "x-low", 0.8), ["Albert"] = ("male", "low", 0.85), ["Trinoids"] = ("female", "x-high", 1.2),
        ["Whisper"] = ("female", "low", 0.9), ["Bad News"] = ("male", "low", 0.8), ["Good News"] = ("female", "high", 1.05),
    };

    public void Say(string text, string voice, float rate)
    {
        if (!Enabled || speech == null || string.IsNullOrWhiteSpace(text)) return;
        try
        {
            var (gender, pitch, r) = voiceMap.TryGetValue(voice, out var v) ? v : ("male", "default", 1.0);
            var speed = r * (rate / 0.5);
            var who = gender == "female"
                ? voices.FirstOrDefault(n => n.Contains("Zira") || n.Contains("Hazel") || n.Contains("Susan")) ?? voices.FirstOrDefault()
                : voices.FirstOrDefault(n => n.Contains("David") || n.Contains("Mark") || n.Contains("George")) ?? voices.FirstOrDefault();
            var esc = System.Security.SecurityElement.Escape(text);
            var ssml = $"<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>" +
                       (who != null ? $"<voice name='{System.Security.SecurityElement.Escape(who)}'>" : "") +
                       $"<prosody pitch='{pitch}' rate='{speed:0.00}'>{esc}</prosody>" + (who != null ? "</voice>" : "") + "</speak>";
            speech.SpeakAsyncCancelAll();
            speech.SpeakSsmlAsync(ssml);
        }
        catch (Exception e) { Log("speech: " + e.Message); }
    }

    public void Dispose()
    {
        stop = true;
        thread?.Join(200);
        if (wave != IntPtr.Zero)
        {
            waveOutReset(wave);
            var hsz = Marshal.SizeOf<WAVEHDR>();
            for (int i = 0; i < Buffers; i++) { waveOutUnprepareHeader(wave, hdrs[i], hsz); Marshal.FreeHGlobal(hdrs[i]); Marshal.FreeHGlobal(data[i]); }
            waveOutClose(wave); wave = IntPtr.Zero;
        }
        try { speech?.Dispose(); } catch { }
    }
}
