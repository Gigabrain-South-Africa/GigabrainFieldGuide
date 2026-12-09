#!/usr/bin/env python3
"""Talk to an OpenAI-compatible engine (vLLM or SGLang) and check that it really works.

Only needs the Python standard library, so it runs inside the engine image itself
(on the private Docker network), on the host, or anywhere else.

Usage: engine-probe.py BASE_URL MODEL TEST [TEST ...] [--key KEY]
Tests: health models chat stream tools json long concurrent
Prints one line per test:  PASS|FAIL <test> <detail>. Exit code 1 if any test failed.
Extra: "engine-probe.py BASE_URL MODEL speed" prints single-stream tokens/s (not a pass/fail test).
"""
import json, sys, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

args = sys.argv[1:]
KEY = None
if "--key" in args:
    i = args.index("--key"); KEY = args[i + 1]; del args[i:i + 2]
if len(args) < 3:
    print(__doc__); sys.exit(2)
BASE, MODEL, TESTS = args[0].rstrip("/"), args[1], args[2:]
BIG = 3000   # thinking models spend tokens "thinking" first: a small limit gives an empty answer


def call(path, body=None, timeout=300, stream=False):
    req = urllib.request.Request(BASE + path, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "User-Agent": "gigafrost-probe"})
    if KEY: req.add_header("Authorization", "Bearer " + KEY)
    r = urllib.request.urlopen(req, timeout=timeout)
    return r if stream else r.read().decode()


def chat(messages, **kw):
    body = {"model": MODEL, "messages": messages, "max_tokens": BIG, "temperature": 0.6}
    body.update(kw)
    return json.loads(call("/v1/chat/completions", body))


def msg(resp): return resp["choices"][0]["message"]


SMALL = "0.8b" in MODEL.lower()   # Qwen3.5-0.8B quick-test model: answers checked loosely


def t_health():
    call("/health", timeout=10); return "engine answers /health"


def t_models():
    ids = [m["id"] for m in json.loads(call("/v1/models", timeout=10))["data"]]
    assert any(i == MODEL or i.endswith("/" + MODEL) for i in ids), f"served names are {ids}, expected {MODEL}"
    return f"lists {MODEL}"


def t_chat():
    t = time.time()
    r = chat([{"role": "user", "content": "What is 17 x 23? Reply with only the number."}])
    c = (msg(r).get("content") or "").strip()
    assert c, f"empty answer (finish_reason={r['choices'][0]['finish_reason']}); the model may have used all its tokens thinking"
    if SMALL:   # the tiny test model is not expected to do arithmetic: an answer is enough
        return f"answer {c[:20]!r} (tiny test model: correctness not checked) in {time.time()-t:.1f}s"
    assert "391" in c, f"wrong answer: {c[:80]!r}"
    return f"answer {c[:20]!r} in {time.time()-t:.1f}s, {r['usage']['completion_tokens']} tokens"


def t_stream():
    t = time.time(); first = None; n = 0; text = ""; done = False
    r = call("/v1/chat/completions", {"model": MODEL, "stream": True, "max_tokens": BIG, "temperature": 0.6,
             "messages": [{"role": "user", "content": "Count from 1 to 8, separated by spaces."}]}, stream=True)
    for line in r:
        line = line.decode().strip()
        if not line.startswith("data:"): continue
        d = line[5:].strip()
        if d == "[DONE]": done = True; break
        ch = json.loads(d)["choices"]
        if not ch: continue
        delta = ch[0].get("delta", {})
        piece = (delta.get("content") or "") + (delta.get("reasoning_content") or "") + (delta.get("reasoning") or "")
        if piece:
            n += 1; text += piece
            if first is None: first = time.time() - t
    assert done, "the stream ended without the final [DONE] marker"
    assert n >= 3, f"only {n} pieces arrived: not really streaming"
    return f"{n} pieces, first after {first:.2f}s"


