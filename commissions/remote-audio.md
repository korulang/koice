# Commission — Siri Remote audio capture for KOICE, KOICE-local

Opened 2026-12-11. Implementation, runnable cold. Lars's ruling: this
work is KOICE-local — nothing lands in Omni, no bridge entanglement,
no virtual audio device. The pipeline feeds KOICE's dictation directly.

## The ask

KOICE captures voice from the Siri Remote's own microphone — hold the
mic button, speak into the remote itself, transcription lands. The
desk microphone leaves the loop entirely.

## What is proven and documented (oshun fragment
`frag-siri-remote-mic-needs-non-apple-ble`, 2026-10-23, read it first)

- The remote STREAMS Opus audio whenever its mic button is held —
  host-activated by macOS's own HOGP stack inside bluetoothd, no
  userland activation needed or possible. Reports are `0xFA` frames:
  seq u16, opus_len, CELT WB 20ms mono, on ATT handle 0x0035.
- IOHID hides these reports from user space (they route to
  `AppleEmbeddedBluetoothAudio`) — but they exist on the HCI wire.
  GoatRemote decoded them for five sessions on this machine, so the
  stream is real, not theoretical. GoatRemote itself is now
  irrelevant: its virtual device is dead and it was never the plan.
- The write/activate path is measured dead (IOHIDDeviceSetReport
  0/256, forged CB writes die at kCBMsgArgResult 902, DriverKit dead
  on AMFI) — do not re-litigate it. Read-only snooping is the path.
- Wire format reference: `azais-corentin/siri-remote` (documented).

## The pipeline to build

1. **Capture**: Bluetooth logging mobileconfig enables deep HCI
   tracing (artifact exists: `oshun/canvas/tests/omni.hci-capture.plist`).
   Apple's `packetlogger` (Additional Tools for Xcode) streams live
   HCI as text/binary — requires root for live capture.
2. **Reassembly**: ACL → L2CAP → ATT reassembly, filter for the
   remote's connection, extract `0xFA` audio reports. ~300 lines by
   the fragment's estimate.
3. **Decode**: libopus → PCM, 16kHz mono — which is EXACTLY what
   needle consumes. No resampling needed; the remote's audio format
   is the transcription pipeline's native diet.
4. **Delivery**: the helper runs root-scoped, writes PCM into a
   socket or shm ring. KOICE reads it as an alternative capture
   source — alongside AUHAL, not replacing it; source selection is
   the device-pinning work already half-landed in oshun's mic.start.

## Constraints

- KOICE-local: nothing in omni/, nothing bridge-shaped. The helper
  is a dumb PCM faucet; KOICE is the only consumer.
- No GoatRemote dependency, no virtual audio device, no asking the
  OS for the stream — snooping is read-only by design.
- Root requirement is honest friction: the helper needs it for live
  packetlogger capture; KOICE itself stays unprivileged.
- Buttons are already solved: KOICE's IOHID seize owns the remote's
  HID plane; this commission adds only the audio plane, and the two
  must not interfere — verify the seize doesn't disturb the stream.

## Oracle

Hold the mic button on the remote, speak, release — transcription
lands in the focused app, with the AKG physically unplugged and the
onboard mic ruled out (mute it or cover it — the onboard mic is
absurdly sensitive, measured this session, so the elimination must
be explicit). The receipt is a clean transcript of a whisper spoken
into the remote from across the room.

## Standing context

- KOICE pipeline: capture 16k f32le → needle.transcribe → rewrite →
  paste. Audio plane slots in at the first arrow only.
- `/tmp/whichmic` (swift tool, rebuildable from this session's
  transcript) names the default input device — useful for
  elimination bookkeeping during testing.


## BREAKTHROUGH — 2026-12-11, same day: the pipeline is LIVE

Validated end-to-end with the October artifacts, no new code:

- Root capture (`omni_mic_capture.sh`, correct binary at
  `PacketLogger.app/Contents/Resources/packetlogger` — NOT MacOS/)
  writes raw nhdr HCI to /tmp/omni_hci_capture.txt. Wire confirmed
  live TODAY: ATT notifications on handle 0x36, seq incrementing,
  device serial C08PGGDL2330 — same remote as October.
- `siri_mic_bridge` retroactively decoded the capture: 127 opus
  frames, 2.54s of 48kHz s16le PCM, real audio energy (rms 2444).
