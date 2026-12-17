# Naada

Naada is a small, self-contained macOS app that records the audio of one open
application — or your microphone, or both — into an MP3 file, without
interrupting or rerouting the sound you hear.

Nothing starts by itself: pick a source and a folder, then click **Record**.

![Naada window in English](docs/images/naada-en.png)

## Modes

| Mode | What is captured |
|---|---|
| Application only | The chosen application, through a private Core Audio process tap. Every other app, and the system output, is untouched. |
| Microphone only | The chosen input, or the system default input. No application audio. |
| Application and microphone | Both streams, mixed into a single MP3. |

In every mode the sound stays audible: Naada never mutes the captured
application and never changes the volume, the routing or the default output
device. Naada excludes its own audio from the capture.

## Permissions

Naada requests nothing at launch. No capture device is opened and no permission
dialog appears before you click **Record**.

- **System audio recording** — the first time you record an application, macOS
  may ask to allow it. Core Audio process taps need that authorization; the
  dialog is the audio-only one. Naada never captures images, windows or screen
  content.
- **Microphone** — requested only when a microphone is selected, and only after
  the click on **Record**. Application-only recordings never ask for it.

The app declares a single entitlement, `com.apple.security.device.audio-input`,
required for the microphone under the hardened runtime. It has no account and
no telemetry; files are written to the folder you choose, or to a per-app
temporary cache folder when no folder is chosen. The only network request is the
optional API output you configure yourself, and it sends nothing but the
finished MP3 to that one address.

## Language

English and French, selected automatically from the system language. Any other
system language falls back to English.

## Requirements

- macOS 14.2 or later (Core Audio process taps).
- Xcode, not only the command-line tools: the build compiles the Icon Composer
  icon with `xcrun actool`. Swift 5.9 or later.

## Build

```bash
git clone https://github.com/Smax2k/naada.git
cd naada
./scripts/build.sh          # produces ./Naada.app
open ./Naada.app
```

`./scripts/build.sh` assembles the bundle, compiles the icon, then signs it. It
requires the *Developer ID Application* certificate of team `BG55CF653X`; without
it the script stops with an explicit message and produces no bundle.

## Installation

Drag `Naada.app` into `/Applications`. Naada is a standard, self-contained app
bundle: no installer, no helper, no background service.

## Signature, notarization and Gatekeeper

Each build is signed **Developer ID Application** (team `BG55CF653X`) with the
hardened runtime and a secure timestamp, and its designated requirement is
pinned to the bundle identifier and the team — not to the CDHash — so rebuilding
keeps the same code requirement.

The **release DMG is notarized by Apple and carries a stapled ticket**, and so
does the `Naada.app` inside it. A copy downloaded from the internet carries the
quarantine flag, and Gatekeeper accepts it on first launch without any dialog,
even on a Mac that is offline: macOS reads the ticket from the disk image and
from the app bundle instead of asking Apple about the build.

A bundle you assemble yourself with `./scripts/build.sh` is signed the same way
but is **not notarized** — that is the local development path, and a locally
built app carries no quarantine flag, so Gatekeeper has nothing to assess.

If a copy is ever refused, the supported fix is the per-app flow: open the app
once, dismiss the dialog, then go to **System Settings → Privacy & Security**,
scroll to the Security section, click **Open Anyway** next to Naada and
authenticate. Never disable Gatekeeper system-wide, remove the quarantine
attribute, or run the app as root; if that button does not appear, rebuild the
app locally rather than weakening the system.

The notarization submissions, their identifiers and the stapling checks are
recorded in [`docs/NOTARISATION.md`](docs/NOTARISATION.md).

## Usage

1. Choose an **application**, a **microphone**, or both.
2. Optionally choose an **output folder** (`Choose…`). The last folder is
   remembered; **Clear** forgets it without deleting anything on disk.
3. Adjust the **session title** (it defaults to the application name).
4. Paste an **API output** URL if each finished MP3 should also be sent there
   (`PUT`); leave the field empty to disable it. No destination is required to
   start: without a folder, the MP3 goes to the app's temporary cache folder.
5. Click **Record**, then **Stop**.

Presets keep a source, title, folder and API output together for repeat
sessions. A preset stores only a flag for its API output: the reception URL
lives in the Keychain, one item per preset (`preset-<preset id>`), never in
preferences or in the preset JSON. Applying a preset without an API output
keeps the current one, just as a preset without a folder keeps the current
folder.

A preset can also be **scheduled** (`⋯` › **Schedule…**): a start time, a stop
time and the days of the week. While Naada is open, at the start time it applies
the preset and starts recording, then stops on its own at the stop time; a stop
earlier than the start falls on the next day. If the source application is not
open yet, Naada waits for it until the stop time. Opening Naada or waking the Mac
during the window starts the recording at once. A session stopped by hand is not
restarted, a session that begins while another recording runs is skipped, and
only scheduled recordings stop automatically. The main window shows the next
scheduled start. Naada does not keep the Mac awake.

The state comes from the capture engine: `Ready`, `Preparing`, `Recording`,
`Finalizing`, `Error`. The timer runs only while capturing and freezes when you
stop.

## Output files

Name: `YYYY MM DD <session title>.mp3`

```text
2026 11 12 Meeting.mp3
2026 11 12 Meeting (2).mp3
2026 11 12 Workshop - Q&A - episode 2.mp3
```

