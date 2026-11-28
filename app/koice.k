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

import libs/clay
import libs/ui
import oshun
import libs/host
import std/store
import libs/canvas
import koru/needle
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
    REWRITE_URL: "https://openrouter.ai/api/v1/chat/completions"
    REWRITE_SYSTEM: "You are a dictation post-processor. You receive raw speech-to-text output and return the cleaned text ready to paste at a cursor.\n\nRules:\n- Treat the transcript as acoustically noisy. When the literal transcript is incoherent or clearly unnatural, correct obvious homophones and near-homophones to the simplest coherent intended sentence.\n- Make the minimum substitution needed to restore meaning. Small function words and common words may change when acoustically close and strongly implied (example: 'where is this just a plane like local' -> 'Or is this just plain, like local?').\n- Fix punctuation and capitalization.\n- Remove filler words (um, uh, like, you know, basically) when they are fillers; keep 'like' when it is meaningful comparison or hesitation the speaker intended.\n- Resolve self-corrections: keep only the speaker's final intended wording.\n- Preserve names, numbers, technical terms, code tokens, and unusual words exactly unless the surrounding sentence makes the transcription error unmistakable.\n- Do not add content, commentary, or structure the speaker did not produce.\n- If no coherent correction is strongly implied, keep the original words rather than inventing a meaning.\n- Output ONLY the final text. No preamble, no quotes, no markdown, no explanation."
}

tor rewrite { raw: string } -> string

rewrite = std/io:read-file(path: REWRITE_CFG)
    | not-found |> std/io:print.ln("rewrite: no config — raw") -> raw
    | failed e |> std/io:print.ln("rewrite: config failed {{ e:s }} — raw") -> raw
    | ok cfg |> std/json:get.string(json: cfg, key: "authorization")
        | not-found |> std/io:print.ln("rewrite: no authorization — raw")
            |> std/io:free(content: cfg) -> raw
        | ok auth |> std/json:get.string(json: cfg, key: "model")
            | not-found |> std/io:print.ln("rewrite: no model — raw")
                |> std/io:free(content: cfg) -> raw
            | ok model |> koru/ai:request.openai(model, prompt: raw, system: REWRITE_SYSTEM, max_tokens: 512, url: REWRITE_URL, allocator: null): req
                |> koru/curl:post.with-headers(req.url, req.body, headers: &.{ .{ .name = "Authorization", .value = auth }, .{ .name = "Content-Type", .value = "application/json" } }, timeout_ms: 8000, allocator: null)
                    | ok resp |> koru/ai:parse.openai(resp)
                        | ok cleaned |> std/io:print.ln("rewrite: {{ cleaned.text:s }}")
                            |> koru/curl:close(resp) |> koru/ai:free.request(req) |> std/io:free(content: cfg) -> cleaned.text
                        | err e |> std/io:print.ln("rewrite: parse err {{ e.msg:s }} — raw")
                            |> koru/curl:close(resp) |> koru/ai:free.request(req) |> std/io:free(content: cfg) -> raw
                    | err e |> std/io:print.ln("rewrite: post err {{ e.msg:s }} — raw")
                        |> koru/ai:free.request(req) |> std/io:free(content: cfg) -> raw

// dict.txt -> newline-separated keywords for needle biasing. The file is
// one entry per line (same file the Dictionary window displays). Missing or
// unreadable dict degrades to no biasing — dictation's contract is that words
// land; the log says which arm ran.
tor dictkw {} -> string<std/io:allocated!>

dictkw = std/io:read-file(path: "/Users/larsde/src/koice/dict.txt")
    | ok c -> c
    | not-found -> ""
    | failed _ -> ""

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