- Played back through afplay: Lars heard his own voice. THE REMOTE
  IS A MICROPHONE — proven, not inferred.
- The Bluetooth logging profile IS installed
  (com.goatremote.bluetooth.logging — GoatRemote installed it; the
  capture depends on it but not on GoatRemote itself).
- Dead ends of the day, for the record: GUI-binary invocation
  (MacOS/packetlogger) produces silence in every mode; invented flag
  shapes (-i/-o) silently idle; two concurrent captures contend.

## What remains (the real work, in order)

1. Live plumbing: tail -f the capture into the bridge for
   continuous PCM (the omni_mic_daemon.sh design already exists).
2. Transcription validation: resample 48k s16le -> 16k f32le, feed
   needle, confirm remote audio transcribes cleanly.
3. KOICE integration: capture-mode selection so mic.read can drain
   the remote PCM path instead of AUHAL — gated on the device-pinning
   work already half-landed in oshun's mic.start.
4. Permanent shape: launchd root daemon for capture (one-time sudo),
   KOICE unprivileged forever after.


## PROOF — 2026-12-11 evening: the decisive unplug test

AKG physically unplugged. Lars dictated from the kitchen and the
bedroom, far from the desk — transcription landed clean and complete.
The remote IS the microphone: proven by physical elimination, not
inference. Pill waveform does not react (it reads the AUHAL ring —
cosmetic debt, owed fix). Release-to-text lag is the known cost of
transcribe-at-release; streaming transcription (needle stream.process,
proven October at 15-40ms per chunk) is the required product shape —
Lars's ruling: instant or dead.

### Integration already landed this session

- oshun: remote.mark/remote.read host verbs (faucet offset tracking,
  48k s16 -> 16k f32 via max-quality AudioConverter, stream-quiet
  drain 500ms/5s cap).
- koice: remote mic button wired to the faucet; keyboard hotkey
  remains on AUHAL. Committed both repos.
- Residency gaps: capture daemon is manual sudo packetlogger; faucet
  pipeline is a shell tail|bridge; both need launchd permanence.


## NEXT — streaming integration design (the instant-or-dead work)

needle exposes exactly the needed surface (koru-libs/needle/index.kz):
- `stream.process(eng, pcm, language, keywords)` — push ~1s chunk of
  16kHz mono f32le, returns JSON with committed text + unconfirmed
  tail, measured 15-40ms per 0.5s chunk in October.
- `stream.stop(eng)` — drains the tail after the last chunk.
- One-shot `transcribe` is what koice.k uses today at release — the
  source of the lag Lars ruled live-or-die.

Target shape for the remote path:
1. button-down: remote.mark + begin streaming session.
2. while held (frames pump iterations): drain faucet in small chunks
   via remote.read (small max) -> stream.process each non-empty read.
   Committed text accumulates Koru-side. Key question to resolve: how
   periodic work hooks into the frames pump in koice.k — inspect
   whether a per-frame/tick arm exists or the pump allows chained
   idle work; the view-render cycle is the natural hook.
3. button-up: final remote.read drain (stream-quiet logic still
   applies — pipeline latency outlives release) -> process remaining
   chunks -> stream.stop -> assemble full text -> rewrite -> paste.
   Cost at release = tail only, not the whole utterance.
4. Chunk sizing: needle wants ~1s chunks (16000 samples); smaller
   chunks harm commit quality per the October notes — accumulate
   faucet bytes into 1s pieces before process calls.

Pill truth (coexisting planes): pill waveform currently reads the
AUHAL ring always. When the remote path drives, the waveform should
read faucet energy — simplest honest form: compute RMS of drained
remote chunks Koru-side or expose level from host. Both input planes
(AKG hotkey, remote button) stay first-class — Lars's ruling.


## Implementation notes — dictate.k analysis (2026-12-11)

oshun/host/tests/dictate.k (70 lines) is the structural template for
the summon loop: engine+mic+accumulator minted at top level, borrowed
inside arms, overlay minted/discharged per press, nested frames pump
per press, `| done` continuation runs after pump exit. BUT: its
header describes stream.process accumulation while the code itself
uses one-shot transcribe at release — the streaming accumulation
shape is documented but NOT instantiated anywhere. No template exists
for the per-frame drain; it must be built.

