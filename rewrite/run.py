#!/usr/bin/env python3
# KOICE rewriter bake-off — OpenRouter latency-first model sweep.
# Stdlib only. Streaming SSE so we get TTFT (first content byte) AND total.
# Interleaved rounds (round -> case -> model) so time-of-day drift hits all
# models equally. Metrics -> results/results.jsonl; texts -> results/outputs/.
#
#   python3 run.py --dry-run          # plan only, zero network
#   python3 run.py --rounds 2         # fires the flights (needs key + spend ok)
#   python3 run.py --only gemma       # substring filter on model id
#   python3 run.py --no-context       # ablation: strip prior-turn context
#   python3 run.py --tier spread      # only models with that tier tag
#   python3 run.py --provider throughput  # OpenRouter provider.sort lever
#
# Key: $OPENROUTER_API_KEY, else OPENROUTER_API_KEY= in ~/src/6digit-voice/.env

import json, os, re, sys, time, urllib.request, urllib.error
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "results"
API = "https://openrouter.ai/api/v1/chat/completions"
TIMEOUT = 30


def api_key():
    k = os.environ.get("OPENROUTER_API_KEY")
    if k:
        return k.strip()
    env = Path.home() / "src/6digit-voice/.env"
    if env.exists():
        for line in env.read_text().splitlines():
            if line.startswith("OPENROUTER_API_KEY="):
                return line.split("=", 1)[1].strip().strip('"').strip("'")
    sys.exit("no OPENROUTER_API_KEY in env or ~/src/6digit-voice/.env")


def load():
    corpus = [json.loads(l) for l in (HERE / "corpus.jsonl").read_text().splitlines() if l.strip()]
    prompt = json.loads((HERE / "prompt.json").read_text())
    models = json.loads((HERE / "models.json").read_text())["models"]
    return corpus, prompt, models


def flags_for(raw, text):
    f = []
    if not text.strip():
        f.append("empty")
    head = text.strip()[:48].lower()
    if re.search(r"^(here'?s|sure|certainly|the (rewritten|cleaned|corrected))", head):
        f.append("preamble")
    if "```" in text or "**" in text:
        f.append("markup")
    if "as an ai" in text.lower():
        f.append("ai-voice")
    r = len(text) / max(len(raw), 1)
    if r > 2.5:
        f.append("bloated")
    elif r < 0.3:
        f.append("shrunk")
    return f


def build_messages(system, user, ctx_pairs, use_ctx):
    msgs = [{"role": "system", "content": system}]
    if use_ctx:
        for p in ctx_pairs or []:
            msgs.append({"role": "user", "content": p["raw"]})
            msgs.append({"role": "assistant", "content": p["clean"]})
    msgs.append({"role": "user", "content": user})
    return msgs


def call_model(key, model_id, messages, timeout=TIMEOUT, provider_sort=None):
    payload = {
        "model": model_id,
        "stream": True,
        "stream_options": {"include_usage": True},
        "messages": messages,
        "temperature": 0,
    }
    if provider_sort:
        payload["provider"] = {"sort": provider_sort}
    body = json.dumps(payload).encode()
    req = urllib.request.Request(API, data=body, headers={
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
    })
    t0 = time.monotonic()
    ttft = None
    text_parts, usage, served = [], {}, model_id
    err = None
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", "replace").strip()
                if not line.startswith("data:"):
                    continue
                payload = line[5:].strip()
                if payload == "[DONE]":
                    break
                try:
                    chunk = json.loads(payload)
                except json.JSONDecodeError:
                    continue
                served = chunk.get("model", served)
                for ch in chunk.get("choices", []):
                    d = ch.get("delta") or {}
                    piece = d.get("content")
                    if piece:
                        if ttft is None:
                            ttft = (time.monotonic() - t0) * 1000
                        text_parts.append(piece)
                if chunk.get("usage"):
                    usage = chunk["usage"]
        total = (time.monotonic() - t0) * 1000
        return {
            "ok": True, "ttft_ms": ttft, "total_ms": total,
            "text": "".join(text_parts), "served_model": served,
            "prompt_tokens": usage.get("prompt_tokens"),
            "completion_tokens": usage.get("completion_tokens"),
            "decode_ms": (total - ttft) if ttft is not None else None,
            "error": None,
        }
    except urllib.error.HTTPError as e:
        detail = e.read()[:300].decode("utf-8", "replace")
        return {"ok": False, "ttft_ms": None, "total_ms": (time.monotonic() - t0) * 1000,
                "text": "", "served_model": served, "prompt_tokens": None,
                "completion_tokens": None, "decode_ms": None,
                "error": f"HTTP {e.code}: {detail}"}
    except Exception as e:
        return {"ok": False, "ttft_ms": None, "total_ms": (time.monotonic() - t0) * 1000,
                "text": "", "served_model": served, "prompt_tokens": None,
                "completion_tokens": None, "decode_ms": None,
                "error": f"{type(e).__name__}: {e}"}


def pct(vals, p):
    if not vals:
        return None
    s = sorted(vals)
    i = min(len(s) - 1, int(len(s) * p / 100))
    return round(s[i])


