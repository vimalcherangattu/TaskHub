#!/usr/bin/env python3
"""Pick live free models and write the LiteLLM config (Tharavad office server).

Free model ids change and retire often (the 5 Dec 404 was two retired ids). So instead of
hard-coding them, this asks each provider that has a key in secrets.env for its current model
list, picks the preferred ones, sends each a one-line test, and writes llm/config.yaml with only
the models that answered. Run weekly by office-llm-pick.timer, and by hand after adding a key.

Aliases written:
  free-fast  : every cloud model that passed (shuffled), falls back to free-local
  free-qwen  : Qwen models only (cloud first, then the local one)
  free-local : Qwen on this server via Ollama (slow, small, never rate-limited, nothing leaves the box)

Standard library only. Prints a one-line summary; never prints keys.
"""
import json, os, re, sys, urllib.request, urllib.error

HOME = os.environ.get("OFFICE_HOME", "/opt/office")
OUT = os.path.join(HOME, "llm", "config.yaml")
LOCAL_MODEL = os.environ.get("LOCAL_MODEL", "qwen3:1.7b")


def secret(name):
    try:
        with open(os.path.join(HOME, "secrets.env")) as f:
            for line in f:
                k, _, v = line.strip().partition("=")
                if k == name:
                    return v.strip()
    except OSError:
        pass
    return ""


def http(url, headers=None, body=None, timeout=30):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json", "User-Agent": "tharavad-office",
                                          **(headers or {})}, method="POST" if body is not None else "GET")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


# provider: (key name, models url, chat url, litellm prefix, preference regexes in order, auth style)
PROVIDERS = {
    "cerebras": ("CEREBRAS_API_KEY", "https://api.cerebras.ai/v1/models", "https://api.cerebras.ai/v1/chat/completions",
                 "cerebras", [r"qwen-?3.*235", r"gpt-oss-120b", r"qwen-?3", r"llama.*70b"], "bearer"),
    "groq": ("GROQ_API_KEY", "https://api.groq.com/openai/v1/models", "https://api.groq.com/openai/v1/chat/completions",
             "groq", [r"gpt-oss-120b", r"qwen.*qwen3-32b|qwen3", r"llama-3\.3-70b", r"llama.*70b"], "bearer"),
    "openrouter": ("OPENROUTER_API_KEY", "https://openrouter.ai/api/v1/models",
                   "https://openrouter.ai/api/v1/chat/completions", "openrouter",
                   [r"qwen/qwen3.*235.*:free$", r"qwen/qwen3.*:free$", r"deepseek.*:free$", r"gpt-oss.*:free$",
                    r"llama.*70b.*:free$"], "bearer"),
    "mistral": ("MISTRAL_API_KEY", "https://api.mistral.ai/v1/models", "https://api.mistral.ai/v1/chat/completions",
                "mistral", [r"^mistral-small-latest$", r"^mistral-medium-latest$"], "bearer"),
    "gemini": ("GEMINI_API_KEY", "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200",
               "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", "gemini",
               [r"^gemini-[\d.]+-flash$", r"^gemini-[\d.]+-flash-lite$", r"^gemini-flash-latest$"], "gemini"),
}
PER_PROVIDER = 2


def model_ids(name, key):
    _, url, _, _, _, auth = PROVIDERS[name]
    if auth == "gemini":
        data = http(url + "&key=" + key)
        return [m["name"].split("/", 1)[1] for m in data.get("models", [])
                if "generateContent" in m.get("supportedGenerationMethods", [])]
    data = http(url, {"Authorization": "Bearer " + key})
    return [m["id"] for m in data.get("data", [])]


def ver(s):
    return [int(x) for x in re.findall(r"\d+", s)][:3]


def choose(name, ids):
    picks = []
    for pat in PROVIDERS[name][4]:
        hits = sorted((i for i in ids if re.search(pat, i, re.I) and i not in picks), key=ver, reverse=True)
        picks += hits[:1]
        if len(picks) >= PER_PROVIDER:
            break
    return picks


def works(name, key, model):
    _, _, chat, _, _, auth = PROVIDERS[name]
    hdr = {"Authorization": "Bearer " + key}
    try:
        r = http(chat, hdr, {"model": model, "max_tokens": 20,
                             "messages": [{"role": "user", "content": "Reply with the word ok."}]}, timeout=60)
        return bool(r.get("choices"))
    except (urllib.error.HTTPError, urllib.error.URLError, OSError, ValueError, KeyError):
        return False


def local_ok():
    try:
        tags = http("http://127.0.0.1:11434/api/tags", timeout=5)
        return any(m.get("name", "").startswith(LOCAL_MODEL.split(":")[0]) for m in tags.get("models", []))
    except (urllib.error.URLError, OSError, ValueError):
        return False


def main():
    live, report = [], []
    for name, spec in PROVIDERS.items():
        key = secret(spec[0])
        if not key:
            report.append(f"{name}: no key")
            continue
        try:
            picks = choose(name, model_ids(name, key))
        except Exception as e:  # noqa: BLE001 - one bad provider must not stop the rest
            report.append(f"{name}: list failed ({type(e).__name__})")
            continue
        ok = [m for m in picks if works(name, key, m)]
        live += [(name, m) for m in ok]
        report.append(f"{name}: {', '.join(ok) or 'none answered'}")
    has_local = local_ok()
    report.append(f"local: {LOCAL_MODEL if has_local else 'not running'}")

    lines = ["# Written by llm/pick_models.py; do not edit by hand (it is rewritten weekly).",
             "# Bulk, low-stakes work only; Claude checks results. Never Zenara, private notes or customer data.",
             "model_list:"]

    def entry(alias, prov, model):
        spec = PROVIDERS[prov]
        lines.append(f"  - model_name: {alias}")
        lines.append(f"    litellm_params: {{ model: \"{spec[3]}/{model}\", api_key: os.environ/{spec[0]} }}")

    for prov, m in live:
        entry("free-fast", prov, m)
        if "qwen" in m.lower():
            entry("free-qwen", prov, m)
    if has_local:
        for alias in ("free-local", "free-qwen") + (() if live else ("free-fast",)):
            lines.append(f"  - model_name: {alias}")
            lines.append(f"    litellm_params: {{ model: \"ollama_chat/{LOCAL_MODEL}\", api_base: \"http://ollama:11434\" }}")
    lines += ["router_settings:", "  routing_strategy: simple-shuffle", "  num_retries: 2", "  allowed_fails: 3",
              "  cooldown_time: 60"]
    if has_local and live:
        lines += ["  fallbacks: [{\"free-fast\": [\"free-local\"]}, {\"free-qwen\": [\"free-local\"]}]"]
    if not live and not has_local:
        print("no free model answered; config left as it was. " + "; ".join(report))
        sys.exit(1)
    tmp = OUT + ".tmp"
    with open(tmp, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.replace(tmp, OUT)
    os.chmod(OUT, 0o644)
    print(f"{len(live)} cloud models live. " + "; ".join(report))


if __name__ == "__main__":
    main()
