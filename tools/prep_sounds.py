#!/usr/bin/env python3
"""Turns source sound files into the clips Swordsor loads from Sounds/.
   usage: tools/prep_sounds.py <downloads dir> [combo audio file]
Only clips whose source files are present get (re)written; the rest of Sounds/ is left alone.
Every clip: 44.1 kHz mono 16-bit WAV, leading silence trimmed, peak-normalized, short fades.
Files are named <Sfx raw value>[-variant].wav; Audio.swift picks them up instead of the synth."""
import sys, os, subprocess, wave, numpy as np

SR = 44100
src = sys.argv[1]
combo = sys.argv[2] if len(sys.argv) > 2 else None
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sounds")
os.makedirs(out, exist_ok=True)

def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(SR), "-f", "s16le", "-"],
                         check=True, capture_output=True).stdout
    return np.frombuffer(raw, dtype=np.int16).astype(np.float64) / 32768

def trim(x, thresh_db=-42):
    hop = int(SR * 0.005)
    lvl = [20 * np.log10(np.sqrt((x[i:i + hop] ** 2).mean()) + 1e-9) for i in range(0, len(x) - hop, hop)]
    start = next((i for i, d in enumerate(lvl) if d > thresh_db), 0)
    end = len(lvl) - next((i for i, d in enumerate(reversed(lvl)) if d > thresh_db - 10), 0)
    return x[max(0, start * hop - int(SR * 0.004)): min(len(x), end * hop + hop)]

def finish(x, peak=0.9, fade_in=0.003, fade_out=0.03, max_len=None):
    if max_len: x = x[:int(max_len * SR)]
    x = x.copy()
    fi, fo = int(fade_in * SR), int(fade_out * SR)
    x[:fi] *= np.linspace(0, 1, fi)
    x[-fo:] *= np.linspace(1, 0, fo)
    return x * (peak / max(abs(x).max(), 1e-9))

def save(name, x):
    with wave.open(os.path.join(out, name + ".wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes((np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes())
    print(f"  {name:16} {len(x) / SR:.2f}s")

def S(name): return load(os.path.join(src, name))
def have(*names): return all(os.path.exists(os.path.join(src, n)) for n in names)

# ---- light saber (plasma blade)
if have("lightsaber-whoosh-03.mp3", "lightsaber-whoosh-04.mp3", "lightsaber-clash-01.mp3", "lightsaber-clash-02.mp3",
        "lightsaber-clash-04.mp3", "lightsaber-clash-06.mp3", "lightsaber_02.mp3", "lightsaber-off.mp3", "lightsaber-hummm.mp3"):
  for i, f in enumerate(["lightsaber-whoosh-03.mp3", "lightsaber-whoosh-04.mp3"]):
      save(f"saberSwing-{i}", finish(trim(S(f)), max_len=0.9))
  for i, f in enumerate(["lightsaber-clash-01.mp3", "lightsaber-clash-02.mp3", "lightsaber-clash-04.mp3", "lightsaber-clash-06.mp3"]):
      save(f"saberClash-{i}", finish(trim(S(f)), max_len=1.0))   # saber hits reuse these
  save("saberIgnite", finish(trim(S("lightsaber_02.mp3")), max_len=1.2, fade_out=0.25))
  save("saberOff", finish(trim(S("lightsaber-off.mp3")), fade_out=0.06, peak=0.75))
  # seamless hum loop: 3 s from the steady middle, tail cross-faded into the head
  h = S("lightsaber-hummm.mp3")
  seg = h[int(0.6 * SR): int(3.9 * SR)]
  xf = int(0.3 * SR)
  loop = seg[:-xf].copy()
  ramp = np.linspace(0, 1, xf)
  loop[:xf] = seg[:xf] * ramp + seg[-xf:] * (1 - ramp)
  save("saberHum", loop * (0.5 / max(abs(loop).max(), 1e-9)))

# ---- longsword
if have("minecraft-sword-swing.mp3", "whoosh-wind.mp3", "sword-parry.mp3"):
    save("swordSwing-0", finish(trim(S("minecraft-sword-swing.mp3"))))
    save("swordSwing-1", finish(trim(S("whoosh-wind.mp3")), peak=0.75))
    save("swordClash", finish(trim(S("sword-parry.mp3")), max_len=1.3, fade_out=0.2))

# ---- balloon sword (pool noodle): the duck toy
if have("duck-toy-sound.mp3"):
    duck = finish(trim(S("duck-toy-sound.mp3")))
    save("squeak", duck)
    save("squeakSmall", finish(duck[: int(0.18 * SR)], peak=0.7, fade_out=0.04))

# ---- combo: six rising hits, then the full combo
if combo:
    x = load(combo)
    hop = int(SR * 0.01)
    lvl = np.array([20 * np.log10(np.sqrt((x[i:i + hop] ** 2).mean()) + 1e-9) for i in range(0, len(x) - hop, hop)])
    loud = lvl > -55
    segs, i = [], 0
    while i < len(loud):
        if loud[i]:
            j = i
            while j < len(loud) and (loud[j] or loud[j:j + 8].any()): j += 1   # bridge gaps < 80 ms
            segs.append((i * hop, j * hop)); i = j
        else: i += 1
    segs = [s for s in segs if s[1] - s[0] > 0.15 * SR]
    print(f"  combo audio: {len(segs)} pieces at", [round(a / SR, 2) for a, _ in segs])
    assert len(segs) >= 7, "expected 6 hits + a finale"
    for k in range(6):
        a, b = segs[k]
        save(f"combo{k + 1}", finish(x[max(0, a - int(0.005 * SR)): b], fade_out=0.04))
    a = segs[6][0]
    save("comboFull", finish(x[max(0, a - int(0.005 * SR)):], fade_out=0.08))

# ---- deaths: one of these at random instead of the sad trombone (cut before the respawn at 3.3 s)
deaths = ["ack.mp3", "chicken-on-tree-screaming.mp3", "michael-jackson-hee-hee.mp3"]
if have(*deaths):
    for i, f in enumerate(deaths):
        save(f"death-{i}", finish(trim(S(f)), max_len=2.8, fade_out=0.5))
