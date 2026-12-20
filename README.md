# Room Analyzer

GrowPoint's own sound level meter and real-time analyser (RTA). It runs on the FOH Mac and reads
a calibrated measurement mic through the audio interface. Ten times a second it sends the level
and spectrum to Backstage, which shows them on Front of House (`/sound`). Native macOS 14+,
SwiftUI, Apple frameworks only.

- **Level:** A-, C- and Z-weighted, Fast and Slow, in dB SPL. The big number is dB(A) Slow.
- **Low end:** C minus A. A bigger number means more kick, bass and subs.
- **Spectrum:** ⅓-octave bands from 25 Hz to 20 kHz (⅙ octave if you prefer).
- **Input peak**, with a CLIP light at −0.5 dBFS.

It lives in the menu bar ("88 dBA ●", with the dot green while Backstage is receiving). Its
window has the big level, the spectrum and the panels for the input, calibration and Backstage.
Closing the window keeps it measuring.

## What's in here

- `Sources/AnalyzerEngine`: the measuring maths, tested without a mic.
  - `Weighting.swift`: A and C filters (IEC 61672-1)
  - `SPLMeter.swift`: Fast and Slow time weighting, and the sample peak
  - `Spectrum.swift` and `Bands.swift`: the FFT and the fractional-octave bands (IEC 61260-1)
  - `MicCorrection.swift`: reads mic correction files
  - `Calibration.swift`: the calibration maths and checks
  - `Protocol.swift`: the messages Backstage expects
  - `Release.swift`: version numbers and GitHub's "latest release" answer
- `Sources/AudioRing`: a small lock-free buffer between the audio input and the measuring queue.
- `Sources/DesignKit`: colours and the Figtree font, shared with Camera Control.
- `Sources/RoomAnalyzer`: the app.

## Getting the app

In Backstage, go to **Admin → Settings → Room Analyzer** and click **Download Room Analyzer for Mac**.
(It's the latest release from this repository:
`https://github.com/gpproduction/room-analyzer/releases/latest/download/Room-Analyzer.zip`.)

1. Unzip it and drag **Room Analyzer** into **Applications**.
2. Open it. The first time, macOS may say it can't check the app for malicious software,
   because it isn't notarized by Apple. Click **Done**, open **System Settings → Privacy & Security**,
   scroll down and click **Open Anyway** next to Room Analyzer, then confirm.
3. When it asks to use the microphone, click **Allow**.

## Updating

From version 1.3 on, there's no need to download it again. Room Analyzer looks for a new version when
it opens and every 6 hours, and shows a strip across the top of the window when there is one. Click
**Update and reopen**. To look straight away, choose **Room Analyzer → Check for Updates…**.

- It never installs by itself. Levels stop for a few seconds while it reopens, so don't do it
  during a service.
- macOS asks to use the microphone again after each update, because the app isn't signed with an
  Apple developer ID. Click **Allow**. If it asks about the Keychain (the Backstage key), click
  **Always Allow**.
- Your setup and calibration are kept.
- Before installing, it checks the download against the SHA-256 fingerprint GitHub recorded for the
  release, and that it really is the Room Analyzer version it says it is. If anything doesn't match,
  the version you have stays in place.

## Building and releasing

Build (on a Mac with Xcode 15 or later): `./build.sh` (or `./build.sh debug`) makes
`Room Analyzer.app`, with the bundle ID `com.gpproduction.roomanalyzer`. `swift test` runs the tests.
`python3 Tools/make-icon.py` redraws the app icon (it needs Pillow).

To release a new version, tag it and push the tag:

```bash
git tag v1.0.1 && git push origin v1.0.1
```

The **Release** workflow tests and builds it on macOS, then publishes `Room-Analyzer.zip` as a
GitHub release. Backstage's download button always gets the newest one, and every copy from 1.3 on
offers it as an update.

## Recommended mic chain

1. **A measurement mic:** an omni condenser with its own correction file, such as a Dayton
   EMM-6 or an Earthworks M23. Point it at the ceiling (90°
   incidence) unless the correction file says otherwise.
2. **Somewhere sensible:** near FOH at ear height, clear of the desk, not right against a wall,
   and nowhere people will knock it.
3. **An audio interface** with 48 V phantom power, such as a Focusrite Scarlett. Turn off any
   "Air", pad or input processing.
4. **Set the gain once:** with the band at its loudest, the input peak should stay below about
   −6 dBFS. Then **leave it**. Gaffer-tape the knob if you need to.

## How to calibrate

You need a sound level calibrator (94 or 114 dB at 1 kHz) that fits the mic.

1. Choose the interface and channel in the **Input** panel. The first time, macOS asks
   whether Room Analyzer may use audio inputs: click **Allow**.
2. If the mic came with a correction file, click **Import…** under *Mic correction file* and
   choose it. Room Analyzer reads the usual two-column "frequency dB" text and skips header lines.
3. Put the calibrator on the mic and switch it on.
4. Choose **94 dB** or **114 dB** to match the calibrator.
5. Click **Calibrate** and keep the room quiet for 3 seconds.

Room Analyzer measures the level and saves it with the date, the interface, the channel and the
correction file. If something looks wrong it tells you:

- **Clipping** or **no signal**: nothing is saved. Fix it and try again.
- **Not much of the sound is around 1 kHz** (the calibrator isn't seated, or the room is
  noisy): it asks before saving.

"Last calibrated …" shows in the Calibrate panel, in the menu bar and in Backstage.

**Calibrate again** after changing the mic, the interface, the input or the gain, and every
month or so.

## How to connect to Backstage

