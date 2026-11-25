// smoke — exercises the koice.k rewrite subflow end-to-end: config read →
// request.openai → post.with-headers (timeout) → parse.openai → text out.
// One real OpenRouter call (~$0.00003).
//
//   koruc run rewrite/smoke.k

import koru/ai
import koru/curl
import std/io
import std/json

const {
    REWRITE_CFG: "/Users/larsde/.config/koice/rewrite.json"
    REWRITE_URL: "https://openrouter.ai/api/v1/chat/completions"
    REWRITE_SYSTEM: "You are a dictation post-processor. You receive raw speech-to-text output and return the cleaned text ready to paste at a cursor.\n\nRules:\n- Fix punctuation and capitalization.\n- Remove filler words (um, uh, like, you know, basically).\n- Resolve self-corrections: keep only the speaker's final intended wording.\n- Preserve every name, number, technical term, and unusual word EXACTLY as dictated — never substitute synonyms or 'correct' spellings you are unsure of.\n- Do not add content, commentary, or structure the speaker did not produce.\n- Output ONLY the final text. No preamble, no quotes, no markdown, no explanation."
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

rewrite(raw: "so um i was thinking we could like totally rewrite the the passage and see if the cleanup model fixes whistle's mistakes"): f
    |> std/io:print.ln("OUT: {{ f:s }}")
