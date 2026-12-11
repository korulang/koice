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