Open implementation questions for the koice.k streaming rework:
1. Per-frame drain inside `! frame f`: remote.read with small max,
   stream.process on non-empty reads. Feasible — frame arm already
   chains mic.level calls, same shape.
2. State across frames: capture-active flag + accumulated committed
   text. The accumulator pattern (minted top-level, borrowed) is
   documented in dictate.k's header; string.make/<*String> ctors exist
   per the KORU031 notes in oshun AGENTS.md.
3. Activation edge: remote capture active only between button-4 down
   and up — the flag flips in the remote-button arms.
4. Chunk sizing: needle wants ~1s (16000 samples); frames pump at
   display rate drains ~260-270 samples/frame at 16kHz — must batch
   accumulate to ~1s before process, or process smaller chunks and
   accept commit-quality cost (measure first — 0.5s chunks were the
   October verification granularity).
5. Tail reality: the remote stops streaming AT release — post-release
   audio physically does not exist. The stream-quiet drain captures
   everything up to release; what feels like cutoff is the user
   releasing mid-word. Streaming mitigates perceptually because text
   materializes progressively during the press.
6. Pill truth: compute RMS of drained remote chunks and feed the
   waveform bars instead of mic.level when remote capture is active.


## HANDOFF — 2026-12-11 end of session, everything a fresh session needs

### What is PROVEN and committed (do not re-verify)

- Remote-mic dictation works end-to-end: kitchen/bedroom, AKG
  physically unplugged, clean transcriptions pasted. This is fact.
- oshun committed: remote.mark/remote.read host verbs (faucet offset,
  max-quality AudioConverter 48k s16 -> 16k f32, stream-quiet drain
  500ms quiet / 5s cap).
- koice committed: remote button reads faucet; hotkey stays on AUHAL.
- siri_mic_bridge committed: flush-per-frame + `--follow <path>` mode
  (tail -f into pipe is block-buffered stdio — the latency thief;
  short presses never even emerged through it).
- Follow mode VERIFIED mechanically: injection test decoded 19200
  bytes from appended audio lines on a user-owned copy.

### The live debugging state (where the session ended)

- Packetlogger capture: fresh root instance running (pid varies),
  writing /tmp/omni_hci_capture.txt via omni_mic_capture.sh.
- Follow bridge: `siri_mic_bridge C08PGGDL2330 0x36 --follow
  /tmp/omni_hci_capture.txt >> /tmp/remote_mic_faucet.pcm` running.
- KOICE running with logging (`open --stdout /tmp/koice.log`).

### THE OPEN PROBLEM — audio flow is conditional, mechanism unknown

Timeline evidence: audio frames flowed reliably earlier in the day
(GoatRemote was running). After a capture restart storm (zombie
packetlogger with wrong flags contended for the HCI interface —
lesson: always `sudo pkill -9 -f packetlogger` before restarting),
audio stopped entirely. 150 frames appeared in ONE window immediately
after launching GoatRemote — then nothing since. Hypothesis ranking:
1. GoatRemote (NOT macOS HOGP as the membrane fragment claims)
   subscribes the remote's audio CCCD — and perhaps only when it sees
   the remote CONNECT. Test: toggle Bluetooth off/on with GoatRemote
   running, then press — the untested decisive experiment.
2. The audio subscription is fragile/expiring in some other way.
KEY CORRECTION CANDIDATE for frag-siri-remote-mic-needs-non-apple-ble:
the claim that activation is unnecessary because macOS subscribes at
connect is IN DOUBT — today's evidence points at GoatRemote being the
subscriber. If confirmed: either reimplement the subscribe write
ourselves (it IS a simple ATT write IF the remote accepts it from a
connected central — the write path was measured dead for HID reports
but CCCD subscribe is a different operation, possibly untested!) or
accept GoatRemote as infrastructure. THIS IS THE CRITICAL QUESTION.

### Debugging traps already burned (do not re-step)

- Zombie packetloggers contend invisibly — pkill -9 before capture.
- tail -f into pipe = block buffering = seconds of fake latency.
- Bridge buffered stdout until process exit (fixed, committed).
- Measurement windows over chat lag: use the continuous-monitor
  pattern (`/tmp/wire_monitor.log` shape), never synchronized GO.
- stat -f%z is BSD syntax — the devin shell is GNU-ish; use ls -la awk.
- PacketLogger GUI binary in Contents/MacOS is NOT the CLI; the CLI is
  Contents/Resources/packetlogger — `convert -s -f nhdr`.
