# KOICE — the ideal dictation experience

Read-many, write-rarely. Two clocks apply here: this scene is slow and
sticky; the existing implementation is fast and live. Scouts receive the
ideal-user shape, never this file as a substitute for judging the product in
use. The scene condenses from the membrane and is tended only when a durable
belief about the product moves.

This is the north-star artifact KOICE gaps close against. It describes the
experience as it should feel and the oracle that can say no. Implementation
notes belong elsewhere; this file is allowed to demand things the current
system does not yet do.

The initial numeric bars are deliberately small and human-perceptual. They are
starting gates, not sacred constants: tighten them when the real system proves
it can live there.

## North star

**Speak naturally. Text lands exactly where the cursor is, exactly once, with
no keyboard residue, no clipboard damage, no wrong microphone, and no need to
think about the machine.**

KOICE is a hold-to-talk instrument, not a voice-controlled application. It
must disappear until the chord is held; while held, it must capture honestly;
when released, it must finish the input transaction cleanly and get out of
the way.

## Invariants

### 1. The chord never invents itself

FN+Shift means FN+Shift. Shift alone, arrows, selection, navigation-layer
use, fast typing, and release-order sloppiness must never start or extend a
dictation.

- Holding FN+Shift in either key-down order starts dictation.
- Releasing either side ends that dictation.
- Once ended, tapping Shift alone does not reopen the pill or restart capture.
- Shift+arrow selection and ordinary cursor movement never trigger capture.
- The chord does not delay, reorder, eat, duplicate, or transform ordinary
  keyboard input.

### 2. Capture belongs to the held interval

The recording starts when the user intends to speak and ends when they finish.
It must neither replay the room nor clip the edges of speech.

- No stale ambient audio from before key-down enters the transcript.
- Speech beginning immediately after key-down is not clipped.
- Speech ending immediately before key-up is not clipped.
- One hold produces one transcription result; never zero for a real utterance,
  never two concatenated copies.

### 3. The microphone follows the user's actual input choice

KOICE listens to the input device the user expects, not merely the device that
happened to be default when the process started.

- If the default input changes, the next dictation uses the new default.
- If a soundcard is unplugged, KOICE fails or falls back loudly according to
  the user's chosen policy — never silently records the wrong device.
- If the soundcard is plugged back in, the next dictation uses it again without
  restarting KOICE.
- Capture recovers without corrupting in-flight audio or leaking the old audio
  unit.

### 4. Paste is a serialized transaction

The transcript enters the target application as one clean input transaction.
Synthetic paste may not interleave with still-held physical keys or with the
user's next keystroke.

- Text lands exactly once at the cursor that was active when paste began.
- No fragments are typed through the keyboard path as stray key events.
- No arrows, Shift, FN, Control, Option, Command, or globe state alter the
  meaning of the synthetic paste.
- Paste does not move the cursor unless the pasted text itself moves it.
- If the transaction cannot be completed cleanly, KOICE says so; it does not
  silently paste partial or stale content.

### 5. The clipboard is borrowed, never owned

KOICE may use the clipboard as transport, but the user's clipboard is not a
casualty of dictation.

- The pre-dictation clipboard is restored after the target consumes the paste.
- Restore is driven by consumption or a proven-safe boundary, not blind hope.
- A failed paste never leaves the transcript replacing the user's clipboard.
- Rich clipboard contents survive the borrow as faithfully as the platform
  allows.

### 6. The rewrite pass is optional and accountable

Rewrite improves text only when it is available and appropriate. Dictation's
first contract is that the user's words land.

- Missing rewrite configuration or network failure yields the raw transcript,
  not silence.
- Rewrite may repair obvious transcription noise but may not change the user's
  meaning, register, technical tokens, or intent.
- Engine and mode selection are explicit, inspectable, and sticky until changed.
- The transcript path is observable enough to distinguish raw transcription,
  rewrite output, paste failure, and success.

### 7. The pill tells the truth

The overlay is a small receipt, not decoration.