1. In Backstage, go to **Admin → Settings → Room Analyzer**, tick **Accept the Room Analyzer**,
   save, and click **Copy key**.
2. In Room Analyzer, open **Settings** (⌘,).
3. Enter the Backstage address, for example `192.168.1.100:8080`.
4. Paste the key.
5. Give the Mac a name Backstage will show (for example "FOH Mac"), then click **Save**.
6. The **Backstage** panel says *Sending to …* and the menu bar dot turns green. Backstage
   shows *Receiving from FOH Mac*.

If it can't connect, the Backstage panel says why: wrong address, can't reach the network, or
the key was turned down. It keeps trying by itself: after 1, 2, 4, 8 and 16 seconds, then every
30 seconds.

**Open Room Analyzer at login** (in Settings) starts it whenever the FOH Mac starts.

## Safeguards

- **No uncalibrated numbers in Backstage.** Until this input is calibrated, the dB levels go
  to Backstage as empty, never as a guess. Front of House says **Not calibrated** and explains
  what to do. The spectrum's shape still shows, in dBFS and labelled "not calibrated", so you can
  check the mic is working before you have a calibrator (this needs Backstage 0.24 or later).
  The menu bar says **Not calibrated** too.
- **A calibration belongs to one input.** It's saved with the interface and channel. Choose a
  different one and a red banner says the calibration is for another input, and levels stop
  going to Backstage until you calibrate it.
- **Loud when the input disappears.** If the interface is unplugged or stops, a red banner
  says so, the menu bar dot turns red, and nothing is sent, so Backstage shows the analyzer
  offline after 3 seconds rather than a frozen number. Plug it back in and it starts again.
- **No restart loops.** macOS sends "configuration changed" notices for all sorts of reasons,
  including right after an input starts. Room Analyzer restarts the input only if it really
  stopped or its rate or channels changed, and keeps the averages and any calibration in progress
  across a restart. If an input restarts more than 5 times in 10 seconds, it stops and says so
  rather than looping.
- **Sample rate changes are shown.** It asks the interface for 48 kHz and shows the rate
  it actually got. If something else changes the rate, a banner says so and the meter follows.
- **Clipping is shown everywhere:** the CLIP light, a red banner, and the `clip` flag sent
  to Backstage. You can't calibrate while the input is clipping.
- **Measuring never slows the audio.** The input is read with Core Audio's HAL input unit
  (input only, so the Mac's output is never touched), and its callback only copies the chosen
  channel into a lock-free buffer. All filtering, FFTs and sending happen on a separate queue. If that queue ever falls
  behind, the Input panel shows how many samples were dropped.
- **The setup file is protected.** Settings are plain JSON in
  `~/Library/Application Support/RoomAnalyzer/config.json`, and edits to the file are picked up
  within a second. Every setup that loads or saves cleanly is copied to
  `config.last-good.json`. If `config.json` has a mistake in it, Room Analyzer runs on that copy
  and says so. Before saving over a broken file, it keeps that file as
  `config.unreadable-<date>.json`.
- **The key is in the Keychain**, not in the setup file.

## Troubleshooting

Room Analyzer writes a few notes to the macOS log (subsystem `com.gpproduction.roomanalyzer`):
the input it opened, restarts and why, and once a minute how many samples arrived. To read them:

```bash
log show --last 30m --predicate 'subsystem == "com.gpproduction.roomanalyzer"'
```

Each `./build.sh` signs the app afresh, so macOS asks for microphone permission again after
every build or new version. That's expected: the app isn't signed with an Apple developer ID.

## Trying it without an interface

`ROOMANALYZER_FAKE_INPUT=1` measures a built-in test signal (pink noise with a 1 kHz tone)
instead of an interface, with no microphone permission needed. `ROOMANALYZER_CONFIG_DIR` and
`ROOMANALYZER_KEY` keep a test run away from the real setup and Keychain:

```bash
open -n --env ROOMANALYZER_FAKE_INPUT=1 --env ROOMANALYZER_CONFIG_DIR=/tmp/ra-test --env ROOMANALYZER_KEY=YOUR-KEY "Room Analyzer.app"
```

## How it measures

- **Weighting:** A and C filters are built from the IEC 61672-1 analogue poles by the bilinear
  transform, at whatever sample rate the interface runs. The 12.2 kHz pole is pre-warped at
  10 kHz. The response is within 0.1 dB of the standard up to 2 kHz, within 0.45 dB up to
  10 kHz at 44.1 and 48 kHz, and inside class 1 tolerance to 16 kHz. The tests check this
  with sine tones.
- **Time weighting:** exponential on the squared signal, Fast τ = 0.125 s, Slow τ = 1 s.
  dBFS is referenced so a full-scale sine reads 0 dBFS. dB SPL = dBFS + the calibration offset.
- **Spectrum:**
  - A Hann-windowed FFT of 16384 points (8192 or 32768 in Settings), with 50% overlap.
  - Power is averaged exponentially: Fast 0.3 s, Medium 1 s, Slow 3 s.
  - The mic correction is subtracted per FFT bin, interpolated on a log-frequency axis.
  - Bin power is summed between the IEC 61260-1 base-10 band edges.
  - A band with fewer than 2 FFT bins is too narrow to mean anything. It's left empty in the
    app and sent as `null`. This only happens at the very bottom with an 8192 FFT.
- **Protocol:** `hello` every 5 s and `frame` ten times a second, as in Backstage's
  `docs/ROOM-ANALYZER-PLAN.md`, over `ws://<backstage>:8080/ws/analyzer` with the header
  `x-analyzer-key`.
