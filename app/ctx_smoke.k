// ctx_smoke — prove the history-context request body is valid JSON before it
// goes anywhere near a real dictation. No network: url is unroutable.
//
//   koruc run app/ctx_smoke.k
//
// NOTE: `koruc run` emits into ./a.out, same as a real build. Re-run
// app/install.sh afterwards or the bundle will keep the smoke binary.

import koru/ai
import std/io
import libs/host

libs/host:history.push(raw: "we should check how fast whistle decodes on device", clean: "We should check how fast Whistle decodes on-device.")
    |> libs/host:history.push(raw: "needle wraps the cactus engine through a c abi", clean: "needle wraps the Cactus engine through a C ABI.")

tor prove {} -> string

prove = libs/host:history.messages
    | ok msgs |> koru/ai:request.openai.ctx(model: "google/gemini-2.5-flash-lite", prompt: "he said \"quote\" and a \\ backslash\nthen a newline", system: "sys prompt", history: msgs, max_tokens: 512, url: "http://127.0.0.1:9/none", allocator: null): req
        |> std/io:print.ln("BODY: {{ req.body:s }}")
        |> std/io:free(content: msgs)
        |> koru/ai:free.request(req) -> "ok"
    | err e |> std/io:print.ln("err: {{ e:s }}") -> "err"

prove(): out |> std/io:print.ln("OUT {{ out:s }}")
