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
import libs/metal
import koru/needle
import std/io
import std/json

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


koru/needle:load(path: "/Users/larsde/.cache/cactus-needle/whistle/2.0.0/whistle.cact", keywords: "/Users/larsde/src/koice/dict.txt")
| ready eng |> libs/host:mic.start()
    | live m |> libs/host:tray.new(title: "◉")
        | tray tr |> libs/host:tray.item(tray: tr, label: "Dictionary…", action: "dict", tag: 1)
            |> libs/host:tray.sep(tray: tr)
            |> libs/host:tray.item(tray: tr, label: "Quit KOICE", action: "quit", tag: 2)
            |> libs/metal:remote.watch
            |> libs/host:hotkey.watch(key: 47, mods: 6144)
            | watching hk1 |> libs/host:hotkey.watch(key: 12, mods: 6144)
                | watching hk2 |> libs/host:host.run(count: 9999999)
                    ! hotkey h when h.key == 47 and h.down == 1
                            |> libs/host:mic.read(mic: m, max: 480000)
                                | ok stale |> std/io:free(content: stale)
                                | empty
                            |> libs/metal:window.overlay(width: 360, height: 72, radius: 20.0)
                                | win ov |> libs/metal:window.show(win: ov)
                                    |> libs/metal:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                    |> libs/metal:frames(win: ov, count: 9999999)
                                        ! frame f
                                            |> libs/metal:draw.capture(f)
                                            |> libs/metal:draw.frost(f, x: 0.0, y: 0.0, w: 360.0, h: 72.0, radius: 20.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                            |> libs/metal:draw.panel(f, x: 0.5, y: 0.5, w: 359.0, h: 71.0, radius: 20.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                            |> libs/host:mic.level(mic: m, window: 300) : lv1
                                            |> libs/host:mic.level(mic: m, window: 700) : lv2
                                            |> libs/host:mic.level(mic: m, window: 1100) : lv3
                                            |> libs/host:mic.level(mic: m, window: 1600) : lv4
                                            |> libs/host:mic.level(mic: m, window: 2200) : lv5
                                            |> libs/metal:draw.roundrect(f, x: 28.0, y: 22.0, w: 9.0, h: lv1 * 280.0, radius: 4.0, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 50.0, y: 22.0, w: 9.0, h: lv2 * 280.0, radius: 4.0, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 72.0, y: 22.0, w: 9.0, h: lv3 * 280.0, radius: 4.0, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 94.0, y: 22.0, w: 9.0, h: lv4 * 280.0, radius: 4.0, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 116.0, y: 22.0, w: 9.0, h: lv5 * 280.0, radius: 4.0, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/metal:draw.text(f, x: 150.0, y: 30.0, size: 13.0, r: 0.85, g: 0.85, b: 0.9, a: 0.7, text: "listening")
                                        ! hotkey h2 when h2.key == 47 and h2.down == 0
                                            |> libs/metal:window.hide(win: ov)
                                        | done ov2 |> libs/host:mic.read(mic: m, max: 480000)
                                            | ok pcm |> koru/needle:transcribe(eng, pcm, language: "en")
                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                    |> std/json:get.string(json, key: "text")
                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                        |> libs/host:paste.text(text: t)
                                                            | ok |> std/io:print.ln("paste: ok")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm)
                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm)
                                                    | not-found |> std/io:print.ln("no text in result")
                                                        |> std/io:free(content: json)
                                                        |> std/io:free(content: pcm)
                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                    |> std/io:free(content: pcm)
                                            | empty
                                            |> libs/metal:window.close(win: ov2)
                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                    ! remote-button r when r.button == 4 and r.down == 1
                            |> libs/host:mic.read(mic: m, max: 480000)
                                | ok stale |> std/io:free(content: stale)
                                | empty
                            |> libs/metal:window.overlay(width: 360, height: 72, radius: 20.0)
                                | win ov |> libs/metal:window.show(win: ov)
                                    |> libs/metal:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                    |> libs/metal:frames(win: ov, count: 9999999)
                                        ! frame f
                                            |> libs/metal:draw.capture(f)
                                            |> libs/metal:draw.frost(f, x: 0.0, y: 0.0, w: 360.0, h: 72.0, radius: 20.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                            |> libs/metal:draw.panel(f, x: 0.5, y: 0.5, w: 359.0, h: 71.0, radius: 20.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                            |> libs/host:mic.level(mic: m, window: 300) : lv1
                                            |> libs/host:mic.level(mic: m, window: 700) : lv2
                                            |> libs/host:mic.level(mic: m, window: 1100) : lv3
                                            |> libs/host:mic.level(mic: m, window: 1600) : lv4
                                            |> libs/host:mic.level(mic: m, window: 2200) : lv5
                                            |> libs/metal:draw.roundrect(f, x: 28.0, y: 22.0, w: 9.0, h: lv1 * 280.0, radius: 4.0, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 50.0, y: 22.0, w: 9.0, h: lv2 * 280.0, radius: 4.0, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 72.0, y: 22.0, w: 9.0, h: lv3 * 280.0, radius: 4.0, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 94.0, y: 22.0, w: 9.0, h: lv4 * 280.0, radius: 4.0, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                            |> libs/metal:draw.roundrect(f, x: 116.0, y: 22.0, w: 9.0, h: lv5 * 280.0, radius: 4.0, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                            |> libs/metal:draw.text(f, x: 150.0, y: 30.0, size: 13.0, r: 0.85, g: 0.85, b: 0.9, a: 0.7, text: "listening")
                                        ! hotkey h2 when h2.key == 47 and h2.down == 0
                                            |> libs/metal:window.hide(win: ov)
                                        ! remote-button r2 when r2.button == 4 and r2.down == 0
                                            |> libs/metal:window.hide(win: ov)
                                        | done ov2 |> libs/host:mic.read(mic: m, max: 480000)
                                            | ok pcm |> koru/needle:transcribe(eng, pcm, language: "en")
                                                | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                    |> std/json:get.string(json, key: "text")
                                                    | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                        |> libs/host:paste.text(text: t)
                                                            | ok |> std/io:print.ln("paste: ok")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm)
                                                            | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                |> std/io:free(content: json)
                                                                |> std/io:free(content: pcm)
                                                    | not-found |> std/io:print.ln("no text in result")
                                                        |> std/io:free(content: json)
                                                        |> std/io:free(content: pcm)
                                                | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                    |> std/io:free(content: pcm)
                                            | empty
                                            |> libs/metal:window.close(win: ov2)
                                | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                    ! tray-action ta when ta.tag == 1
                        |> libs/clay:init(width: 480.0, height: 360.0)
                            | cl ch |> std/io:read-file(path: "/Users/larsde/src/koice/dict.txt")
                                | ok dict |> libs/metal:window.open(width: 480, height: 360, title: "KOICE — Dictionary")
                                    | win sw |> libs/metal:window.pin(win: sw) |> libs/metal:window.clear.color(win: sw, r: 0.10, g: 0.09, b: 0.15)
                                        |> seed()
                                        |> std/store:insert(once) { n: 1 }
                                            | row _ |> libs/metal:frames(win: sw, count: 9999999)
                                                ! frame f
                                                    |> std/store:clear(view)
                                                    |> libs/metal:window.size(win: sw): wh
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
                                                                | then |> libs/metal:draw.rect(f, x: @round(rc.x), y: @round(rc.y), w: @round(rc.x + rc.w) - @round(rc.x), h: @round(rc.y + rc.h) - @round(rc.y), rc.r, rc.g, rc.b, rc.a)
                                                            ! cmd rc |> if (rc.kind == 3)
                                                                | then |> libs/metal:draw.text(f, x: @round(rc.x), y: @round(rc.y), size: rc.fs, rc.r, rc.g, rc.b, rc.a, text: rc.tx)
                                                            | drained
                                                ! hotkey h when h.key == 47 and h.down == 1
                                                        |> libs/host:mic.read(mic: m, max: 480000)
                                                            | ok stale |> std/io:free(content: stale)
                                                            | empty
                                                        |> libs/metal:window.overlay(width: 360, height: 72, radius: 20.0)
                                                            | win ov |> libs/metal:window.show(win: ov)
                                                                |> libs/metal:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                |> libs/metal:frames(win: ov, count: 9999999)
                                                                    ! frame f
                                                                        |> libs/metal:draw.capture(f)
                                                                        |> libs/metal:draw.frost(f, x: 0.0, y: 0.0, w: 360.0, h: 72.0, radius: 20.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                        |> libs/metal:draw.panel(f, x: 0.5, y: 0.5, w: 359.0, h: 71.0, radius: 20.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                        |> libs/host:mic.level(mic: m, window: 300) : lv1
                                                                        |> libs/host:mic.level(mic: m, window: 700) : lv2
                                                                        |> libs/host:mic.level(mic: m, window: 1100) : lv3
                                                                        |> libs/host:mic.level(mic: m, window: 1600) : lv4
                                                                        |> libs/host:mic.level(mic: m, window: 2200) : lv5
                                                                        |> libs/metal:draw.roundrect(f, x: 28.0, y: 22.0, w: 9.0, h: lv1 * 280.0, radius: 4.0, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 50.0, y: 22.0, w: 9.0, h: lv2 * 280.0, radius: 4.0, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 72.0, y: 22.0, w: 9.0, h: lv3 * 280.0, radius: 4.0, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 94.0, y: 22.0, w: 9.0, h: lv4 * 280.0, radius: 4.0, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 116.0, y: 22.0, w: 9.0, h: lv5 * 280.0, radius: 4.0, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/metal:draw.text(f, x: 150.0, y: 30.0, size: 13.0, r: 0.85, g: 0.85, b: 0.9, a: 0.7, text: "listening")
                                                                    ! hotkey h2 when h2.key == 47 and h2.down == 0
                                                                        |> libs/metal:window.hide(win: ov)
                                                                    | done ov2 |> libs/host:mic.read(mic: m, max: 480000)
                                                                        | ok pcm |> koru/needle:transcribe(eng, pcm, language: "en")
                                                                            | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                |> std/json:get.string(json, key: "text")
                                                                                | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                    |> libs/host:paste.text(text: t)
                                                                                        | ok |> std/io:print.ln("paste: ok")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm)
                                                                                        | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm)
                                                                                | not-found |> std/io:print.ln("no text in result")
                                                                                    |> std/io:free(content: json)
                                                                                    |> std/io:free(content: pcm)
                                                                            | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                |> std/io:free(content: pcm)
                                                                        | empty
                                                                        |> libs/metal:window.close(win: ov2)
                                                            | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                                                ! hotkey h when h.key == 12 and h.down == 1
                                                    |> libs/host:quit()
                                                ! remote-button r when r.button == 4 and r.down == 1
                                                        |> libs/host:mic.read(mic: m, max: 480000)
                                                            | ok stale |> std/io:free(content: stale)
                                                            | empty
                                                        |> libs/metal:window.overlay(width: 360, height: 72, radius: 20.0)
                                                            | win ov |> libs/metal:window.show(win: ov)
                                                                |> libs/metal:window.clear.color(win: ov, r: 0.07, g: 0.06, b: 0.11)
                                                                |> libs/metal:frames(win: ov, count: 9999999)
                                                                    ! frame f
                                                                        |> libs/metal:draw.capture(f)
                                                                        |> libs/metal:draw.frost(f, x: 0.0, y: 0.0, w: 360.0, h: 72.0, radius: 20.0, rough: 10.0, edge: 0.5, grain: 0.05, milk: 0.5, r: 0.07, g: 0.06, b: 0.11, a: 0.72)
                                                                        |> libs/metal:draw.panel(f, x: 0.5, y: 0.5, w: 359.0, h: 71.0, radius: 20.0, r: 0.0, g: 0.0, b: 0.0, a: 0.0, bw: 1.0, br: 1.0, bg: 1.0, bb: 1.0, ba: 0.12)
                                                                        |> libs/host:mic.level(mic: m, window: 300) : lv1
                                                                        |> libs/host:mic.level(mic: m, window: 700) : lv2
                                                                        |> libs/host:mic.level(mic: m, window: 1100) : lv3
                                                                        |> libs/host:mic.level(mic: m, window: 1600) : lv4
                                                                        |> libs/host:mic.level(mic: m, window: 2200) : lv5
                                                                        |> libs/metal:draw.roundrect(f, x: 28.0, y: 22.0, w: 9.0, h: lv1 * 280.0, radius: 4.0, r: 0.4, g: 0.95, b: 0.6, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 50.0, y: 22.0, w: 9.0, h: lv2 * 280.0, radius: 4.0, r: 0.45, g: 0.9, b: 0.55, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 72.0, y: 22.0, w: 9.0, h: lv3 * 280.0, radius: 4.0, r: 0.5, g: 0.85, b: 0.5, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 94.0, y: 22.0, w: 9.0, h: lv4 * 280.0, radius: 4.0, r: 0.55, g: 0.8, b: 0.45, a: 1.0)
                                                                        |> libs/metal:draw.roundrect(f, x: 116.0, y: 22.0, w: 9.0, h: lv5 * 280.0, radius: 4.0, r: 0.6, g: 0.75, b: 0.4, a: 1.0)
                                                                        |> libs/metal:draw.text(f, x: 150.0, y: 30.0, size: 13.0, r: 0.85, g: 0.85, b: 0.9, a: 0.7, text: "listening")
                                                                    ! hotkey h2 when h2.key == 47 and h2.down == 0
                                                                        |> libs/metal:window.hide(win: ov)
                                                                    ! remote-button r2 when r2.button == 4 and r2.down == 0
                                                                        |> libs/metal:window.hide(win: ov)
                                                                    | done ov2 |> libs/host:mic.read(mic: m, max: 480000)
                                                                        | ok pcm |> koru/needle:transcribe(eng, pcm, language: "en")
                                                                            | ok json |> std/io:print.ln("result: {{ json:s }}")
                                                                                |> std/json:get.string(json, key: "text")
                                                                                | ok t |> std/io:print.ln("transcript: {{ t:s }}")
                                                                                    |> libs/host:paste.text(text: t)
                                                                                        | ok |> std/io:print.ln("paste: ok")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm)
                                                                                        | err e |> std/io:print.ln("paste err: {{ e:s }}")
                                                                                            |> std/io:free(content: json)
                                                                                            |> std/io:free(content: pcm)
                                                                                | not-found |> std/io:print.ln("no text in result")
                                                                                    |> std/io:free(content: json)
                                                                                    |> std/io:free(content: pcm)
                                                                            | err e |> std/io:print.ln("transcribe err: {{ e:s }}")
                                                                                |> std/io:free(content: pcm)
                                                                        | empty
                                                                        |> libs/metal:window.close(win: ov2)
                                                            | err e |> std/io:print.ln("overlay err: {{ e:s }}")
                                                | done sw2 |> libs/metal:window.close(win: sw2)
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