- `/` and `:` in the title become `-`; control characters and repeated spaces
  are normalized.
- A collision adds ` (2)`, ` (3)`, and so on **before** the extension. An
  existing file is never overwritten: creation uses `O_CREAT | O_EXCL`.
- **MP3 quality** in the main window offers four levels, a mono/stereo
  switch, and an estimated size for one hour and 90 minutes. Presets save
  both settings; older presets keep the original 192 kbit/s stereo format.
- Audio is MPEG-1 Layer III at 48 kHz, encoded by the built-in Shine encoder.
  Mono averages the left and right channels before encoding. The selected
  format applies to new recordings only; API output sends the resulting MP3
  unchanged.
- No ID3 tag is written: the file name carries the date and the session title.
- With no output folder, the MP3 is written to the app's own folder under the
  user's `Caches` directory. Whatever the API output does, the card always
  offers **Save a copy…**, which writes a copy wherever you want (MP3, native
  overwrite confirmation) and never moves or deletes the original. A temporary
  file is removed only when it already exists elsewhere (successful send or
  saved copy) **and** the next recording starts; otherwise it is kept. If an
  unsaved temporary file is still there, starting a new recording first asks:
  **Save a copy…**, **Start anyway** (the file stays on disk) or **Cancel**.
  Files in a folder you chose are never removed.

## API output

Optional. Leave the field empty to disable it; with an address set, each
finalized MP3 is also sent there. With an output folder chosen, the file always
stays there and no upload ever removes or moves it. Without a folder, the MP3 is
written to the app's temporary cache folder: a failed send keeps it there, names
that folder, and offers **Retry**; a successful send still leaves it in place so
**Save a copy…** and **Show in Finder** keep working. It is removed only at the
start of the next recording, once it exists elsewhere.

- `PUT` the address you paste, with the MP3 bytes streamed from disk as the
  body, `Content-Type: audio/mpeg`, and `X-Naada-Title`, `X-Naada-Filename`
  (percent-encoded UTF-8) and `X-Naada-Duration` (whole seconds, when known).
- Only `https` is accepted, with a host; `http` is allowed for `localhost` and
  `127.0.0.1` tests.
- The address may contain a token, so it is kept in the macOS Keychain as a
  generic password — never in preferences or in a preset, and never logged.
  A preset that carries an API output has its own Keychain item
  (`preset-<preset id>`); the preset JSON only records `hasAPIOutput`.
- `201` means sent; `404` is an unknown or revoked link, `413` a file over
  100 MB, `415` a refused format, and any other answer or a network failure
  shows a **Retry** button. A failed send keeps the local file.

## Tests

```bash
./scripts/test.sh     # pure unit tests, no device, no capture
./scripts/check.sh    # tests + release build + audio path, signature and icon checks
```

The tests cover file naming and collisions without overwriting, preservation of
an existing file's bytes, the simulated state machine and its frozen timer, the
API output contract (URL validation, `PUT` headers, status mapping, and the
Keychain-backed setting through a fake store), and encoding a synthetic PCM
buffer to MP3 that is then decoded back by Core Audio — all without any real
capture. `check.sh` additionally verifies the static audio path (no screen
capture, private tap, audio authorization strings, minimum macOS 14.2), the
localization parities, the Developer ID signature and the compiled icon; it
needs the signing certificate.

## Release

```bash
./scripts/dmg.sh                # build, then write dist/Naada.dmg
./scripts/dmg.sh --no-build     # package the existing ./Naada.app
```

The disk image is named `Naada`, contains only `Naada.app` and a link to
`/Applications`, and is written to `dist/Naada.dmg`. `scripts/dmg.sh` signs the
bundle, not the disk image, and does not submit anything to Apple: notarizing
the DMG, stapling the ticket into the image and into the app, then replacing the
release asset is a separate, manual step documented in
[`docs/NOTARISATION.md`](docs/NOTARISATION.md). The DMG attached to the GitHub
release has been through it.

## Project layout

| Path | Content |
|---|---|
| `Sources/Naada` | SwiftUI app: window, capture engine, catalogues, upload service. |
| `Sources/NaadaCore` | Pure, tested logic: naming, exclusive creation, clock, MP3 writer, PCM mix, API output contract. |
| `Sources/CShine` | The Shine MP3 encoder, compiled statically. |
| `Tests/NaadaCoreTests` | Unit tests, no device and no capture. |
| `packaging` | `Info.plist`, entitlements, icon, `en`/`fr` localization tables. |
| `scripts` | `build.sh`, `test.sh`, `check.sh`, `dmg.sh`, audio proof harness. |
| `docs` | Design, verification log, notarization notes. |

## Documentation

- [`docs/DESIGN.md`](docs/DESIGN.md) — architecture, capture path, state machine, limits.
- [`docs/VERIFICATION.md`](docs/VERIFICATION.md) — what is proven, what remains unverified.
- [`docs/NOTARISATION.md`](docs/NOTARISATION.md) — notarization notes.
- [`CREDITS.md`](CREDITS.md) — MP3 encoder and license.

## Out of scope

Scheduling, audio editing, publishing to other services, accounts,
synchronization. Beyond the optional API output, Naada does not go online.

## License

The Shine encoder is under the GNU LGPL-2 and is linked statically into
`Naada.app`; redistributing the bundle must follow that license — the
corresponding source is this repository. See [`CREDITS.md`](CREDITS.md).