koru/needle:load(path: "/Users/larsde/.cache/cactus-needle/whistle/2.0.0/whistle.cact")
| ready eng |> libs/host:mic.start()
    | live m |> libs/host:mic.hold(mic: m): holdst1
        |> if (holdst1 != 0)
            | then |> std/io:print.ln("mic hold err: {{ holdst1:d }}")
        |> libs/host:tray.new(title: "◉")
        | tray tr |> libs/host:tray.item(tray: tr, label: "Dictionary…", action: "dict", tag: 1)
            |> libs/host:tray.sep(tray: tr)
            |> libs/host:tray.item(tray: tr, label: "Quit KOICE", action: "quit", tag: 2)
            |> libs/canvas:remote.watch
            |> libs/host:hotkey.watch(key: 47, mods: 6144)
            | watching hk1 |> libs/host:hotkey.watch(key: 12, mods: 6144)
                | watching hk2 |> libs/host:host.run
                    ! hotkey h when h.key == 47 and h.down == 1
                            |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                | win ov |> libs/canvas:window.show(win: ov)
                                    |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                    |> libs/host:mic.resume(mic: m): resumest1
                                    |> if (resumest1 != 0)
                                        | then |> std/io:print.ln("mic resume err: {{ resumest1:d }}")
                                    |> libs/host:mic.read(mic: m, max: 480000)
                                        | ok stale |> std/io:free(content: stale)
                                        | empty
                                        | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                    |> libs/canvas:frames(win: ov)
                                        ! frame f
                                            |> libs/canvas:draw.capture(f)
                                            |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                            |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                            |> libs/host:mic.level(mic: m, window: 300) : lv1
                                            |> libs/host:mic.level(mic: m, window: 473) : lv2
                                            |> libs/host:mic.level(mic: m, window: 646) : lv3
                                            |> libs/host:mic.level(mic: m, window: 819) : lv4
                                            |> libs/host:mic.level(mic: m, window: 992) : lv5
                                            |> libs/host:mic.level(mic: m, window: 1165) : lv6
                                            |> libs/host:mic.level(mic: m, window: 1338) : lv7
                                            |> libs/host:mic.level(mic: m, window: 1511) : lv8
                                            |> libs/host:mic.level(mic: m, window: 1684) : lv9
                                            |> libs/host:mic.level(mic: m, window: 1857) : lv10
                                            |> libs/host:mic.level(mic: m, window: 2030) : lv11
                                            |> libs/host:mic.level(mic: m, window: 2200) : lv12
                                            |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min(lv1 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv1 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min(lv2 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv2 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min(lv3 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv3 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min(lv4 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv4 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min(lv5 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv5 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min(lv6 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv6 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min(lv7 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv7 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min(lv8 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv8 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min(lv9 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv9 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min(lv10 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv10 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min(lv11 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv11 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min(lv12 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv12 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                        ! hotkey h2 when h2.key == 47 and h2.down == 0
                                            |> libs/canvas:window.hide(win: ov)
                                        | done ov2 |> libs/canvas:window.close(win: ov2)
                                            |> libs/host:mic.hold(mic: m): holdst2
                                            |> if (holdst2 != 0)
                                                | then |> std/io:print.ln("mic hold err: {{ holdst2:d }}")
                                            |> libs/host:mic.read(mic: m, max: 480000)
                                            | ok pcm |> dictkw(): kwc |> koru/needle:transcribe(eng, pcm, language: "en", keywords: kwc)
                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                    |> std/json:get.string(json, key: "text")
                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                        |> rewrite(raw: t): f
                                                            |> libs/host:paste.text(text: f)
                                                            | ok |> std/io:print.ln("paste: ok")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                    | not-found |> std/io:print.ln("no text in result")
                                                        |> std/io:free(content: json)
                                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                            | empty
                                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                    ! remote-button r when r.button == 4 and r.down == 1
                            |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                | win ov |> libs/canvas:window.show(win: ov)
                                    |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                    |> libs/host:mic.resume(mic: m): resumest2
                                    |> if (resumest2 != 0)
                                        | then |> std/io:print.ln("mic resume err: {{ resumest2:d }}")
                                    |> libs/host:mic.read(mic: m, max: 480000)
                                        | ok stale |> std/io:free(content: stale)
                                        | empty
                                        | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                    |> libs/canvas:frames(win: ov)
                                        ! frame f
                                            |> libs/canvas:draw.capture(f)
                                            |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                            |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                            |> libs/host:mic.level(mic: m, window: 300) : lv1
                                            |> libs/host:mic.level(mic: m, window: 473) : lv2
                                            |> libs/host:mic.level(mic: m, window: 646) : lv3
                                            |> libs/host:mic.level(mic: m, window: 819) : lv4
                                            |> libs/host:mic.level(mic: m, window: 992) : lv5
                                            |> libs/host:mic.level(mic: m, window: 1165) : lv6
                                            |> libs/host:mic.level(mic: m, window: 1338) : lv7
                                            |> libs/host:mic.level(mic: m, window: 1511) : lv8
                                            |> libs/host:mic.level(mic: m, window: 1684) : lv9
                                            |> libs/host:mic.level(mic: m, window: 1857) : lv10
                                            |> libs/host:mic.level(mic: m, window: 2030) : lv11
                                            |> libs/host:mic.level(mic: m, window: 2200) : lv12
                                            |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min(lv1 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv1 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min(lv2 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv2 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min(lv3 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv3 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min(lv4 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv4 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min(lv5 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv5 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min(lv6 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv6 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min(lv7 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv7 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min(lv8 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv8 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min(lv9 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv9 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min(lv10 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv10 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min(lv11 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv11 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min(lv12 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv12 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                        ! hotkey h2 when h2.key == 47 and h2.down == 0
                                            |> libs/canvas:window.hide(win: ov)
                                        ! remote-button r2 when r2.button == 4 and r2.down == 0
                                            |> libs/canvas:window.hide(win: ov)
                                        | done ov2 |> libs/canvas:window.close(win: ov2)
                                            |> libs/host:mic.hold(mic: m): holdst3
                                            |> if (holdst3 != 0)
                                                | then |> std/io:print.ln("mic hold err: {{ holdst3:d }}")
                                            |> libs/host:mic.read(mic: m, max: 480000)
                                            | ok pcm |> dictkw(): kwc |> koru/needle:transcribe(eng, pcm, language: "en", keywords: kwc)
                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                    |> std/json:get.string(json, key: "text")
                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                        |> rewrite(raw: t): f
                                                            |> libs/host:paste.text(text: f)
                                                            | ok |> std/io:print.ln("paste: ok")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                    | not-found |> std/io:print.ln("no text in result")
                                                        |> std/io:free(content: json)
                                                        |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                            | empty
                                            | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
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
                                                ! hotkey h when h.key == 47 and h.down == 1
                                                        |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                                            | win ov |> libs/canvas:window.show(win: ov)
                                                                |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                |> libs/host:mic.resume(mic: m): resumest3
                                                                |> if (resumest3 != 0)
                                                                    | then |> std/io:print.ln("mic resume err: {{ resumest3:d }}")
                                                                |> libs/host:mic.read(mic: m, max: 480000)
                                                                    | ok stale |> std/io:free(content: stale)
                                                                    | empty
                                                                    | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                                                |> libs/canvas:frames(win: ov)
                                                                    ! frame f
                                                                        |> libs/canvas:draw.capture(f)
                                                                        |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                        |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                        |> libs/host:mic.level(mic: m, window: 300) : lv1
                                                                        |> libs/host:mic.level(mic: m, window: 473) : lv2
                                                                        |> libs/host:mic.level(mic: m, window: 646) : lv3
                                                                        |> libs/host:mic.level(mic: m, window: 819) : lv4
                                                                        |> libs/host:mic.level(mic: m, window: 992) : lv5
                                                                        |> libs/host:mic.level(mic: m, window: 1165) : lv6
                                                                        |> libs/host:mic.level(mic: m, window: 1338) : lv7
                                                                        |> libs/host:mic.level(mic: m, window: 1511) : lv8
                                                                        |> libs/host:mic.level(mic: m, window: 1684) : lv9
                                                                        |> libs/host:mic.level(mic: m, window: 1857) : lv10
                                                                        |> libs/host:mic.level(mic: m, window: 2030) : lv11
                                                                        |> libs/host:mic.level(mic: m, window: 2200) : lv12
                                                                        |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min(lv1 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv1 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min(lv2 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv2 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min(lv3 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv3 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min(lv4 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv4 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min(lv5 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv5 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min(lv6 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv6 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min(lv7 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv7 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min(lv8 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv8 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min(lv9 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv9 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min(lv10 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv10 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min(lv11 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv11 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min(lv12 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv12 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                    ! hotkey h2 when h2.key == 47 and h2.down == 0
                                                                        |> libs/canvas:window.hide(win: ov)
                                                                    | done ov2 |> libs/canvas:window.close(win: ov2)
                                                                        |> libs/host:mic.hold(mic: m): holdst4
                                                                        |> if (holdst4 != 0)
                                                                            | then |> std/io:print.ln("mic hold err: {{ holdst4:d }}")
                                                                        |> libs/host:mic.read(mic: m, max: 480000)
                                                                        | ok pcm |> dictkw(): kwc |> koru/needle:transcribe(eng, pcm, language: "en", keywords: kwc)
                                                                            | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                |> std/json:get.string(json, key: "text")
                                                                                | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                    |> rewrite(raw: t): f
                                                                                        |> libs/host:paste.text(text: f)
                                                                                        | ok |> std/io:print.ln("paste: ok")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                                        | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                                | not-found |> std/io:print.ln("no text in result")
                                                                                    |> std/io:free(content: json)
                                                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                            | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                        | empty
                                                                        | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                                            | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                                                ! hotkey h when h.key == 12 and h.down == 1
                                                    |> libs/host:quit()
                                                ! remote-button r when r.button == 4 and r.down == 1
                                                        |> libs/canvas:window.overlay(width: 140, height: 32, radius: 10.0)
                                                            | win ov |> libs/canvas:window.show(win: ov)
                                                                |> libs/canvas:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                |> libs/host:mic.resume(mic: m): resumest4
                                                                |> if (resumest4 != 0)
                                                                    | then |> std/io:print.ln("mic resume err: {{ resumest4:d }}")
                                                                |> libs/host:mic.read(mic: m, max: 480000)
                                                                    | ok stale |> std/io:free(content: stale)
                                                                    | empty
                                                                    | refused re |> std/io:print.ln("mic read refused: {{ re:d }}")
                                                                |> libs/canvas:frames(win: ov)
                                                                    ! frame f
                                                                        |> libs/canvas:draw.capture(f)
                                                                        |> libs/canvas:draw.frost(f, x: 0.0, y: 0.0, w: 140.0, h: 32.0, radius: 10.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                        |> libs/canvas:draw.panel(f, x: 0.5, y: 0.5, w: 139.0, h: 31.0, radius: 10.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                        |> libs/host:mic.level(mic: m, window: 300) : lv1
                                                                        |> libs/host:mic.level(mic: m, window: 473) : lv2
                                                                        |> libs/host:mic.level(mic: m, window: 646) : lv3
                                                                        |> libs/host:mic.level(mic: m, window: 819) : lv4
                                                                        |> libs/host:mic.level(mic: m, window: 992) : lv5
                                                                        |> libs/host:mic.level(mic: m, window: 1165) : lv6
                                                                        |> libs/host:mic.level(mic: m, window: 1338) : lv7
                                                                        |> libs/host:mic.level(mic: m, window: 1511) : lv8
                                                                        |> libs/host:mic.level(mic: m, window: 1684) : lv9
                                                                        |> libs/host:mic.level(mic: m, window: 1857) : lv10
                                                                        |> libs/host:mic.level(mic: m, window: 2030) : lv11
                                                                        |> libs/host:mic.level(mic: m, window: 2200) : lv12
                                                                        |> libs/canvas:draw.roundrect(f, x: 14.0, y: 16.0 - @min(lv1 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv1 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 24.0, y: 16.0 - @min(lv2 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv2 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 34.0, y: 16.0 - @min(lv3 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv3 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 44.0, y: 16.0 - @min(lv4 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv4 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 54.0, y: 16.0 - @min(lv5 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv5 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 64.0, y: 16.0 - @min(lv6 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv6 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 74.0, y: 16.0 - @min(lv7 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv7 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 84.0, y: 16.0 - @min(lv8 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv8 * 700.0, 28.0), radius: 2.5, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 94.0, y: 16.0 - @min(lv9 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv9 * 700.0, 28.0), radius: 2.5, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 104.0, y: 16.0 - @min(lv10 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv10 * 700.0, 28.0), radius: 2.5, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 114.0, y: 16.0 - @min(lv11 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv11 * 700.0, 28.0), radius: 2.5, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/canvas:draw.roundrect(f, x: 124.0, y: 16.0 - @min(lv12 * 700.0, 28.0) / 2.0, w: 5.0, h: @min(lv12 * 700.0, 28.0), radius: 2.5, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                    ! hotkey h2 when h2.key == 47 and h2.down == 0
                                                                        |> libs/canvas:window.hide(win: ov)
                                                                    ! remote-button r2 when r2.button == 4 and r2.down == 0
                                                                        |> libs/canvas:window.hide(win: ov)
                                                                    | done ov2 |> libs/canvas:window.close(win: ov2)
                                                                        |> libs/host:mic.hold(mic: m): holdst5
                                                                        |> if (holdst5 != 0)
                                                                            | then |> std/io:print.ln("mic hold err: {{ holdst5:d }}")
                                                                        |> libs/host:mic.read(mic: m, max: 480000)
                                                                        | ok pcm |> dictkw(): kwc |> koru/needle:transcribe(eng, pcm, language: "en", keywords: kwc)
                                                                            | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                |> std/json:get.string(json, key: "text")
                                                                                | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                    |> rewrite(raw: t): f
                                                                                        |> libs/host:paste.text(text: f)
                                                                                        | ok |> std/io:print.ln("paste: ok")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                                        | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                                | not-found |> std/io:print.ln("no text in result")
                                                                                    |> std/io:free(content: json)
                                                                                    |> std/io:free(content: pcm) |> std/io:free(content: kwc)
                                                                            | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                |> std/io:free(content: pcm) |> std/io:free(content: kwc)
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
                    ! tray-action ta when ta.tag == 2
                        |> libs/host:quit()
                    ! hotkey h when h.key == 12 and h.down == 1
                        |> libs/host:quit()
                    | done |> libs/host:hotkey.unwatch(hk: hk1)
                        |> libs/host:hotkey.unwatch(hk: hk2)
                        |> libs/host:mic.stop(mic: m)
                        |> libs/host:tray.remove(tray: tr)
                        |> koru/needle:unload(eng)
                        |> std/io:print.ln("dictate: clean shutdown")
                | err e |> std/io:print.ln("watch err: {{ e:s }}")
            | err e |> std/io:print.ln("watch err: {{ e:s }}")
        | err e |> std/io:print.ln("tray err: {{ e:s }}")
    | err st |> std/io:print.ln("mic err: {{ st:d }}")
| err e |> std/io:print.ln("needle err: {{ e:s }}")
