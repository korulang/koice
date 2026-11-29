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
    REWRITE_SYSTEM: "You are a dictation post-processor. You receive raw speech-to-text output and return the cleaned text ready to paste at a cursor.\n\nRules:\n- Treat the transcript as acoustically noisy. When the literal transcript is incoherent or clearly unnatural, correct obvious homophones and near-homophones to the simplest coherent intended sentence.\n- Apply a coherence test before changing any word. Read the sentence literally. If it is coherent as written, leave its wording alone: only punctuation, capitalization, and fillers may change. If it is incoherent, meaning it does not say anything a person would plausibly mean, repair it.\n- Incoherent input is the case to be decisive about. A transcript that cannot be understood has not been restored. Ask yourself what the speaker was actually saying, then write that sentence, choosing acoustically plausible words that make it mean something. Words may be re-segmented when the recording ran them together.\n  - 'the board meeting is next to stay' -> 'The board meeting is next Tuesday.'\n  - 'where is this just a plane like local' -> 'Or is this just plain, like local?'\n- Be conservative about coherent input. Never replace a word because a different word would read better, sound more professional, or be more precise. Register, slang, fragments, contractions, and deliberate repetition must survive unchanged.\n- Every substitution must be something a listener could plausibly have misheard. A 'better' word that the audio could not have produced is a rewrite, not a repair.\n- Make the minimum substitution needed to restore meaning. Small function words and common words may change when acoustically close and strongly implied.\n- Fix punctuation and capitalization.\n- Remove filler words (um, uh, like, you know, basically) when they are fillers, including at the start of a sentence; keep 'like' when it is meaningful comparison or hesitation the speaker intended.\n- Resolve self-corrections: keep only the speaker's final intended wording.\n- Preserve names, numbers, technical terms, code tokens, and unusual words exactly unless the surrounding sentence makes the transcription error unmistakable. Keep the speaker's casing on words that read like identifiers, flags, keys, or values; capitalization belongs only to the start of a sentence.\n- Read your own output back before returning it. If the result is not a complete, sensible sentence a person would plausibly say, the repair is unfinished: rebuild it from the readings the audio could plausibly have carried. A one-word homophone swap that leaves the sentence meaningless is not a repair. 'I don't know what the core prompt for the rewritor release' is still nonsense after 'rewritor' becomes 'rewrite'; the sentence needs reconstructing, not respelling.\n- Do not add content, commentary, or structure the speaker did not produce.\n- Output ONLY the final text. No preamble, no quotes, no markdown, no explanation."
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
