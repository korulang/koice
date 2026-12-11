// KOICE — native macOS dictation in Koru, one file:
//   needle.load + mic.start + two hotkey watches -> host.run idles ->
//   Ctrl+Option+Period DOWN drains the mic ring (drop stale ambient),
//   mints an overlay, shows it, runs a nested frames pump -> each frame
//   draws live RMS from the mic ring -> key UP hides, drains the ring
//   into needle.transcribe, extracts "text", pastes at the cursor.
//   Ctrl+Option+Q quits.
//   committed text to the accumulator -> key UP hides -> frames exits ->
//   stream.stop appends its tail -> paste.string pushes the JOIN to the
//   clipboard + Cmd+V -> Ctrl+Option+Q quits.
//
// Engine, mic, and the accumulator are minted at top level and BORROWED
// inside arms — warm across presses. The overlay mints/discharges per
// press inside the arm: no obligation crosses the pump boundary.
//
//   koruc run host/tests/dictate.k

//
// EXPERIMENTAL demo surface, not instrument grammar: d-pad space-switching
// (remote buttons 68/69 -> ctrl+arrow) rides the remote because the demo is
// stunning — it is NOT permanent KOICE vocabulary. The instrument is dictation;
// desktop travel belongs to the future custody-aware HCI layer. If it ever
// collides with a real remote verb, the real verb wins and this goes.
import libs/clay
import libs/ui
import oshun
import libs/host
import std/store
import std/fs
import libs/canvas
import koru/stt
import koru/ai
import koru/curl
import std/io
import std/json
import std/build

std/build:app { name: "KOICE", id: "dev.koru.koice", version: "0.2" }

// Bundle runtime path: `open`/LaunchServices runs with cwd=/, so needle's
// cwd-relative ../vendor rpath can never resolve inside KOICE.app. The
// dylib also lives at ~/.local/lib — an absolute rpath resolves under any
// cwd, and keeps the .app movable (Raycast, /Applications, anywhere).
std/build:requires {
    exe.addRPath(.{ .cwd_relative = "/Users/larsde/.local/lib" });
}

// ---------------------------------------------------------------------------
// rewrite — the Wispr-style cleanup pass. Raw Whistle transcript in, text to
// paste out. Config lives outside the repo (the key is a secret):
//   /Users/larsde/.config/koice/rewrite.json
//   {"authorization": "Bearer sk-or-…", "model": "google/gemini-2.5-flash-lite"}
// Absent config or any transport/API failure hands the raw transcript back —
// dictation's contract is that words land; the log says which arm ran.
// Model picked by rewrite/run.py bake-off (Nov 18): flash-lite won on quality
// at ~510ms med / ~$0.00003 per dictation.
const {
    REWRITE_CFG: "/Users/larsde/.config/koice/rewrite.json"
    MODE_CFG: "/Users/larsde/.config/koice/mode.txt"
    ENGINE_CFG: "/Users/larsde/.config/koice/engine.txt"
    REWRITE_TXT: "/Users/larsde/.config/koice/rewrite.txt"
    REWRITE_URL: "https://openrouter.ai/api/v1/chat/completions"
    FAUCET: "/tmp/remote_mic_faucet.pcm"
    REWRITE_SYSTEM: "You are a dictation post-processor. You receive raw speech-to-text output and return the cleaned text ready to paste at a cursor.\n\nRules:\n- Treat the transcript as acoustically noisy. When the literal transcript is incoherent or clearly unnatural, correct obvious homophones and near-homophones to the simplest coherent intended sentence.\n- Apply a coherence test before changing any word. Read the sentence literally. If it is coherent as written, leave its wording alone: only punctuation, capitalization, and fillers may change. If it is incoherent, meaning it does not say anything a person would plausibly mean, repair it.\n- Incoherent input is the case to be decisive about. A transcript that cannot be understood has not been restored. Ask yourself what the speaker was actually saying, then write that sentence, choosing acoustically plausible words that make it mean something. Words may be re-segmented when the recording ran them together.\n  - 'the board meeting is next to stay' -> 'The board meeting is next Tuesday.'\n  - 'where is this just a plane like local' -> 'Or is this just plain, like local?'\n- Be conservative about coherent input. Never replace a word because a different word would read better, sound more professional, or be more precise. Register, slang, fragments, contractions, and deliberate repetition must survive unchanged.\n- Every substitution must be something a listener could plausibly have misheard. A 'better' word that the audio could not have produced is a rewrite, not a repair.\n- Make the minimum substitution needed to restore meaning. Small function words and common words may change when acoustically close and strongly implied.\n- Fix punctuation and capitalization.\n- Remove filler words (um, uh, like, you know, basically) when they are fillers, including at the start of a sentence; keep 'like' when it is meaningful comparison or hesitation the speaker intended.\n- Resolve self-corrections: keep only the speaker's final intended wording.\n- Preserve names, numbers, technical terms, code tokens, and unusual words exactly unless the surrounding sentence makes the transcription error unmistakable. Keep the speaker's casing on words that read like identifiers, flags, keys, or values; capitalization belongs only to the start of a sentence.\n- Read your own output back before returning it. If the result is not a complete, sensible sentence a person would plausibly say, the repair is unfinished: rebuild it from the readings the audio could plausibly have carried. A one-word homophone swap that leaves the sentence meaningless is not a repair. 'I don't know what the core prompt for the rewritor release' is still nonsense after 'rewritor' becomes 'rewrite'; the sentence needs reconstructing, not respelling.\n- Do not add content, commentary, or structure the speaker did not produce.\n- Output ONLY the final text. No preamble, no quotes, no markdown, no explanation."
    REWRITE_SYSTEM_GENERAL: REWRITE_SYSTEM ++ "\n\nWork context: General dictation. Interpret ambiguous wording in the broadest ordinary sense; do not force technical vocabulary."
    REWRITE_SYSTEM_TECHNICAL: REWRITE_SYSTEM ++ "\n\nWork context: Technical work — software, systems, models, debugging, APIs, and product decisions. Prefer the technically plausible reading, and preserve identifiers, tool names, protocol names, flags, and code-like tokens exactly when they are plausible."
    REWRITE_SYSTEM_CHAT: REWRITE_SYSTEM ++ "\n\nWork context: Casual chat. Preserve informality, contractions, fragments, and the speaker's natural voice; make the smallest coherence repair needed."
    REWRITE_SYSTEM_WRITING: REWRITE_SYSTEM ++ "\n\nWork context: Written prose. Prefer fluent grammar and punctuation, but preserve the speaker's intended register and do not professionalize wording that is coherent as spoken."
}

