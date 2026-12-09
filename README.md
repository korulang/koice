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

KOICE itself listens for **Ctrl+Option+Space** as hold-to-talk and
**Ctrl+Option+Q** to quit.

For a bottom-left **FN+Shift** chord, use Karabiner-Elements to emit
Ctrl+Option+Space. The working shape is `simultaneous`, not a one-directional
modifier match, so either key order forms the same chord:

```json
{
  "type": "basic",
  "from": {
    "simultaneous": [
      { "key_code": "fn" },
      { "key_code": "left_shift" }
    ],
    "simultaneous_options": {
      "detect_key_down_uninterruptedly": true,
      "key_down_order": "insensitive",
      "key_up_order": "insensitive",
      "key_up_when": "any"
    },
    "modifiers": { "optional": ["any"] }
  },
  "parameters": {
    "basic.simultaneous_threshold_milliseconds": 500
  },
  "to": [
    {
      "key_code": "spacebar",
      "modifiers": ["left_control", "left_option"]
    }
  ]
}
```

Two macOS/Karabiner details matter:

- Karabiner's user-space `Karabiner-Core-Service` and
  `karabiner_console_user_server` agents must be running; the root daemon alone
  does not apply the user configuration.
- The keyboard device must not be ignored in the selected Karabiner profile.

When the simultaneous rule matches, FN is consumed as part of the chord rather
than falling through to macOS's globe-key action.

## Runtime files

The application reads these files fresh where applicable:

- `~/.config/koice/rewrite.json` — optional OpenRouter authorization/model
- `~/.config/koice/mode.txt` — rewrite work mode, written by the tray menu
- `~/.config/koice/engine.txt` — `whistle`, `nano`, or `both`
- `dict.txt` — newline-separated vocabulary biasing terms (currently read from the source checkout)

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
