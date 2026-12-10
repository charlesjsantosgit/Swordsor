# ⚔️ Swordsor

Your cursor gets a weapon (and googly eyes). Sit next to a friend, shove your cursor off the edge of
your screen, and it flies onto **their** computer for a sword fight. Mac and Windows, in any mix.

- While an enemy cursor is on your screen, **nobody can click anything**: your mouse is a sword until the
  intruder leaves or dies. The visitor never gets real clicks on your Mac. They can only fight.
- Whip the mouse to swing (speed = damage) · **Click** to lunge · **hold right-click** to block (tap it just before a hit to **parry**) · **T/Space** to taunt out loud · **Esc** to flee (or to leave practice).
- Six weapons, rotated each respawn: Longsword, Baguette, Trout, Pool Noodle, Plasma Blade, Spatula.
- Die and your cursor becomes a spinning beachball (to an "ack!", a screaming chicken or a hee-hee) while the kill pops up as a chat message on the right. First to 5 is Champion of the Desktop.
- **Combos:** land hits in a row (no more than 2.5 s apart, none blocked, without getting hit). Hits 1–6 climb the combo jingle; the 7th is a **FULL COMBO** that does double damage.
- Every weapon sounds like itself: steel swishes and rings for the longsword, a humming light saber for the plasma blade, a rubber-duck squeak for the pool noodle, and a wet meaty slap for the trout.
- No friend around? ⚔️ menu → **Practice vs Sir Pointsalot**.

## Install on Windows
Open **PowerShell** (Start → type `PowerShell` → Enter), paste this and press Enter:
```powershell
irm https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.ps1 | iex
```
It installs to `%LOCALAPPDATA%\Programs\Swordsor` (no admin needed), adds a Start Menu entry, makes `swordsor://`
join links open it, and starts it. Swordsor lives in the **system tray** (the sword icon, bottom-right; maybe under
the `^`). Right-click it for the same menu the Mac has: practice, join links, codes, sides, updates. Windows asks once to
let it through the firewall so friends nearby can find you. Uninstall from Settings → Apps.

On Windows the join link is copied to the clipboard instead of opening Messages: paste it into Discord, iMessage or
WhatsApp. Got a link from someone? Click it, or tray menu → *Join a friend's link…*.

## Play
1. Both computers run Swordsor on the same network (Wi-Fi or Ethernet). Click **Allow** when macOS asks about the local network.
2. They find each other automatically over Bonjour, on the network or directly over peer-to-peer Wi-Fi (like AirDrop), so side-by-side Macs connect even on school/office Wi-Fi that blocks devices from seeing each other. Just keep Wi-Fi on. If they don't, use ⚔️ → *Connect to IP address…* with the IP shown in the other Mac's ⚔️ menu.
3. ⚔️ → *My friend sits on my… Left/Right* (the other Mac flips itself to match).
4. Push your cursor off that edge.

## Challenge someone with a link (iMessage)
⚔️ → **🔗 Send Join Link** (⌘L in the menu) opens Messages with a link like
`swordsor://join/SC0721Y2B70AG08MAW/K7YECTKMG7X965RG?n=Charles`. Your friend taps it, their Swordsor opens and
connects to you. Works on the same Wi-Fi or across the internet, as long as Swordsor stays open on your Mac.

The link carries your address. Your friend's address comes back through a random ntfy.sh channel that only that
link knows, encrypted with a key that's also only in the link, so ntfy.sh sees gibberish.

## Updates
Swordsor checks for a new version once a day, and right away when it meets a friend running a newer one. It never
interrupts a fight. ⚔️ → *Check for Updates…* checks now. Updates come from GitHub Releases of
`charlesjsantosgit/Swordsor`; publish one with `./release.sh 1.2.0 "what changed"`. Friends who don't have Swordsor
yet can install the latest release with
`curl -fsSL https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.sh | sh`
(the join-link message includes that line and the Windows PowerShell line automatically once the release exists).

## Play someone on a different network
⚔️ → **🌍 Play Online (different Wi-Fi)…** shows **your code** (like `SC0721-Y2B70A-G08MAW`). Send it to your friend
(iMessage, Discord…), paste **theirs**, and both press **Connect** within a couple of minutes of each other.
Their Mac then sits virtually on the side you've set, and you fight exactly as on the same Wi-Fi.

There's no Swordsor server. Each Mac asks a free public STUN server (Google, Cloudflare) what its internet
address is, and that address is your code. Then both Macs fire packets at each other at once, which gets
through both routers (UDP hole punching). That works on most home routers. It fails when both sides are behind
strict NAT (some school, office or mobile networks); the dialog warns you if yours is, and a phone hotspot on
one side usually fixes it. Typos are caught: the code has a checksum.