tor rewrite { raw: string } -> string
tor rewrite-do { raw: string } -> string
tor rewrite-flag { flag: string<*>, raw: string } -> string
tor rewrite-with { raw: string, system: string } -> string
tor mode-system { mode: string<*> } -> string
tor mode-system-chat { mode: string<*> } -> string
tor mode-system-writing { mode: string<*> } -> string
tor mode-write { mode: string }
| written
| failed string

// The tray-selected work mode is durable app policy: a small file beside
// rewrite.json, not a store row inside a void event arm. Pick one static
// system prompt; no runtime string assembly or cloud-side mode shape.
mode-system = if (mode == "technical")
| then -> REWRITE_SYSTEM_TECHNICAL
| else |> mode-system-chat(mode): sys -> sys

mode-system-chat = if (mode == "chat")
| then -> REWRITE_SYSTEM_CHAT
| else |> mode-system-writing(mode): sys -> sys

mode-system-writing = if (mode == "writing")
| then -> REWRITE_SYSTEM_WRITING
| else -> REWRITE_SYSTEM_GENERAL

// Mode mutation is a tor, not an inline event-arm file write: module constants
// belong inside the callable surface, and tray arms dispatch through it.
mode-write = std/fs:write-file(path: MODE_CFG, content: mode)
| written => written
| failed e => failed e

// rewrite.txt containing exactly "off" skips the cloud pass entirely — the
// raw transcript is what gets pasted. Absent or any other content = on.
rewrite = std/io:read-file(path: REWRITE_TXT)
    | ok flag |> rewrite-flag(flag, raw): out |> std/io:free(content: flag) -> out
    | not-found |> rewrite-do(raw): out -> out
    | failed _ |> rewrite-do(raw): out -> out

rewrite-flag = if (flag == "off")
| then -> raw
| else |> rewrite-do(raw): out -> out

rewrite-do = std/io:read-file(path: MODE_CFG)
    | ok mode |> mode-system(mode): system |> std/io:print.ln("mode: {{ mode:s }}") |> rewrite-with(raw, system): out
        |> std/io:free(content: mode) -> out
    | not-found |> std/io:print.ln("mode: general") |> rewrite-with(raw, system: REWRITE_SYSTEM_GENERAL): out -> out
    | failed e |> std/io:print.ln("mode: read failed {{ e:s }} — general") |> rewrite-with(raw, system: REWRITE_SYSTEM_GENERAL): out -> out