- Key-down makes capture state visible promptly.
- The waveform reflects live input from the selected device.
- Key-up hides capture state promptly.
- If capture is not actually live, the pill must not present a healthy
  waveform as if it were.

## Acceptance oracle — v0.1 bars

A release candidate passes all of these. "Automatable" means the check has a
real machine seam; "HITL" means a structured human-driven run is acceptable
until the seam exists.

| Gate | Bar | Surface |
|---|---|---|
| Cold start | First dictation contains no pre-key-down room audio | automatable once mic drain can be inspected |
| Prompt pill | Key-down to visible pill: under 100 ms median | measurable from input timestamp to first visible frame |
| Shift isolation | 50 Shift taps after paste: zero pill openings, zero capture starts | HITL until modifier edges are scriptable |
| Arrow isolation | 50 Shift+arrow selection operations: zero triggers, zero altered selection behavior | HITL until input replay exists |
| Paste neutrality | Dictate while continuing to touch arrows/modifiers: exact text once, no stray characters, no cursor jump | HITL initially; should become replayable |
| Clipboard restoration | Seeded plain/rich clipboard is intact after paste restoration boundary | automatable for pasteboard contents |
| Paste failure honesty | With paste permission revoked, no partial paste and a visible/logged refusal | HITL/TCC state dependent |
| Input hot-swap | Unplug soundcard, replug it, next dictation uses the expected input without restarting KOICE | HITL until CoreAudio device notifications are testable |
| Edge capture | Speech starting within 100 ms of key-down and ending within 100 ms of key-up is preserved | measured with recorded audio fixture when capture seam exists |
| Rewrite outage | With OpenRouter unreachable, raw transcript still pastes | automatable by network failure injection |
| Long hold | Ring capacity overflow keeps the most recent speech rather than freezing capture | automatable at ring seam |

## Explicit non-goals for the ideal core

- Always-listening wake words.
- Editing by voice command.
- Cloud-first transcription.
- A settings application before the core input transaction is trustworthy.
- Hiding failure behind retries that can duplicate user text.

## Builder and participant requirements

KOICE currently runs only on macOS, but that is a starting constraint, not the
end goal. Koru and its adjacent libraries are meant to be cross-platform. A
participant who wants to build or port KOICE needs to understand which layers
are load-bearing:

- **Build host:** macOS with `koruc`, the sibling `koru`, `koru-libs`, and
  `oshun` checkouts, plus the native speech libraries and model artifacts
  required by `koru-libs/stt`.
- **Runtime host:** macOS AppKit, CoreAudio/AUHAL, NSPasteboard, CGEvent,
  Accessibility/TCC, and a Metal-capable overlay path.
- **Required participant knowledge:** no one needs to know the whole system,
  but every participant must know which boundary they are standing at —
  application flow in `app/koice.k`, macOS host surface in oshun, speech
  engines in `koru-libs/stt`, or language/toolchain behavior in koru.
- **Portability seam:** Linux or Windows support is a destination, not an
  exception — a port of the host surface behind the same obligations —
  capture, overlay, modifier chord, paste, clipboard custody, and permission
  honesty. A port that loses those invariants is not KOICE.
- **Downstream help wanted:** packaging, signing/notarization, first-run
  onboarding, input-device recovery, paste serialization, installer/download
  flow, support diagnostics, and eventually platform ports are all legitimate
  participation surfaces. They are not secondary work; they are how the core
  becomes usable by other people.

## Current known gaps

These are hypotheses to measure, not verdicts:

- The mic binds once at startup instead of following default-input changes.
- Paste restoration is time-delayed rather than consumption-aware.
- Synthetic Cmd+V can interleave with live physical modifier/keyboard state.
- Modifier-chord edge detection needs a Shift/arrow isolation pass before it
  can be trusted.
- Karabiner documentation and configuration drifted after the direct
  modifier-chord watcher landed.

## Tending log

- 2026-12-09 — Initial scene drafted after the FN+Shift, paste-interleaving,
  and input-hot-swap failures became visible in real use.