A friend on another network can't use *Invite a Friend* (that's same-Wi-Fi only). Send them `Swordsor.dmg`.

## Put it on a friend's Mac

**Easiest (no downloads, no warnings):** on your Mac click ⚔️ → **Invite a Friend**. It shows one line like

```
curl -s 192.168.1.20:47475|sh
```

Your friend opens Terminal, pastes it and presses Return. Swordsor downloads straight from your Mac, installs into
Applications, opens, and is already aimed at you (side + your address). Things downloaded with `curl` don't get
macOS's quarantine flag, so there's no “unidentified developer” block. Keep Swordsor running on your Mac while
they install. If your firewall asks whether Swordsor may accept incoming connections, click **Allow**.
(Opening that address in a browser shows the same instructions.)

**Offline / AirDrop:** send `Swordsor.dmg`: drag to Applications, and the READ ME inside explains the one-time
*System Settings → Privacy & Security → Open Anyway* step (macOS 15+) or right-click → Open (14 and older).

Runs on Apple-silicon Macs with macOS 11+ and Intel Macs with macOS 13+.

## Something not working?
⚔️ → **Copy Diagnostics** copies the connection state and recent log; the full log is in `~/Library/Logs/Swordsor/Swordsor.log`.

## Build / test
```
./build.sh                 # universal .app -> build.nosync/Swordsor.app  (FAST=1 for arm64 only)
./package.sh               # build + Swordsor.dmg + Swordsor.zip for friends
./release.sh 1.2.0 "notes"  # bump VERSION, package Mac + Windows, tag, publish GitHub release (zip, dmg, install.sh, Swordsor-Windows.exe, install.ps1)
./make-icon.sh             # renders the icon with the game's own drawing code
build.nosync/Swordsor-arm64 --selftest        # physics, combat, two-Mac state machine, bot
build.nosync/Swordsor-arm64 --snapshot dir    # headless PNG renders of a real bot fight
build.nosync/Swordsor-arm64 --nettest server 47610 & build.nosync/Swordsor-arm64 --nettest client 47610   # real UDP duel over loopback
build.nosync/Swordsor-arm64 --stun            # what the internet sees + whether your NAT is friendly
SWORDSOR_LAN_IP=127.0.0.1 build.nosync/Swordsor-arm64 --jointest server DIR & SWORDSOR_LAN_IP=127.0.0.1 build.nosync/Swordsor-arm64 --jointest client DIR   # link flow via real ntfy.sh
Swordsor.app/Contents/MacOS/Swordsor --update-check|--update-dryrun|--update-now [--feed URL]
SWORDSOR_LAN_IP=127.0.0.1 build.nosync/Swordsor-arm64 --onlinetest server DIR & SWORDSOR_LAN_IP=127.0.0.1 build.nosync/Swordsor-arm64 --onlinetest client DIR   # online duel: real STUN + code swap + punching
```

Windows (C#/.NET 8 in `windows/`, cross-compiled from the Mac with `~/.dotnet/dotnet`; `export DOTNET_ROOT=~/.dotnet`):
```
dotnet publish windows/Win/Swordsor.Win.csproj -c Release -o build.nosync/win/publish   # single-file Swordsor.exe
build.nosync/win/bin/Swordsor.Cli/Release/net8.0/swordsor-cli --selftest      # same game core, runs on the Mac too
swordsor-cli --snapshot DIR | --nettest server|client PORT | --jointest server|client DIR   # cross-plays with the Mac harness
Swordsor.exe --selftest-win DIR     # on a real Windows desktop: hooks, capture, click shielding, Esc, watchdog
```
`.github/workflows/windows.yml` runs all of that on a real Windows machine on every push, plus both installers
(PowerShell 5.1 and 7). Put `[crossplay]` in a commit message and the runner hosts a join link on ntfy topic
`swordsor-ci-<sha12>` for a Mac to tap (`SWORDSOR_TEST_SECS=150 Swordsor --jointest client DIR`).

Networking is UDP on port 47474 (`_swordsor._udp`); the invite installer is HTTP on TCP 47475 and only runs after you click Invite. No accounts, no servers, no API keys.

## Sounds

Recorded clips live in `Sounds/` (light saber, sword swing/parry, rubber duck, the combo jingle);
anything without a clip is synthesized in `Sources/Audio.swift`. To rebuild the clips from source files:
`tools/prep_sounds.py <folder with the source mp3s> <combo audio>` (needs ffmpeg + numpy).
`Swordsor --export-sounds <dir>` dumps every sound the app will actually play.