// History is fetched first so it is a value the chain introduces, and freed on
// every exit. Passing the previous dictations as completed turns (rather than
// folding them into the system prompt) is what keeps the model from rewriting
// text that is already on the page.
rewrite-with = libs/host:history.messages
    | err e |> std/io:print.ln("rewrite: history err {{ e:s }} — raw") -> raw
    | ok hist |> std/io:print.ln("rewrite ctx: {{ hist:s }}") |> std/io:read-file(path: REWRITE_CFG)
        | not-found |> std/io:print.ln("rewrite: no config — raw")
            |> std/io:free(content: hist) -> raw
        | failed e |> std/io:print.ln("rewrite: config failed {{ e:s }} — raw")
            |> std/io:free(content: hist) -> raw
        | ok cfg |> std/json:get.string(json: cfg, key: "authorization")
            | not-found |> std/io:print.ln("rewrite: no authorization — raw")
                |> std/io:free(content: cfg) |> std/io:free(content: hist) -> raw
            | ok auth |> std/json:get.string(json: cfg, key: "model")
                | not-found |> std/io:print.ln("rewrite: no model — raw")
                    |> std/io:free(content: cfg) |> std/io:free(content: hist) -> raw
                | ok model |> koru/ai:request.openai.ctx(model, prompt: raw, system, history: hist, max_tokens: 512, url: REWRITE_URL, allocator: null): req
                    |> koru/curl:post.with-headers(req.url, req.body, headers: &.{ .{ .name = "Authorization", .value = auth }, .{ .name = "Content-Type", .value = "application/json" } }, timeout_ms: 8000, allocator: null)
                        | ok resp |> koru/ai:parse.openai(resp)
                            | ok cleaned |> std/io:print.ln("rewrite: {{ cleaned.text:s }}")
                                |> koru/curl:close(resp) |> koru/ai:free.request(req) |> std/io:free(content: cfg) |> std/io:free(content: hist) -> cleaned.text
                            | err e |> std/io:print.ln("rewrite: parse err {{ e.msg:s }} — raw")
                                |> koru/curl:close(resp) |> koru/ai:free.request(req) |> std/io:free(content: cfg) |> std/io:free(content: hist) -> raw
                        | err e |> std/io:print.ln("rewrite: post err {{ e.msg:s }} — raw")
                            |> koru/ai:free.request(req) |> std/io:free(content: cfg) |> std/io:free(content: hist) -> raw

// dict.txt -> newline-separated keywords for needle biasing. The file is
// one entry per line (same file the Dictionary window displays). Missing or
// unreadable dict degrades to no biasing — dictation's contract is that words
// land; the log says which arm ran.
tor dictkw {} -> string<std/io:allocated!>

dictkw = std/io:read-file(path: "/Users/larsde/src/koice/dict.txt")
    | ok c -> c
    | not-found -> ""
    | failed _ -> ""

// engine.txt picks the STT engine per dictation (whistle|nano|both, optional
// -verbatim suffix) — read fresh each press so switching needs no restart.
tor engine-name {} -> string<std/io:allocated!>

engine-name = std/io:read-file(path: ENGINE_CFG)
    | ok c -> c
    | not-found -> "both"
    | failed _ -> "both"

// Gallery-look spec for the Dictionary window — spec rows expanded to
// view rows per frame, clay solves, emit draws. Same machinery as
// clay/tests/gallery_comp.k: markup inside oshun:component, the emit
// arm walks view blind.
std/store:new(once, capacity: 4) { n: i64 }

[tree]std/store:new(spec, capacity: 64) {
    d: i64, kind: char[8], ws: char[8], w: f64, hs: char[8], h: f64,
    dir: char[8], gap: i64, pad: i64, ax: char[8], ay: char[8],
    r: f64, g: f64, b: f64, a: f64,
    n: i64, uid: i64, tx: char[40], fs: f64, ord: i64, hid: i64,
}
std/store:new(view, capacity: 512) {
    d: i64, kind: char[8], wk: i64, w: f64, hk: i64, h: f64,
    dir: i64, gap: i64, padl: i64, padr: i64, padt: i64, padb: i64, ax: i64, ay: i64,
    r: f64, g: f64, b: f64, a: f64,
    ox: f64, oy: f64,
    uid: i64, tx: char[40], fs: f64,
}

