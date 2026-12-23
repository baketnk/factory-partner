# Model adapters

`partner.models` uses the Python 3.11 standard library. It sends JSON over HTTP, asks for JSON in chat responses, and returns data without executing tool calls or actions.

## OpenAI-compatible chat

```python
from partner.models import choose, complete

config = {
    "model": "your-chat-model",
    "url": "https://provider.example/v1/chat/completions",
    "key_env": "FACTORY_MODEL_TOKEN",
    "timeout": 20,
}

summary = complete(config, "Summarize the inventory as a JSON object.", {"ore": 4})
next_step = choose(config, {"ore": 4}, ["wait", "smelt"])
```

- `model` and `url` are required. Use the full endpoint URL; the adapter does not append a path.
- Omit `key_env` for a server that needs no authentication. Otherwise set the named environment variable to the bearer token. A missing or empty variable is an error. Do not put secrets in the URL, model name, or payload.
- `timeout` is a socket timeout in seconds (default `30`, greater than `0` and at most `300`), not an overall deadline. Requests are not retried.
- HTTPS uses normal certificate verification. Plain HTTP is allowed only on loopback addresses, such as `127.0.0.1` or `[::1]`; `localhost` connects to `127.0.0.1`. The adapter does not follow redirects or use environment proxies.
- `complete` expects a chat completion with a JSON object in `choices[0].message.content`, without Markdown fences. It adds a JSON instruction to the system message rather than requiring provider-specific JSON mode. `choose` sends the context and menu as data and accepts only `{"choice":"<offered name>"}` with an exact, case-sensitive match. Menus must contain distinct non-blank names.

## Optional native D3-Flash

Only `choose` switches backends. Set `kind` to `d3` and provide the full URL of a separately hosted D3-Flash native endpoint. No D3 client package is required. Replace the hostname and path below with those of your server:

```python
next_step = choose({
    "kind": "d3",
    "model": "vllm-sr/d3-flash",
    "url": "http://127.0.0.1:8000/decide",
    "timeout": 5,
}, {"ore": 4}, ["wait", "smelt"])
```

The adapter POSTs a native request shaped like this (`instructions` abbreviated):

```json
{
  "model": "vllm-sr/d3-flash",
  "state": {"ore": 4},
  "questions": {
    "next_action": {
      "type": "choice",
      "instructions": "Select exactly one of the offered choices using the supplied context.",
      "criteria": {"wait": "wait", "smelt": "smelt"}
    }
  }
}
```

The server returns, for example:

```json
{
  "answers": {
    "next_action": {
      "choice": "smelt",
      "probabilities": {"wait": 0.1, "smelt": 0.9}
    }
  }
}
```

The probabilities must cover exactly the offered names, lie in `[0, 1]`, and sum to one within rounding tolerance. The returned name must be tied for or have the highest probability (within `0.000001`). The adapter does not invent a fallback choice.

Configuration, transport, and invalid-response errors raise `partner.models.ModelError`. Provider HTTP errors report the status without forwarding the body or redirect target. Response bodies are limited to 1 MiB. Only send context you are willing to disclose to the configured server.

Run the fake-localhost tests without provider credentials:

```sh
python3 -B -m unittest discover -s tests -p test_models.py
```
