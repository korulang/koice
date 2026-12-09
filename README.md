# KOICE

Native macOS dictation, written in [Koru](https://github.com/korulang/koru).
Hold a chord, talk, text lands at your cursor.

One `.k` application file. On-device inference. No Electron, no Python runtime —
the product is the toolchain's showcase.

## Stack

| Layer | Piece |
|---|---|
| Language | [koru](https://github.com/korulang/koru) (`koruc`) |
| Platform | [oshun](https://github.com/korulang/oshun) — AppKit, Carbon hotkeys, Metal overlay, CoreAudio, NSPasteboard |
| Inference | [koru-libs](https://github.com/korulang/koru-libs) `stt` — Cactus Whistle through `libneedle.dylib`, Cohere Nano through `libcohere.dylib` |
| Rewrite | Optional OpenRouter cleanup pass through `koru/ai` + `koru/curl` |

## Build and install

Clone the repos side by side:

    git clone https://github.com/korulang/koru
    git clone https://github.com/korulang/koru-libs
    git clone https://github.com/korulang/oshun
    git clone https://github.com/korulang/koice

The runtime expects the native speech libraries under `~/.local/lib` and the
model artifacts under `~/.cache` as described by `koru-libs/stt`. Then:

    cd koice/app
    ./install.sh

`install.sh` builds with `koruc build koice.k`, installs into
`$HOME/Applications/KOICE.app`, and signs with the stable local identity
`KOICE Local Signing` so macOS privacy grants survive rebuilds. Override the
install location or identity when needed:

    KOICE_APP=/Applications/KOICE.app KOICE_SIGNING_IDENTITY="My Identity" ./install.sh

## Hotkey

KOICE listens directly for **FN+Shift** as hold-to-talk through oshun's
modifier-chord watcher. Either key-down order forms the chord; releasing either
side ends it. **Ctrl+Option+Q** quits.

No Karabiner translation layer is required. Modifier-only chords are not Carbon
hotkeys, so KOICE watches the modifier state instead of asking another tool to
synthesize a conventional hotkey. Karabiner experiments from earlier builds are
legacy setup, not the current architecture.

## Runtime files

The application reads these files fresh where applicable:

- `~/.config/koice/rewrite.json` — optional OpenRouter authorization/model
- `~/.config/koice/mode.txt` — rewrite work mode, written by the tray menu
- `~/.config/koice/engine.txt` — `whistle`, `nano`, or `both`
- `dict.txt` — newline-separated user lexicon terms (currently read from the source checkout); plain lines are canonical-only, while `Canonical | alias, alias` declares exact mishearings such as `KOICE | Cois, Coise`

Absent rewrite configuration is not fatal: dictation falls back to the raw
transcript. That fallback is deliberate; words landing at the cursor is the
contract.

## Permissions

KOICE needs Microphone permission for capture and Accessibility/Input
Monitoring for the synthetic Cmd+V paste. Use the stable signing identity —
ad-hoc signing changes the cdhash and silently invalidates those grants.

## How it works

`app/koice.k` is the application. `host.run` idles on a Carbon hotkey ring;
press-down drains idle ambient audio, shows a borderless Metal pill, and enters
a nested `frames` pump drawing live RMS. Release hides the pill, converts the
captured audio, transcribes through `koru/stt`, optionally rewrites the text,
and pastes through NSPasteboard + CGEvent. OS glue lives behind `.kz`
obligation boundaries in oshun; speech FFI lives in `koru-libs/stt`.

## Known local-build caveats

`app/koice.k` still contains Lars-local absolute paths for the config files,
dictionary, rpath, and model artifacts. Tilde strings would not solve this —
they are runtime paths, not shell expansions — so the real fix is a small
runtime home/environment path surface rather than more textual constants.
`rewrite/smoke.k` carries the same local config path.

## Roadmap

- Portable runtime paths for config, dictionary, and models
- `surface` backend abstraction (challenge: extract the Metal concretization)
- Resident-agent packaging and first-run setup