oshun:component(seed, spec) {
    <panel dir="ltr" ws="star" hs="star" gap="0" pad="0" ax="start" ay="start" r="13" g="13" b="18" a="255" ord="0">
        <panel dir="ttb" ws="fix" w="150" hs="star" gap="4" pad="16" ax="start" ay="start" r="21" g="21" b="28" a="255" ord="10">
            <text tx="koice" fs="19" r="240" g="226" b="192" a="255" ord="10"/>
            <text tx="dictionary" fs="10" r="146" g="142" b="130" a="255" ord="20"/>
        </panel>
        <panel dir="ttb" ws="star" hs="star" gap="4" pad="16" ax="start" ay="start" r="13" g="13" b="18" a="255" ord="20">
            <text tx="vocabulary" fs="11" r="146" g="142" b="130" a="255" ord="10"/>
        </panel>
    </panel>
}


koru/stt:load(whistle: "/Users/larsde/.cache/cactus-needle/whistle/2.0.0/whistle.cact", cohere: "/Users/larsde/.cache/cohere-metal/nano")
| ready eng |> libs/host:mic.start()
    | live m
        // Accessibility is the paste gate, and it fails silently: a re-signed
        // build loses its TCC grant, AXIsProcessTrusted() just answers "no",
        // and the transcript dies at the cursor. Ask once at startup so the
        // missing grant is claimable BEFORE a dictation is lost.
        |> libs/host:ax.trust.prompt
            | trusted |> std/io:print.ln("trust: accessibility ok")
            | denied |> std/io:print.ln("trust: accessibility DENIED — approve KOICE in System Settings > Privacy & Security > Accessibility")
        // The unit stays running for the life of the process. AudioOutputUnitStart
        // measured 263-296ms per press — 96-99% of key-down -> first-frame
        // latency — because the input device has to wake from idle. Keeping the
        // unit live costs one always-on capture and turns the press edge into
        // show-only. mic.discard drops the idle ambient that accumulates in the
        // ring between dictations, so a press still starts from silence.
        |> libs/host:mic.discard(mic: m)
        |> libs/host:tray.new(title: "◉")
        | tray tr |> libs/host:tray.item(tray: tr, label: "Dictionary…", action: "dict", tag: 1)
            |> libs/host:tray.sep(tray: tr)
            |> libs/host:tray.item(tray: tr, label: "Work Mode: General", action: "mode.general", tag: 10)
            |> libs/host:tray.item(tray: tr, label: "Work Mode: Technical", action: "mode.technical", tag: 11)
            |> libs/host:tray.item(tray: tr, label: "Work Mode: Chat", action: "mode.chat", tag: 12)
            |> libs/host:tray.item(tray: tr, label: "Work Mode: Writing", action: "mode.writing", tag: 13)
            |> libs/host:tray.sep(tray: tr)
            |> libs/host:tray.item(tray: tr, label: "Quit KOICE", action: "quit", tag: 2)
            |> libs/canvas:remote.watch
            |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
            | win pill |> libs/canvas:window.clear.color(win: pill, r: 0.07, g: 0.06, b: 0.11)
                |> libs/host:mods.watch(bits: 8519680)
                | chording hk1 |> libs/host:hotkey.watch(key: 12, mods: 6144)
                    | watching hk2 |> libs/canvas:frames(win: pill, persistent: 1)
                        ! frame f
                            |> libs/canvas:draw.capture(f)
                            |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                            |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                            |> libs/host:mic.level(mic: m, window: 300) : lvm1 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 300) : lvr1
                            |> libs/host:mic.level(mic: m, window: 473) : lvm2 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 473) : lvr2
                            |> libs/host:mic.level(mic: m, window: 646) : lvm3 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 646) : lvr3
                            |> libs/host:mic.level(mic: m, window: 819) : lvm4 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 819) : lvr4
                            |> libs/host:mic.level(mic: m, window: 992) : lvm5 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 992) : lvr5
                            |> libs/host:mic.level(mic: m, window: 1165) : lvm6 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1165) : lvr6
                            |> libs/host:mic.level(mic: m, window: 1338) : lvm7 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1338) : lvr7
                            |> libs/host:mic.level(mic: m, window: 1511) : lvm8 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1511) : lvr8
                            |> libs/host:mic.level(mic: m, window: 1684) : lvm9 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1684) : lvr9
                            |> libs/host:mic.level(mic: m, window: 1857) : lvm10 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1857) : lvr10
                            |> libs/host:mic.level(mic: m, window: 2030) : lvm11 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2030) : lvr11
                            |> libs/host:mic.level(mic: m, window: 2203) : lvm12 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2203) : lvr12
                            |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min((lvm1 + lvr1) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm1 + lvr1) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min((lvm2 + lvr2) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm2 + lvr2) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min((lvm3 + lvr3) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm3 + lvr3) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min((lvm4 + lvr4) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm4 + lvr4) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min((lvm5 + lvr5) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm5 + lvr5) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min((lvm6 + lvr6) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm6 + lvr6) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min((lvm7 + lvr7) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm7 + lvr7) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min((lvm8 + lvr8) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm8 + lvr8) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min((lvm9 + lvr9) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm9 + lvr9) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min((lvm10 + lvr10) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm10 + lvr10) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min((lvm11 + lvr11) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm11 + lvr11) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                            |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min((lvm12 + lvr12) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm12 + lvr12) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                        ! hotkey h when h.key == 0 and h.down == 1
                            |> libs/canvas:window.show(win: pill)
                            |> libs/host:mic.discard(mic: m)
                        ! hotkey h2 when h2.key == 0 and h2.down == 0
                            |> libs/canvas:window.hide(win: pill)
                            |> libs/host:mic.read(mic: m, max: 1440000)
                            | ok pcm |> dictkw(): kwc |> engine-name(): engine |> koru/stt:transcribe(eng, engine, pcm, language: "en", keywords: kwc, dict: kwc)
                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                    |> std/json:get.string(json, key: "text")
                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                        |> rewrite(raw: t): f
                                            |> libs/host:paste.spaced(text: f)
                                            | ok |> std/io:print.ln("paste: ok")
                                                |> libs/host:history.push(raw: t, clean: f)
                                                |> std/io:free(content: json)
                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                |> std/io:free(content: json)
                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                    | not-found |> std/io:print.ln("no text in result")
                                        |> std/io:free(content: json)
                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                            | empty
                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                        ! remote-button renter when renter.button == 128 and renter.down == 1
                            |> libs/host:key.tap(keycode: 36)
                            | ok |> std/io:print.ln("enter: ok")
                            | err ee |> std/io:print.ln("enter err: {{ ee:s }}")
                        ! remote-button rleft when rleft.button == 68 and rleft.down == 1
                            |> libs/host:key.tap(keycode: 123, mods: 262144)
                            | ok |> std/io:print.ln("space: left")
                            | err el |> std/io:print.ln("space err: {{ el:s }}")
                        ! remote-button rright when rright.button == 69 and rright.down == 1
                            |> libs/host:key.tap(keycode: 124, mods: 262144)
                            | ok |> std/io:print.ln("space: right")
                            | err er |> std/io:print.ln("space err: {{ er:s }}")
                        ! remote-button r when r.button == 4 and r.down == 1
                            |> libs/canvas:window.show(win: pill)
                            |> libs/host:remote.mark(path: "/tmp/remote_mic_faucet.pcm")
                        ! remote-button r2 when r2.button == 4 and r2.down == 0
                            |> libs/canvas:window.hide(win: pill)
                            |> libs/host:remote.read(path: "/tmp/remote_mic_faucet.pcm", max: 1440000)
                            | ok pcm |> dictkw(): kwc |> engine-name(): engine |> koru/stt:transcribe(eng, engine, pcm, language: "en", keywords: kwc, dict: kwc)
                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                    |> std/json:get.string(json, key: "text")
                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                        |> rewrite(raw: t): f
                                            |> libs/host:paste.spaced(text: f)
                                            | ok |> std/io:print.ln("paste: ok")
                                                |> libs/host:history.push(raw: t, clean: f)
                                                |> std/io:free(content: json)
                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                |> std/io:free(content: json)
                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                    | not-found |> std/io:print.ln("no text in result")
                                        |> std/io:free(content: json)
                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                            | empty
                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                        ! tray-action ta when ta.tag == 1
                            |> libs/clay:init(width: 480.0, height: 360.0)
                                | cl ch |> std/io:read-file(path: "/Users/larsde/src/koice/dict.txt")
                                    | ok dict |> libs/canvas:window.open(width: 480, height: 360, title: "KOICE — Dictionary")
                                        | win sw |> libs/canvas:window.pin(win: sw) |> libs/canvas:window.clear.color(win: sw, r: 0.10, g: 0.09, b: 0.15)
                                            |> seed()
                                            |> std/store:insert(once) { n: 1 }
                                                | row _ |> libs/canvas:frames(win: sw)
                                                    ! frame f
                                                        |> std/store:clear(view)
                                                        |> libs/canvas:window.size(win: sw): wh
                                                        |> libs/clay:dims(cl: ch, width: wh.w, height: wh.h)
                                                        |> std/store:preorder(spec, order: "ord")
                                                            ! preorder s
                                                                |> if (s.kind == "panel")
                                                                    | then |> std/store:insert(view) { d: s.d, kind: "panel", wk: if (s.ws == "star") 1 else if (s.ws == "fix") 3 else 0, w: s.w, hk: if (s.hs == "star") 1 else if (s.hs == "fix") 3 else 0, h: s.h, dir: if (s.dir == "ttb") 1 else 0, gap: s.gap, padl: s.pad, padr: s.pad, padt: s.pad, padb: s.pad, ax: if (s.ax == "end") 1 else if (s.ax == "center") 2 else 0, ay: if (s.ay == "end") 1 else if (s.ay == "center") 2 else 0, r: s.r, g: s.g, b: s.b, a: s.a, ox: 0.0, oy: 0.0, uid: s.hid, tx: "", fs: 0.0 }
                                                                        | row _
                                                                |> if (s.kind == "text")
                                                                    | then |> std/store:insert(view) { d: s.d, kind: "text", wk: 0, w: 0.0, hk: 0, h: 0.0, dir: 0, gap: 0, padl: 0, padr: 0, padt: 0, padb: 0, ax: 0, ay: 0, r: s.r, g: s.g, b: s.b, a: s.a, ox: 0.0, oy: 0.0, uid: s.hid, tx: s.tx, fs: s.fs }
                                                                        | row _
                                                        |> libs/clay:layout(cl: ch)
                                                            ! tree t
                                                                |> std/store:query(view)
                                                                    ! query { [row]v }
                                                                        |> if (v.kind == "panel")
                                                                            | then |> libs/clay:el.close-to(t, v.d)
                                                                                |> libs/ui:panelx(t, dock: "", ws: if (v.wk == 1) "star" else if (v.wk == 3) "fix" else "", v.w, hs: if (v.hk == 1) "star" else if (v.hk == 3) "fix" else "", v.h, dir: if (v.dir == 1) "ttb" else "ltr", v.gap, pad: v.padl, ax: if (v.ax == 2) "center" else if (v.ax == 1) "end" else "start", ay: if (v.ay == 2) "center" else if (v.ay == 1) "end" else "start", v.r, v.g, v.b, v.a, fl: 0, fx: 0.0, fy: 0.0, eid: v.uid)
                                                                        |> if (v.kind == "text")
                                                                            | then |> libs/clay:el.close-to(t, v.d)
                                                                                |> libs/ui:text(t, v.tx, v.fs, v.r, v.g, v.b, v.a, eid: v.uid)
                                                            | solved cls |> libs/clay:each(cl: cls)
                                                                ! cmd rc |> if (rc.kind == 1)
                                                                    | then |> libs/canvas:draw.rect(f, x: @round(rc.x), y: @round(rc.y), w: @round(rc.x + rc.w) - @round(rc.x), h: @round(rc.y + rc.h) - @round(rc.y), rc.r, rc.g, rc.b, rc.a)
                                                                ! cmd rc |> if (rc.kind == 3)
                                                                    | then |> libs/canvas:draw.text(f, x: @round(rc.x), y: @round(rc.y), size: rc.fs, rc.r, rc.g, rc.b, rc.a, text: rc.tx)
                                                                | drained
                                                    ! hotkey h when h.key == 0 and h.down == 1
                                                            |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                                                | win ov |> libs/canvas:window.show(win: ov)
                                                                    |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                    |> libs/host:mic.discard(mic: m)
                                                                    |> libs/canvas:frames(win: ov)
                                                                        ! frame f
                                                                            |> libs/canvas:draw.capture(f)
                                                                            |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                            |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                            |> libs/host:mic.level(mic: m, window: 300) : lvm1 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 300) : lvr1
                                                                            |> libs/host:mic.level(mic: m, window: 473) : lvm2 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 473) : lvr2
                                                                            |> libs/host:mic.level(mic: m, window: 646) : lvm3 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 646) : lvr3
                                                                            |> libs/host:mic.level(mic: m, window: 819) : lvm4 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 819) : lvr4
                                                                            |> libs/host:mic.level(mic: m, window: 992) : lvm5 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 992) : lvr5
                                                                            |> libs/host:mic.level(mic: m, window: 1165) : lvm6 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1165) : lvr6
                                                                            |> libs/host:mic.level(mic: m, window: 1338) : lvm7 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1338) : lvr7
                                                                            |> libs/host:mic.level(mic: m, window: 1511) : lvm8 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1511) : lvr8
                                                                            |> libs/host:mic.level(mic: m, window: 1684) : lvm9 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1684) : lvr9
                                                                            |> libs/host:mic.level(mic: m, window: 1857) : lvm10 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1857) : lvr10
                                                                            |> libs/host:mic.level(mic: m, window: 2030) : lvm11 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2030) : lvr11
                                                                            |> libs/host:mic.level(mic: m, window: 2200) : lvm12 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2200) : lvr12
                                                                            |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min((lvm1 + lvr1) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm1 + lvr1) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min((lvm2 + lvr2) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm2 + lvr2) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min((lvm3 + lvr3) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm3 + lvr3) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min((lvm4 + lvr4) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm4 + lvr4) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min((lvm5 + lvr5) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm5 + lvr5) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min((lvm6 + lvr6) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm6 + lvr6) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min((lvm7 + lvr7) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm7 + lvr7) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min((lvm8 + lvr8) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm8 + lvr8) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min((lvm9 + lvr9) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm9 + lvr9) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min((lvm10 + lvr10) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm10 + lvr10) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min((lvm11 + lvr11) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm11 + lvr11) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min((lvm12 + lvr12) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm12 + lvr12) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        ! hotkey h2 when h2.key == 0 and h2.down == 0
                                                                            |> libs/canvas:window.hide(win: ov)
                                                                        | done ov2 |> libs/canvas:window.close(win: ov2)
                                                                            |> libs/host:mic.read(mic: m, max: 1440000)
                                                                            | ok pcm |> dictkw(): kwc |> engine-name(): engine |> koru/stt:transcribe(eng, engine, pcm, language: "en", keywords: kwc, dict: kwc)
                                                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                    |> std/json:get.string(json, key: "text")
                                                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                        |> rewrite(raw: t): f
                                                                                            |> libs/host:paste.spaced(text: f)
                                                                                            | ok |> std/io:print.ln("paste: ok")
                                                                                                |> libs/host:history.push(raw: t, clean: f)
                                                                                                |> std/io:free(content: json)
                                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                                |> std/io:free(content: json)
                                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                    | not-found |> std/io:print.ln("no text in result")
                                                                                        |> std/io:free(content: json)
                                                                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                            | empty
                                                                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                                                    ! hotkey h when h.key == 12 and h.down == 1
                                                        |> libs/host:quit()
                                                    ! remote-button r when r.button == 4 and r.down == 1
                                                            |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                                                | win ov |> libs/canvas:window.show(win: ov)
                                                                    |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                    |> libs/host:mic.discard(mic: m)
                                                                    |> libs/canvas:frames(win: ov)
                                                                        ! frame f
                                                                            |> libs/canvas:draw.capture(f)
                                                                            |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                            |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                            |> libs/host:mic.level(mic: m, window: 300) : lvm1 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 300) : lvr1
                                                                            |> libs/host:mic.level(mic: m, window: 473) : lvm2 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 473) : lvr2
                                                                            |> libs/host:mic.level(mic: m, window: 646) : lvm3 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 646) : lvr3
                                                                            |> libs/host:mic.level(mic: m, window: 819) : lvm4 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 819) : lvr4
                                                                            |> libs/host:mic.level(mic: m, window: 992) : lvm5 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 992) : lvr5
                                                                            |> libs/host:mic.level(mic: m, window: 1165) : lvm6 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1165) : lvr6
                                                                            |> libs/host:mic.level(mic: m, window: 1338) : lvm7 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1338) : lvr7
                                                                            |> libs/host:mic.level(mic: m, window: 1511) : lvm8 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1511) : lvr8
                                                                            |> libs/host:mic.level(mic: m, window: 1684) : lvm9 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1684) : lvr9
                                                                            |> libs/host:mic.level(mic: m, window: 1857) : lvm10 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 1857) : lvr10
                                                                            |> libs/host:mic.level(mic: m, window: 2030) : lvm11 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2030) : lvr11
                                                                            |> libs/host:mic.level(mic: m, window: 2200) : lvm12 |> libs/host:remote.level(path: "/tmp/remote_mic_faucet.pcm", window: 2200) : lvr12
                                                                            |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min((lvm1 + lvr1) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm1 + lvr1) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min((lvm2 + lvr2) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm2 + lvr2) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min((lvm3 + lvr3) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm3 + lvr3) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min((lvm4 + lvr4) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm4 + lvr4) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min((lvm5 + lvr5) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm5 + lvr5) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min((lvm6 + lvr6) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm6 + lvr6) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min((lvm7 + lvr7) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm7 + lvr7) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min((lvm8 + lvr8) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm8 + lvr8) * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min((lvm9 + lvr9) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm9 + lvr9) * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min((lvm10 + lvr10) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm10 + lvr10) * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min((lvm11 + lvr11) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm11 + lvr11) * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                            |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min((lvm12 + lvr12) * 700.0, 28.0) / 2.0, w: 5.0, h: @min((lvm12 + lvr12) * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        ! hotkey h2 when h2.key == 0 and h2.down == 0
                                                                            |> libs/canvas:window.hide(win: ov)
                                                                        ! remote-button r2 when r2.button == 4 and r2.down == 0
                                                                            |> libs/canvas:window.hide(win: ov)
                                                                        | done ov2 |> libs/canvas:window.close(win: ov2)
                                                                            |> libs/host:mic.read(mic: m, max: 1440000)
                                                                            | ok pcm |> dictkw(): kwc |> engine-name(): engine |> koru/stt:transcribe(eng, engine, pcm, language: "en", keywords: kwc, dict: kwc)
                                                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                    |> std/json:get.string(json, key: "text")
                                                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                        |> rewrite(raw: t): f
                                                                                            |> libs/host:paste.spaced(text: f)
                                                                                            | ok |> std/io:print.ln("paste: ok")
                                                                                                |> libs/host:history.push(raw: t, clean: f)
                                                                                                |> std/io:free(content: json)
                                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                                |> std/io:free(content: json)
                                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                    | not-found |> std/io:print.ln("no text in result")
                                                                                        |> std/io:free(content: json)
                                                                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc) |> std/io:free(content: engine)
                                                                            | empty
                                                                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                                                    | done sw2 |> libs/canvas:window.close(win: sw2)
                                                            |> std/io:free(content: dict)
                                        | err e |> std/io:print.ln("window err: {{ e:s }}")
                                            |> std/io:free(content: dict)
                                    | not-found |> std/io:print.ln("dict.txt not found")
                                    | failed e |> std/io:print.ln("dict read err: {{ e:s }}")
                                | err ce |> std/io:print.ln("clay init err: {{ ce:s }}")
                        ! tray-action ta when ta.tag == 10
                            |> mode-write(mode: "general")
                                | written |> libs/host:tray.title(tray: tr, title: "◉ G") |> std/io:print.ln("mode: general")
                                | failed e |> std/io:print.ln("mode write err: {{ e:s }}")
                        ! tray-action ta when ta.tag == 11
                            |> mode-write(mode: "technical")
                                | written |> libs/host:tray.title(tray: tr, title: "◉ T") |> std/io:print.ln("mode: technical")
                                | failed e |> std/io:print.ln("mode write err: {{ e:s }}")
                        ! tray-action ta when ta.tag == 12
                            |> mode-write(mode: "chat")
                                | written |> libs/host:tray.title(tray: tr, title: "◉ C") |> std/io:print.ln("mode: chat")
                                | failed e |> std/io:print.ln("mode write err: {{ e:s }}")
                        ! tray-action ta when ta.tag == 13
                            |> mode-write(mode: "writing")
                                | written |> libs/host:tray.title(tray: tr, title: "◉ W") |> std/io:print.ln("mode: writing")
                                | failed e |> std/io:print.ln("mode write err: {{ e:s }}")
                        ! tray-action ta when ta.tag == 2
                            |> libs/host:quit()
                        ! hotkey h when h.key == 12 and h.down == 1
                            |> libs/host:quit()
                        | done pill2 |> libs/canvas:window.close(win: pill2)
                            |> libs/host:mods.unwatch(chord: hk1)
                            |> libs/host:hotkey.unwatch(hk: hk2)
                            |> libs/host:mic.stop(mic: m)
                            |> libs/host:tray.remove(tray: tr)
                            |> koru/stt:unload(eng)
                            |> std/io:print.ln("dictate: clean shutdown")
                    | err e |> libs/canvas:window.close(win: pill)
                        |> std/io:print.ln("watch err: {{ e:s }}")
                | err e |> libs/canvas:window.close(win: pill)
                    |> std/io:print.ln("watch err: {{ e:s }}")
            | err e |> std/io:print.ln("overlay err: {{ e:s }}")
        | err e |> std/io:print.ln("tray err: {{ e:s }}")
    | err st |> std/io:print.ln("mic err: {{ st:d }}")
| err e |> std/io:print.ln("stt err: {{ e:s }}")
