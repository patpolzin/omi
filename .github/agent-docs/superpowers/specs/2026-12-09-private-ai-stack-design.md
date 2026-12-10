# Private AI Stack: Maple and Local LLM Providers, On-Device-First Transcription — Design

Date: 2026-12-09
Status: scope set by the owner's answers below; design awaiting review
Clients in scope: backend and the Flutter phone app. The macOS, Windows, and web clients are untouched.

## Goal

Run Omi so that speech is transcribed on the phone and language-model calls go to a
provider the owner controls: [Maple Proxy](https://maple.ai/docs/proxy/api), or any
OpenAI-compatible server reached on the local machine or over Tailscale (Ollama is the
reference). Cloud providers remain only for the surfaces a private provider cannot serve.

The owner decided four things before this design was written:

| Question | Decision |
|---|---|
| Where does Maple run? | Beside a self-hosted backend, as a provider in the backend's LLM gateway |
| What about surfaces Maple lacks? | Keep the existing providers, or point at a local or tailnet OpenAI-compatible server |
| How far does on-device transcription go this round? | Live capture, pendant-stored recordings, and Bee (AAC) and Friend (LC3) decoding |
| Which clients? | Phone app and backend |

## What Omi does today

**Capture.** The phone records from its own microphone or from a wearable over BLE:
Omi pendant and OpenGlass (Opus or PCM), Bee (AAC), Friend pendant (LC3), plus Plaud,
Fieldy, Limitless, Apple Watch, and Ray-Ban Meta. Audio streams to the backend
`/v4/listen` WebSocket, which decodes it, runs cloud speech-to-text, and returns live
segments. Wearables also store audio offline (SD card, flash pages, ring buffer); the
phone drains it later and uploads the audio files to `/v2/sync-local-files`.

**Understanding.** The backend turns a finished transcript into a conversation: title,
overview, action items, memories, a knowledge graph, daily recaps, goals, proactive
notifications, and chat over all of it. Every one of these is an LLM "feature" resolved
by `backend/utils/llm/model_config.py` and sent through the in-repo LLM gateway service
(`backend/llm_gateway`), which holds provider credentials and adapters for OpenAI,
OpenRouter, Perplexity, Gemini, and Anthropic. Embeddings (`text-embedding-3-large`,
3072 dimensions) go the same way and land in Pinecone.

**Phone interface.** Home and Tasks tabs with a chat sheet; pages for conversations,
offline sync, daily recaps, memories, action items, apps and MCP, goals, search, phone
calls, people, integrations, data export and import, device settings and diagnostics,
firmware update (mcumgr and Nordic DFU), and transcription settings.

**Connectivity.** BLE to the wearable (audio service `19B10000-…`, battery `0x180F`,
device information `0x180A`), HTTPS and WebSocket to the backend, Firebase for sign-in
and push. A debug build can point at another backend; private addresses, including the
Tailscale range `100.64.0.0/10`, may use plain HTTP.

**Private pieces that already exist.** The phone app has an on-device speech engine
(Apple SpeechAnalyzer or Parakeet on iOS, whisper.cpp on Android). `SttModeResolver`
can route live capture to it; the backend accepts the resulting text through
`suggested_transcript` on `/v4/listen` and through `POST /v1/conversations/from-segments`.
A second subsystem (`app/lib/services/on_device/`) transcribes recordings kept on the
phone and uploads only the text.

## Gaps against the goal

1. **No private LLM provider.** Nothing in the backend knows Maple or a local server.
   Pointing `OPENAI_BASE_URL` at Maple fails: lanes pin OpenAI model names, send
   `service_tier: flex` and prompt-cache fields, and expect 3072-dimension embeddings.
2. **On-device transcription is off.** It is gated by a default-off flag and by the
   hosted plan's allowance. The background transcriber is gated by a PostHog experiment
   that a self-hosted build never receives.
3. **Stored recordings always leave the phone as audio.** Every pendant drain funnels
   through `persistDeviceChunk`, which uploads the audio.
4. **Bee and Friend audio cannot be decoded on the phone.** The app has no AAC or LC3
   decoder, so on-device transcription reports `unsupported_codec_on_device`.
5. **Tailscale names are rejected.** The backend-URL validator accepts Tailscale
   addresses over HTTP but rejects MagicDNS names (`*.ts.net`).

## Design

### 1. Backend: private LLM providers

**Configuration.** One pure module, `backend/config/private_llm.py`, parses the
environment into a frozen settings object. Both the backend and the gateway read it, so
the two cannot disagree.

| Variable | Meaning | Default |
|---|---|---|
| `PRIVATE_LLM_PROVIDER` | `maple`, `local`, or unset | unset: behavior is unchanged |
| `MAPLE_BASE_URL`, `MAPLE_API_KEY` | Maple Proxy endpoint and key | `http://127.0.0.1:8080/v1`; key required |
| `LOCAL_LLM_BASE_URL`, `LOCAL_LLM_API_KEY` | Any OpenAI-compatible server | `http://127.0.0.1:11434/v1`; key optional |
| `PRIVATE_LLM_MODEL_HEAVY` / `_LIGHT` / `_VISION` | Model per tier | Maple: `gpt-oss-120b` / `glm-5-3-flash` / `glm-5-3-flash`. Local: heavy and light required, vision falls back to heavy |
| `PRIVATE_LLM_EMBEDDINGS` | `on` or `off`: whether text embeddings use the private provider | On when an embedding model is known |
| `PRIVATE_LLM_EMBEDDING_MODEL`, `PRIVATE_LLM_EMBEDDING_DIMENSIONS` | Embedding model and vector size | Maple: `nomic-embed-text`, 768. Local: unset keeps OpenAI embeddings |
| `PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS` | Longest text sent to the embedding model | 2000 |
| `PRIVATE_LLM_STRUCTURED_OUTPUT` | `json_schema` or `prompt` | `json_schema` |
| `PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS` | Time allowed for one request | 120 |

A value that cannot be parsed stops the backend at startup with a message naming the
variable. A missing key does not: the gateway starts, answers `/ready` with 503, and
fails each private request with a configuration error.
A plain `http://` URL is accepted only for loopback, RFC 1918 addresses, the Tailscale
range, `*.ts.net`, and single-label names such as a Compose service. Any other host
must use `https://`; Maple's documentation requires the same.

**Routing.** `model_config.py` stays the single source of truth for feature → (model,
provider). When a private provider is set, an overlay rewrites every text feature of the
active profile to the private provider at its tier: features that use the Luna model
become heavy, `gpt-5-nano` features become light, and image-reading features
(`file_chat_vision`, `openglass`, `screen_frame_judge`) become vision.
The pinned `fair_use` classifier follows. Per-user BYOK keys keep their present
precedence. One feature stays on OpenAI: `file_chat_documents`, whose request names a
document by its OpenAI file id, which no other provider can read.

**Gateway.** `ProviderRegistry` gains `maple` and `local`, both instances of the
existing `OpenAICompatibleChatCompletionProvider`. Private lanes:

- skip `generated_route_overrides.yaml`, which pins OpenAI models;
- declare streaming and stream-usage support;
- send only fields the provider documents: `service_tier`, `prompt_cache_*`, `store`,
  and `user` are dropped, `max_completion_tokens` becomes `max_tokens`, and
  `reasoning_effort` goes to `gpt-oss` models as `low`, `medium` or `high`; a local
  server is also sent `none` unchanged, which Ollama and vLLM document as turning
  thinking off;
- send any request that carries images to the vision model, because a text feature can
  be handed images (conversation notes take screen frames) and a text-only model would
  refuse the request;
- ask for structured output as `response_format`, or, in `prompt` mode, by writing the
  schema into the prompt for providers that reject that field;
- have **no cross-provider fallback**. A private lane that fails returns its error; it
  never retries on a cloud provider. This is a fail-closed choice, so no fallback
  telemetry is added.

**Embeddings.** With a private embedding model set, the `openai-embeddings` lane points
at the private provider and one accessor supplies the vector dimension, replacing the
hard-coded `3072`. The Pinecone index must be created at that dimension. A deployment
that already holds 3072-dimension vectors must re-embed or keep OpenAI embeddings; this
change does not migrate vectors. Private embeddings ignore BYOK and are never retried
against OpenAI, whose vectors have another size.

**Surfaces that stay on existing providers.** Maple has no web search, image
generation, speech synthesis, realtime voice, Anthropic Messages API, or file upload.
Those features keep their present provider and work only if its key is set; with no key
they fail as they do today on any deployment missing that key. The Jev decision lanes
are off unless `CONVERSATION_RELEVANCE_JEV_PERCENT` is set and are left alone. Two
exits do not follow the key rule, and the guide says so: Gemini's Vertex AI lanes take
no key and use the process's Google Cloud credentials whenever `GOOGLE_CLOUD_PROJECT`
is set, and a chat attachment is stored at OpenAI whichever model answers about it.

**Operator tooling.** `backend/scripts/check_private_llm.py` calls the configured
provider's `/models`, then asks each model for a completion and for structured output,
the vision model to read a picture, and the heavy model for a tool call; it requests one
embedding, checks the Pinecone index dimension, and prints a pass or fail line for each.
It builds its requests with the gateway's own sanitizer, so it sends what the gateway
sends. Last, it asks the running gateway's `/ready` which provider serves chat and text
embeddings, because a gateway started without the settings still answers, with OpenAI.
`backend/docs/private-llm.md` documents setup for Maple, Ollama, and a tailnet
host, and the environment template gains the new variables.

### 2. Phone: on-device-first transcription

A build-time switch, `OMI_ON_DEVICE_FIRST` (a dart-define, on by default in this
fork), closes every route by which raw audio reaches Omi's speech service:

1. **Live socket.** `SttModeResolver` skips the plan allowance and always answers
   on-device. If the engine or its model is not ready, capture is **blocked** with the
   existing setup prompt; it does not fall back to the cloud. A custom speech-to-text
   provider the user configured explicitly is still honored.
2. **Native background streamer.** Background Mode's native streamer sends pendant
   audio straight to the backend. It stays off unless the user's own provider allows
   raw audio.
3. **Uploads.** Live safety copies are already marked phone-only when the resolver
   picks the on-device route. Stored recordings are covered in the next section.

The on-device background transcriber runs without the PostHog experiment and starts
enabled. With the switch off, behavior is identical to upstream.

The Transcription settings page follows the switch. For the default source it says
audio is processed locally, in place of the premium-minutes and speaker-label text that
describes Omi's speech service, and it offers the hosted Parakeet engine only when that
was chosen earlier: the engine choice changes nothing when live speech never reaches Omi.

### 3. Phone: stored recordings transcribed on the phone

`LocalWalSync.addExternalWal` is the one seam every recording from outside the live
session passes through: pendant storage drains (through `persistDeviceChunk`) and
native batch files. Under the switch it marks each one `onDeviceOnly` and
`capturedOnDeviceOnly`, which excludes it from every upload drain and leaves it for
`OnDeviceRunner`. The runner transcribes it and posts the text to
`/v1/conversations/from-segments` under the idempotent session id `ondevice-<wal id>`.

Two invariants hold and are covered by tests:

- **The runner does not repeat the live route's work.** A recording made during a
  live session belongs to that session. The runner takes it only when the session
  judged it uncovered, or when the session is over and fifteen minutes have passed
  with no verdict (audio captured while the engine was not ready, or a session that
  died). The second case can repeat a transcript after a crash; the alternative is
  audio that is never transcribed.
- **An imported recording cannot revert to cloud upload.** The legacy repair
  `repairLegacyImportedCustody` leaves recordings alone when `capturedOnDeviceOnly`
  is set.

On-device transcripts carry no speaker diarization; the backend's from-segments path
already accepts that.

### 4. Phone: LC3 and AAC decoding

Both decoders implement the existing `IAudioTranscoder` interface and produce 16 kHz
mono WAV, the format the on-device engines take. `isCodecSupportedForCustomStt` then
admits `lc3FS1030` on every route and `aac` on the buffered ones.

- **LC3 (Friend pendant): a pure-Dart decoder** for 16 kHz, 10 ms frames, ported from
  Google's Apache-2.0 `liblc3`. Pure Dart needs no native build changes and can be
  proven here: tests decode vectors produced by the reference encoder (`lc3py`, already
  a backend dependency) and compare against the reference decoder's output.
- **AAC (Bee): the platform decoder**, through the `audio_decoder` package (MIT;
  MediaCodec on Android, AVFoundation on iOS). Bee already delivers whole ADTS frames, so
  the transcoder joins a buffer of them into one stream and hands the bytes over. A
  software AAC decoder in Dart was rejected as far too large for the benefit.
  - The platform call is asynchronous and `IAudioTranscoder` is not. The buffered speech
    socket and the background transcriber await `decodeFrames`; a streaming provider
    cannot wait, so AAC stays unsupported there and the existing refusal applies.
  - `BleAudioCodec.getFramesPerSecond()` answers 100 for AAC, which is wrong (a 16 kHz
    frame lasts 64 ms). AAC time comes from the ADTS header instead.
- **Never held back.** On an on-device-first build the live route is already the phone,
  so the on-device controller never keeps live audio for the background transcriber
  (`shouldKeepAudioLocal` is false) and the native writers record no overflow copy. An
  earlier draft held frames back whenever the phone kept a copy; review showed that the
  native writer also records Friend, so a Friend conversation was transcribed twice.
  Bee leaves no recording on the phone. Friend leaves one only in batch mode, as an
  `lc3_fs1030` file that the background transcriber decodes.

### 5. Connectivity

- The debug-build backend-URL override treats `*.ts.net` as private, as `Env`'s local
  routing already does.
- Maple Proxy and a whisper.cpp server both default to port 8080. They collide only when
  run on one machine; the setup document says to move one of them.
- Documentation recommends `tailscale serve` (HTTPS with a real certificate) for
  reaching a home backend from the phone, and a tailnet address for reaching Maple or
  Ollama from the backend.

### 6. Review-and-improve pass

After the features land, the backend and phone changes go through the review skills
(code, security, architecture, UI, accessibility). Findings are verified against the
code before any fix; unverified findings are reported, not acted on.

## Testing and verification

| Area | Proof available in this workspace | Not provable here |
|---|---|---|
| Private provider config and routing | Hermetic unit tests: parser, overlay, lanes, request sanitizing, no-fallback, embedding dimension; existing gateway guardrail tests | A live Maple call (no key), so structured output and tool calling on Maple are unverified; the check script exists for the owner to run |
| On-device-first resolver and custody | Dart unit tests | Behavior on a real phone and pendant |
| LC3 decoder | Dart tests against reference vectors | Audio from a real Friend pendant |
| AAC decoder | Dart tests for framing and the conversion call, with the plugin mocked | The native decode itself; Android and iOS builds (no Android SDK or Xcode here) |

Repository gates apply: backend `black` and the targeted pytest suites, `flutter analyze`
and `bash app/test.sh`, `scripts/l10n.py` for new strings, and `make preflight`.

## Out of scope

- The macOS, Windows, and web clients.
- Migrating existing 3072-dimension vectors.
- Private replacements for web search, image generation, speech synthesis, and
  realtime voice.
- Speaker diarization for on-device transcripts.
- LC3 frame sizes other than 16 kHz / 10 ms.

## Risks

- **Model quality.** Prompts were tuned for OpenAI models. Open-weight models may
  produce weaker structure or miss tool calls; `PRIVATE_LLM_STRUCTURED_OUTPUT=prompt`
  and the per-tier model variables are the levers.
- **Maple's limits.** Maple enforces plan usage limits (403 `usage_limit_reached`) and
  bounds context per model; heavy background features can exhaust a plan.
- **Unbuilt native paths.** The AAC path and all Android and iOS builds are untested
  until the owner builds the app.