TOOL = {"type": "function", "function": {"name": "get_weather", "description": "Get the current weather for a city",
        "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}


def t_tools():
    r = chat([{"role": "user", "content": "What is the weather in Cape Town right now? Use the tool."}],
             tools=[TOOL], tool_choice="auto")
    m = msg(r); calls = m.get("tool_calls") or []
    if SMALL and not calls:
        return "no tool call (tiny test model: not required)"
    assert calls, f"no tool call came back; the model said: {(m.get('content') or '')[:100]!r}"
    f = calls[0]["function"]
    assert f["name"] == "get_weather", f"wrong tool {f['name']}"
    a = json.loads(f["arguments"])
    assert "cape" in str(a.get("city", "")).lower(), f"wrong arguments {a}"
    return f"tool call get_weather({a})"


def t_json():
    schema = {"type": "object", "properties": {"name": {"type": "string"}, "age": {"type": "integer"}},
              "required": ["name", "age"], "additionalProperties": False}
    r = chat([{"role": "user", "content": "Invent a person. Reply as JSON with a name and an age."}],
             response_format={"type": "json_schema", "json_schema": {"name": "person", "schema": schema, "strict": True}})
    c = msg(r).get("content") or ""
    d = json.loads(c)
    assert isinstance(d.get("name"), str) and isinstance(d.get("age"), int), f"JSON does not match the schema: {c[:100]}"
    return f"valid JSON {c[:60]}"


def long_prompt(words):
    lines = [f"Record {i}: the sample label is item-{i * 7 % 1000} and its colour is {['red','green','blue','grey'][i % 4]}." for i in range(words)]
    lines.insert(len(lines) // 2, "Record NEEDLE: the secret code is 7342.")
    return "\n".join(lines)


def t_long():
    p = long_prompt(500)
    r = chat([{"role": "user", "content": p + "\n\nWhat is the secret code? Reply with only the number."}])
    c = (msg(r).get("content") or "")
    assert "7342" in c, f"did not find the code in the long text; answer {c[:80]!r}"
    return f"found the code in a {r['usage']['prompt_tokens']}-token prompt"


def t_concurrent():
    def one(i):
        a, b = 12 + i, 31 + 3 * i
        r = chat([{"role": "user", "content": f"What is {a} x {b}? Reply with only the number."}])
        return str(a * b) in (msg(r).get("content") or "")
    t = time.time()
    with ThreadPoolExecutor(8) as ex: res = list(ex.map(one, range(8)))
    assert all(res), f"{res.count(False)} of 8 simultaneous requests were wrong or failed"
    return f"8 of 8 simultaneous requests correct in {time.time()-t:.1f}s"


def speed():
    t = time.time(); first = None; n = 0
    r = call("/v1/chat/completions", {"model": MODEL, "stream": True, "max_tokens": 800, "temperature": 0.6, "ignore_eos": True,
             "stream_options": {"include_usage": True},
             "messages": [{"role": "user", "content": "Write a long story about a lighthouse keeper."}]}, stream=True)
    toks = 0
    for line in r:
        line = line.decode().strip()
        if not line.startswith("data:") or line[5:].strip() == "[DONE]": continue
        j = json.loads(line[5:])
        if j.get("usage"): toks = j["usage"]["completion_tokens"]
        ch = j.get("choices")
        if ch and first is None and ((ch[0].get("delta") or {}).get("content") or (ch[0].get("delta") or {}).get("reasoning_content") or (ch[0].get("delta") or {}).get("reasoning")):
            first = time.time()
    end = time.time(); toks = toks or 1
    tps = (toks - 1) / max(end - first, 1e-6) if first else 0
    return f"{tps:.1f} tokens/s single stream ({toks} tokens, first token after {(first or end)-t:.2f}s)"


ALL = {"health": t_health, "models": t_models, "chat": t_chat, "stream": t_stream, "tools": t_tools,
       "json": t_json, "long": t_long, "concurrent": t_concurrent, "speed": speed}
TESTS = [x for t in TESTS for x in (["health", "models", "chat", "stream", "tools", "json", "long", "concurrent"] if t == "all" else [t])]
bad = 0
for name in TESTS:
    try:
        print(f"PASS {name} {ALL[name]()}", flush=True)
    except urllib.error.HTTPError as e:
        bad += 1; print(f"FAIL {name} HTTP {e.code}: {e.read().decode()[:200]}", flush=True)
    except Exception as e:  # noqa
        bad += 1; print(f"FAIL {name} {type(e).__name__}: {str(e)[:200]}", flush=True)
sys.exit(1 if bad else 0)
