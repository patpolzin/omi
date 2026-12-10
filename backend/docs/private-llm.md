# Private LLM providers: Maple and local servers

A self-hosted Omi backend can send its language-model work to a provider you choose instead of OpenAI:

- **Maple**: [Maple Proxy](https://maple.ai/docs/proxy/api), an OpenAI-compatible endpoint in front of models that run
  in secure enclaves.
- **Local**: any OpenAI-compatible server you run yourself, such as Ollama, LM Studio, vLLM or llama.cpp, on the same
  machine or on another machine of your tailnet.

One variable, `PRIVATE_LLM_PROVIDER`, turns this on. Unset, nothing changes.

## What moves and what stays

Private mode moves the work that goes through the LLM gateway's OpenAI lanes. It leaves alone the features the private
providers have no equivalent for; each of those still calls its own provider, and only if that provider's key is set.

| Work | Goes to | In private mode |
|---|---|---|
| Conversation summaries, memories, action items, chat and its agent, proactive notifications, app selection, translation, trends, daily recaps, and the other generation features | The private provider | Always |
| Text embeddings | The private provider | When private embeddings are on (the default with Maple). Otherwise OpenAI |
| A user's own provider key (BYOK) | That provider, with the user's key | Unchanged. Private embeddings ignore BYOK |
| Web search in chat | Perplexity | Only with `PERPLEXITY_API_KEY` |
| Files attached in chat | OpenAI stores every attachment and answers questions about documents. The private vision model answers questions about images | Only with `OPENAI_API_KEY`; without it attachments fail |
| Speech synthesis | Gemini | Only with `GEMINI_API_KEY` |
| Desktop app routes: `desktop-*` lanes, realtime, voice relay | Gemini and OpenAI | Only with their keys |
| Dream lanes | Gemini | Only with `GEMINI_API_KEY` |
| Jev lanes (off unless enabled) | OpenRouter | Only with `OPENROUTER_API_KEY` |
| Anthropic messages route | Anthropic | Only with `ANTHROPIC_API_KEY` |
| Speech-to-text | Its own provider | Not part of private mode. The phone app transcribes on the device by default |

A private lane has no fallback. If the private provider fails, the request fails; it is never retried on a cloud
provider.

To close one of the remaining exits, leave its key unset. `scripts/check_private_llm.py` ends with a `NOTE` for every
other provider that still holds a key.

## Set up Maple

1. Get a Maple API key and run Maple Proxy on the machine that runs the LLM gateway. The proxy listens on
   `127.0.0.1:8080` and takes plain HTTP from its callers, so keep it on that machine. Maple's
   [configuration page](https://maple.ai/docs/proxy/configuration) has the release binaries and their checksums. With
   Docker:

   ```bash
   docker run --rm -p 127.0.0.1:8080:8080 ghcr.io/mapleprivacylabs/maple-proxy:latest
   ```

   The Docker image expects every request to carry the key, which the gateway does. Pin the tag or digest you have
   tested before you rely on it.

2. Give the backend and the gateway the same settings:

   ```bash
   PRIVATE_LLM_PROVIDER=maple
   MAPLE_API_KEY=...        # needed by the gateway only; the backend never holds it
   ```

   The defaults are `gpt-oss-120b` for heavy work, `glm-5-3-flash` for light work and images, and
   `nomic-embed-text` (768 values) for embeddings.

3. Run the check from `backend/`, with that environment loaded:

   ```bash
   python scripts/check_private_llm.py
   ```

   It asks the provider for what Omi needs: a model list, a completion from each model, a picture read by the vision
   model, JSON for a schema, a tool call and an embedding. Each prints `PASS`, `FAIL` or `SKIP`.

4. Restart the backend and the gateway. The gateway's `/ready` then reports `managed_chat_provider: maple`, or answers
   503 while the key is missing.

## Set up a local server

Model names differ on every server, so the heavy and light models have no default. With Ollama:

```bash
PRIVATE_LLM_PROVIDER=local
LOCAL_LLM_BASE_URL=http://127.0.0.1:11434/v1   # the default
PRIVATE_LLM_MODEL_HEAVY=gpt-oss:20b            # as `ollama list` names it
PRIVATE_LLM_MODEL_LIGHT=llama3.2:3b
PRIVATE_LLM_MODEL_VISION=llama3.2-vision       # optional; defaults to the heavy model
```

The models above are examples. Choose by these needs:

- The **heavy** model must call tools and return JSON for a schema. The chat agent, memories and summaries depend on
  both.
- The **vision** model must read images. It serves the image features, and any other request that carries images:
  conversation notes with screen frames go to it instead of the heavy model.
- **Context length.** Ollama cuts a prompt to its context window without an error, and its default window can be as
  small as 4096 tokens. A long conversation then loses its beginning. Start the server with a larger one, for example
  `OLLAMA_CONTEXT_LENGTH=32768 ollama serve`.
- `LOCAL_LLM_API_KEY` is optional. Set it if your server checks one.

Embeddings stay with OpenAI unless you name a local model and its size:

```bash
PRIVATE_LLM_EMBEDDING_MODEL=nomic-embed-text
PRIVATE_LLM_EMBEDDING_DIMENSIONS=768
```

Then run `python scripts/check_private_llm.py` and restart, as for Maple.

### A server elsewhere on your tailnet

Point the URL at the machine's Tailscale name or address:

```bash
LOCAL_LLM_BASE_URL=http://gpu-box.your-tailnet.ts.net:11434/v1
```

Ollama listens on `127.0.0.1` only. On the model machine, bind it to the Tailscale address
(`OLLAMA_HOST=100.x.y.z:11434 ollama serve`) rather than to every interface.

A plain `http://` URL is accepted for loopback, private networks (RFC 1918), the Tailscale range, `*.ts.net` names and
single-label names such as a Compose service. Tailscale encrypts that traffic itself. Any other host must use
`https://`, because the key and every prompt would otherwise cross the network in the clear.

## The phone app

Private mode covers the backend's language models. Speech is the phone's share of the same promise: the app
transcribes on the device by default and sends the backend text, not audio. Build it with
`--dart-define=OMI_ON_DEVICE_FIRST=false` to return to cloud transcription.

To reach a backend at home, join the phone and the backend's machine to one tailnet. `tailscale serve` then puts HTTPS
with a real certificate in front of the backend:

```bash
tailscale serve --bg 8000
```

It prints the address to give the app, `https://<machine>.<tailnet>.ts.net/`. Build the `dev` flavor with the
`local_dev` profile, as `app/README.md` describes; that profile accepts a `*.ts.net` name, a Tailscale address and any
loopback or private address.

## Settings

Set these for the backend and for the gateway alike. The backend uses them to route; the gateway uses them to call.

| Variable | Meaning | Default |
|---|---|---|
| `PRIVATE_LLM_PROVIDER` | `maple` or `local` | Unset: private mode is off |
| `MAPLE_BASE_URL` | Maple Proxy endpoint | `http://127.0.0.1:8080/v1` |
| `MAPLE_API_KEY` | Maple key. Gateway only | Required for `maple` |
| `LOCAL_LLM_BASE_URL` | Local server endpoint | `http://127.0.0.1:11434/v1` |
| `LOCAL_LLM_API_KEY` | Local server key. Gateway only | Optional |
| `PRIVATE_LLM_MODEL_HEAVY` | Model for summaries, memories, chat, tools | Maple: `gpt-oss-120b`. Local: required |
| `PRIVATE_LLM_MODEL_LIGHT` | Model for short, frequent calls | Maple: `glm-5-3-flash`. Local: required |
| `PRIVATE_LLM_MODEL_VISION` | Model for image-reading features | Maple: `glm-5-3-flash`. Local: the heavy model |
| `PRIVATE_LLM_EMBEDDINGS` | `on` or `off`: whether text embeddings use the private provider | On when an embedding model is known |
| `PRIVATE_LLM_EMBEDDING_MODEL` | Embedding model | Maple: `nomic-embed-text`. Local: none |
| `PRIVATE_LLM_EMBEDDING_DIMENSIONS` | Values in one vector. Required with a model other than the default | Maple: `768` |
| `PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS` | Longest text sent to the embedding model, in tokens | `2000` |
| `PRIVATE_LLM_STRUCTURED_OUTPUT` | `json_schema` or `prompt`: how a JSON schema is asked for | `json_schema` |
| `PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS` | Time allowed for one request | `120` |

A setting that cannot be read stops the process with a message that names the variable.

## Embeddings and the vector index

A vector index is created for one vector size, and vectors from two models cannot be compared. OpenAI's
`text-embedding-3-large` produces 3072 values; `nomic-embed-text` produces 768.

- **A new deployment:** create the Pinecone index at the private size (768 for the Maple default) before first use.
- **A deployment that already holds vectors:** either keep OpenAI embeddings (`PRIVATE_LLM_EMBEDDINGS=off`), or create a
  new index at the private size and re-embed. Nothing here migrates vectors, and pointing the backend at an index of
  the wrong size makes every search and every write fail.

The check script compares the index with the setting when `PINECONE_API_KEY` and `PINECONE_INDEX_NAME` are set.

## Structured output

Eight features ask for JSON that matches a schema. In `json_schema` mode the gateway sends the schema as
`response_format`, which Ollama documents. Maple's API reference does not mention `response_format`. If the check
script's `structured output` lines fail, set `PRIVATE_LLM_STRUCTURED_OUTPUT=prompt`: the gateway then writes the schema
into the prompt and asks for JSON alone.

## What the gateway changes in a request

Requests are built for OpenAI first. On a private lane the gateway then keeps only the fields these providers document:
it drops `service_tier`, `store`, `user` and the prompt-cache fields, renames `max_completion_tokens` to `max_tokens`,
and sends `reasoning_effort` only to `gpt-oss` models, as `low`, `medium` or `high`.

A request that carries images goes to the vision model, whatever feature sent it. Features are routed by name, but a
text feature can still be handed images, and a text-only model would refuse the whole request.

## Not verified

These were built from the providers' documentation and tested against stand-ins, not against the real services:

- No request has been sent to a live Maple account. Whether its models honor `response_format` and call tools is for
  the check script to tell you.
- No request has been sent to a live Ollama, LM Studio, vLLM or llama.cpp server.
- Some local servers put a model's reasoning in the answer between `<think>` tags. Nothing strips it; choose a model
  or a server setting that keeps reasoning out of the content.
- Prompts were tuned for OpenAI models. Expect weaker structure and missed tool calls from small models; the heavy
  model matters most.
- A backend started with no `OPENAI_API_KEY` at all has not been run end to end.