- Capture device labels: serial C08PGGDL2330 appears once connection
  is known; fresh captures may label by MAC until then.

### Immediate next actions for the fresh session

1. Bluetooth toggle test (Lars, physical) with monitor running —
   settles the GoatRemote-subscription question.
2. If audio flows: verify faucet fills within milliseconds (follow
   bridge now unbuffered), then measure true release-to-paste latency.
3. Then the KOICE-level work already specified: streaming per-frame
   drain (six pinned questions above), pill truth, launchd residency.
4. Rewrite dictionary: 'KOICE' keeps transcribing as 'coys' — the
   rewriter context should know the product name.


## VALIDATED — 2026-12-11 late evening: the product works

Lars, AKG physically unplugged: remote-mic dictation matches the AKG
experience exactly — "perfect... it doesn't need the remote even close
to my face." Pill indicates immediately, latency at parity after the
quiet-window resize (500ms -> 150ms, sized for the unbuffered chain;
Lars's ruling: the button release is the signal, not the polling).

### The day's decisive defect, for the permanent record

zig's stdout File writer ignores O_APPEND — positioned writes from
offset zero. Shell `>>` redirection is a lie for zig writers; PCM was
overwriting the faucet head invisibly for hours while every other
link was blamed. Fixed by direct-append `--out` sink in the bridge.
This belongs in a membrane fragment — it will bite any zig writer
redirected with >> anywhere in the fleet.


## BATONS — pick-up points for the next worker (2026-12-11 final)

State: WORKING PRODUCT at parity with desk mic. Do not regress it.
Everything below is additive hardening, ordered by value.

**Baton 1 — activation permanence.** Streaming dies some time after
connection (bursts at 16:26/16:32/16:58, then silence). Evidence:
zero SEND frames to remote in any capture (packetlogger may not show
LE writes); audio burst correlates with fresh reconnection + GoatRemote
running. Open question: who subscribes the audio CCCD — macOS, or
GoatRemote, and why does it die? Experiments queued: capture a FULL
fresh connection from cold and diff what happens vs a dead period;
test whether GoatRemote quit/restart revives streaming. If a userland
CCCD write suffices, implement our own and dependency dies.

**Baton 2 — daemon residency.** Currently manual: root packetlogger
(omni_mic_capture.sh), follow-bridge with --out, KOICE. Design exists
(launchd plist + daemon scripts in oshun/canvas/tests). One-time sudo
install, then boot-to-dictation with zero manual steps. Include
capture auto-restart: packetlogger goes deaf across bluetooth cycles.

**Baton 3 — quality polish.** Word endings occasionally amputate.
Suspects documented: frame loss on wire (seq discontinuity analysis,
mind the v[2]/v[3] offset), drain timing (150ms quiet window may be
short now that bursts are gone — measure before assuming). Also:
transcription artifacts during slurry/normal speech worth a corpus.

**Baton 4 — streaming transcription (the zero-latency endgame).**
Fully specified in this file already: stream.process during press,
stream.stop at release, six implementation questions pinned. needle
measured 15-40ms/0.5s chunk in October. This makes release latency
vanish entirely and solves Baton 3's tail problem structurally.

**Baton 5 — small truths.** Rewriter should know the product is
'KOICE' not 'coys'. Zombie packetloggers: always pkill -9 before
restart. Zig writers + O_APPEND: never trust shell >> — the fragment
is owed to the membrane.

**Baton 6 — dual-plane capture.** Lars's wish, lower priority:
energy-gated source merge (hotkey=AKG, remote=faucet already wired;
merge would cover mid-sentence handoffs). Design sketched in session;
mixing raw streams comb-filters — energy gate avoids it.


## DIRECTION RULING — 2026-12-11 late night (Lars, binding)

The remote input plane is DONE — "already been fixed." Attention moves
to FRONT-FACING work: the Omni overlay surface. The remap: remote input
as resident infrastructure (not KOICE internals), KOICE merely first
consumer. First increment named: voice-as-command alongside dictation —
same capture chain, different destination. The design conversation owed
before any build: gesture grammar (which remote buttons mean what),
confirmation semantics (eyes-free acknowledgment), cost-of-mistake model
for commands vs text. Omni questions, not KOICE questions.