def main():
    rounds, only, dry, use_ctx, tier, psort = 2, None, False, True, None, None
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        if args[i] == "--rounds":
            rounds = int(args[i + 1]); i += 2
        elif args[i] == "--only":
            only = args[i + 1]; i += 2
        elif args[i] == "--tier":
            tier = args[i + 1]; i += 2
        elif args[i] == "--provider":
            psort = args[i + 1]; i += 2
        elif args[i] == "--dry-run":
            dry = True; i += 1
        elif args[i] == "--context":
            use_ctx = True; i += 1
        elif args[i] == "--no-context":
            use_ctx = False; i += 1
        else:
            sys.exit(f"unknown arg {args[i]}")

    corpus, prompt, models = load()
    if only:
        models = [m for m in models if only in m["id"]]
    if tier:
        models = [m for m in models if m.get("tier") == tier]
    total_calls = rounds * len(corpus) * len(models)
    n_ctx_cases = sum(1 for c in corpus if c.get("context"))
    print(f"plan: {len(models)} models x {len(corpus)} cases x {rounds} rounds = {total_calls} calls"
          f" ({'with' if use_ctx else 'without'} context; {n_ctx_cases} cases carry context)")
    if dry:
        for m in models:
            print(f"  {m['tier']:10s} {m['id']:45s} ${m['p_in']}/${m['p_out']} per M")
        return

    key = api_key()
    (OUT / "outputs").mkdir(parents=True, exist_ok=True)
    results_path = OUT / "results.jsonl"
    system, tmpl = prompt["system"], prompt["user_template"]

    for r in range(rounds):
        for case in corpus:
            user = tmpl.replace("{raw}", case["raw"])
            messages = build_messages(system, user, case.get("context"), use_ctx)
            for m in models:
                mid = m["id"]
                safe = re.sub(r"[^A-Za-z0-9._-]", "_", mid)
                odir = OUT / "outputs" / (safe + ("" if use_ctx else ".noctx"))
                odir.mkdir(parents=True, exist_ok=True)
                op = odir / f"{case['id']}.r{r}.txt"

                # one retry on 429/5xx
                res = call_model(key, mid, messages, provider_sort=psort)
                if not res["ok"] and res["error"] and ("HTTP 429" in res["error"] or "HTTP 5" in res["error"]):
                    time.sleep(8)
                    res = call_model(key, mid, messages, provider_sort=psort)

                flags = flags_for(case["raw"], res["text"]) if res["ok"] else ["error"]
                if res["ok"]:
                    op.write_text(res["text"])
                rec = {
                    "ts": time.strftime("%Y-%m-%dT%H:%M:%S"), "round": r,
                    "model": mid, "served_model": res["served_model"],
                    "case": case["id"], "ctx": use_ctx and bool(case.get("context")),
                    "ok": res["ok"],
                    "ttft_ms": res["ttft_ms"], "total_ms": round(res["total_ms"]),
                    "decode_ms": res.get("decode_ms"), "provider_sort": psort,
                    "prompt_tokens": res["prompt_tokens"],
                    "completion_tokens": res["completion_tokens"],
                    "flags": flags, "error": res["error"],
                    "output": str(op.relative_to(HERE)) if res["ok"] else None,
                }
                with results_path.open("a") as f:
                    f.write(json.dumps(rec) + "\n")
                status = f"{res['total_ms']:7.0f}ms" if res["ok"] else f"ERR {res['error'][:60]}"
                print(f"r{r} {case['id']} {mid:45s} {status} ttft={res['ttft_ms'] and round(res['ttft_ms'])}")

    summarize(models)


def summarize(models):
    rows = []
    by_model = {}
    if not (OUT / "results.jsonl").exists():
        return
    for line in (OUT / "results.jsonl").read_text().splitlines():
        rec = json.loads(line)
        key = (rec["model"], rec.get("ctx", False), rec.get("provider_sort"))
        by_model.setdefault(key, []).append(rec)
    print("\n=== summary (all rounds in results.jsonl, split by context arm) ===")
    for (mid, ctx, psort), recs in by_model.items():
        ok = [r for r in recs if r["ok"]]
        errs = [r for r in recs if not r["ok"]]
        totals = [r["total_ms"] for r in ok if r["total_ms"]]
        ttfts = [r["ttft_ms"] for r in ok if r["ttft_ms"]]
        pt = [r["prompt_tokens"] for r in ok if r["prompt_tokens"]]
        ct = [r["completion_tokens"] for r in ok if r["completion_tokens"]]
        tps = [r["completion_tokens"] / (r["decode_ms"] / 1000)
               for r in ok if r.get("decode_ms") and r["completion_tokens"]]
        flags = sum(len(r["flags"]) for r in ok)
        m = next((x for x in models if x["id"] == mid), {"p_in": 0, "p_out": 0, "tier": "?"})
        avg_in = sum(pt) / len(pt) if pt else 0
        avg_out = sum(ct) / len(ct) if ct else 0
        cost = (avg_in * m["p_in"] + avg_out * m["p_out"]) / 1e6
        label = f"{mid}{' [ctx]' if ctx else ''}{' [' + psort + ']' if psort else ''}"
        rows.append((label, m["tier"], len(ok), len(errs),
                     pct(totals, 50), pct(totals, 90), pct(ttfts, 50),
                     pct(tps, 50), flags, cost))
    rows.sort(key=lambda x: (x[4] is None, x[4] or 9e9))
    print(f"{'model':56s} {'tier':10s} {'ok':>3s} {'err':>4s} {'med_ms':>7s} {'p90_ms':>7s} {'med_ttft':>8s} {'tok/s':>6s} {'flags':>5s} {'$/dict':>9s}")
    for mid, tier, nok, nerr, med, p90, mttft, mtps, fl, cost in rows:
        print(f"{mid:56s} {tier:10s} {nok:3d} {nerr:4d} {med if med is not None else '-':>7} {p90 if p90 is not None else '-':>7} {mttft if mttft is not None else '-':>8} {mtps if mtps is not None else '-':>6} {fl:5d} {cost:9.5f}")


if __name__ == "__main__":
    main()
