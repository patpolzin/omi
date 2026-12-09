# Backend Private LLM Providers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a self-hosted backend serve its language-model features from Maple Proxy or any local/tailnet OpenAI-compatible server, with no cloud fallback.

**Architecture:** One pure settings module read by both processes. The backend's feature map (`model_config.py`) is rewritten by an overlay so it stays the single source of truth; the gateway registers the private provider, generates private lanes from that map, rewrites its two hand-written OpenAI lanes, and trims each outgoing request to fields the provider documents.

**Tech Stack:** Python 3.11+, FastAPI gateway, httpx, pytest. Spec: `.github/agent-docs/superpowers/specs/2026-12-09-private-ai-stack-design.md` §1.

## Global Constraints

- With `PRIVATE_LLM_PROVIDER` unset, every existing test passes unchanged and no request changes shape.
- A private lane never falls back to another provider: `fallbacks` is `[]`.
- Plain `http://` base URLs are accepted only for loopback, RFC 1918, `100.64.0.0/10`, IPv6 ULA, `*.ts.net`, `*.local`, `*.internal`, `host.docker.internal`, and single-label hosts.
- Secrets are read from the environment by the gateway only; never logged, never placed in route artifacts.
- Format with `black --line-length 120 --skip-string-normalization`.
- Test command prefix (from `backend/`): `ENCRYPTION_SECRET=omi_ZwB2ZNqB2HHpMK6wStk7sTpavJiPTFg7gXUHnc4tFABPU6pZ2c2DKgehtfgi4RZv OPENAI_API_KEY=test-openai-key-not-real .venv/bin/python -m pytest -p no:langsmith_plugin -q`

## File Structure

| File | Change | Responsibility |
|---|---|---|
| `backend/config/private_llm.py` | create | Parse and validate the environment into `PrivateLLMSettings` |
| `backend/utils/llm/model_config.py` | modify | `apply_private_overlay`; private request deadline |
| `backend/utils/llm/gateway_resilience.py` | modify | Default first-byte deadline follows the private setting |
| `backend/utils/llm/clients.py` | modify | Embeddings always use the gateway lane when private embeddings are on; vector size accessor |
| `backend/utils/llm/gateway_client.py` | modify | Embedding input limit follows the private setting |
| `backend/utils/app_integrations.py` | modify | Replace `[0] * 3072` with the accessor |
| `backend/llm_gateway/gateway/private_requests.py` | create | `sanitize_private_request` |
| `backend/llm_gateway/gateway/executor.py` | modify | Call the sanitizer last in `_provider_request` |
| `backend/llm_gateway/gateway/providers.py` | modify | `default_api_key` for keyless local servers |
| `backend/llm_gateway/gateway/config_loader.py` | modify | Private capabilities, no OpenAI overrides, deadlines, static-lane rewrite, embeddings lane |
| `backend/llm_gateway/routers/dependencies.py` | modify | Register the private provider |
| `backend/llm_gateway/routers/openai_compatible.py` | modify | Ask private providers for stream usage |
| `backend/llm_gateway/routers/health.py` | modify | Readiness in private mode |
| `backend/scripts/check_private_llm.py` | create | Operator smoke check |
| `backend/docs/private-llm.md` | create | Setup guide and egress table |
| `backend/.env.template` | modify | New variables, commented |

## Interfaces

```python
# backend/config/private_llm.py
MAPLE = 'maple'; LOCAL = 'local'; PRIVATE_PROVIDERS = frozenset({MAPLE, LOCAL})
class PrivateLLMConfigError(ValueError): ...

@dataclass(frozen=True)
class PrivateLLMSettings:
    provider: str                       # 'maple' | 'local'
    base_url: str                       # validated, no trailing slash
    api_key_env: str                    # 'MAPLE_API_KEY' | 'LOCAL_LLM_API_KEY'
    default_api_key: str | None         # 'local' for LOCAL, None for MAPLE
    heavy_model: str
    light_model: str
    vision_model: str
    embedding_model: str | None         # None => embeddings stay on OpenAI
    embedding_dimensions: int | None
    embedding_max_input_tokens: int     # default 2000
    structured_output: str              # 'json_schema' | 'prompt'
    request_timeout_seconds: float      # default 120.0
    def model_for_tier(self, tier: str) -> str   # 'heavy' | 'light' | 'vision'
    @property
    def private_embeddings(self) -> bool

def load_private_llm_settings(env: Mapping[str, str] | None = None, *, require_credentials: bool = False) -> PrivateLLMSettings | None
def private_llm_settings() -> PrivateLLMSettings | None      # lru_cache over os.environ
def validate_base_url(url: str, *, variable: str) -> str
def is_private_provider(provider: str) -> bool

# backend/utils/llm/model_config.py
PRIVATE_VISION_FEATURES = frozenset({'file_chat_vision', 'openglass', 'screen_frame_judge'})
def apply_private_overlay(routes: Dict[str, Tuple[str, str]], settings: PrivateLLMSettings) -> Dict[str, Tuple[str, str]]
def private_tier(feature: str, model: str) -> str

# backend/llm_gateway/gateway/private_requests.py
def sanitize_private_request(provider_request: dict[str, Any], *, provider: str, structured_output: str) -> None

# backend/utils/llm/clients.py
def embedding_dimensions() -> int       # 3072, or the private setting
```

---

### Task 1: Settings parser

**Files:** create `backend/config/private_llm.py`, `backend/tests/unit/test_private_llm_config.py`.

- [ ] Write tests first, one behavior each:
  - unset or blank `PRIVATE_LLM_PROVIDER` returns `None`;
  - unknown provider raises `PrivateLLMConfigError` naming `PRIVATE_LLM_PROVIDER`;
  - Maple defaults: base URL `http://127.0.0.1:8080/v1`, models `gpt-oss-120b` / `glm-5-3-flash` / `glm-5-3-flash`, embeddings `nomic-embed-text` at 768, structured output `json_schema`, timeout 120.0;
  - Maple with `require_credentials=True` and no `MAPLE_API_KEY` raises; with `require_credentials=False` it does not;
  - local requires `PRIVATE_LLM_MODEL_HEAVY` and `PRIVATE_LLM_MODEL_LIGHT`; vision defaults to heavy; default base URL `http://127.0.0.1:11434/v1`; `default_api_key == 'local'`;
  - local embeddings are off unless both model and dimensions are set; one without the other raises;
  - `PRIVATE_LLM_EMBEDDINGS=off` turns Maple embeddings off;
  - URL table: `http://127.0.0.1:8080/v1`, `http://10.0.0.5:8080/v1`, `http://100.101.102.103:11434/v1`, `http://box.tailnet-name.ts.net:8080/v1`, `http://maple-proxy:8080/v1`, `http://[fd7a:115c:a1e0::1]:8080/v1`, `https://llm.example.com/v1` accepted; `http://llm.example.com/v1`, `http://8.8.8.8/v1`, `http://100.128.0.1/v1`, `ftp://127.0.0.1/v1`, `http://user:pw@127.0.0.1/v1`, `http://127.0.0.1/v1?x=1`, empty host rejected;
  - a trailing slash is removed;
  - bad `PRIVATE_LLM_EMBEDDING_DIMENSIONS`, `PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS`, `PRIVATE_LLM_STRUCTURED_OUTPUT` raise naming the variable.
- [ ] Run: `<prefix> tests/unit/test_private_llm_config.py` — expected: import error.
- [ ] Implement the module (pure: standard library only).
- [ ] Run again — expected: all pass. Commit `feat(backend): private LLM provider settings`.

### Task 2: Feature-map overlay and deadlines

**Files:** modify `backend/utils/llm/model_config.py`, `backend/utils/llm/gateway_resilience.py`; create `backend/tests/unit/test_private_llm_routing.py`.

- [ ] Tests for `apply_private_overlay` with a synthetic settings object: a Luna feature maps to `(heavy, 'maple')`; a `gpt-5-nano` feature to `(light, 'maple')`; `file_chat_vision`, `openglass`, `screen_frame_judge` to `(vision, 'maple')`; `web_search` stays `('sonar-pro', 'perplexity')`; an `anthropic` route stays; the input mapping is not mutated.
- [ ] Tests under a reload fixture (set env, clear `private_llm_settings` cache, `importlib.reload(model_config)`, restore afterwards): `get_provider('chat_agent') == 'maple'`, `get_model_config('fair_use')[1] == 'maple'`, `get_route_options('memories', *get_model_config('memories'))` has no `extra_body`, `feature_request_timeout('conv_discard') == 120.0`, and `gateway_first_byte_timeout_seconds() == 120.0` unless `OMI_LLM_GATEWAY_FIRST_BYTE_TIMEOUT_SECONDS` is set.
- [ ] Implement: overlay applied to `_active_profile` and `_PINNED_FEATURES` at import when settings exist; `feature_request_timeout` returns `max(existing or 0, settings.request_timeout_seconds)` in private mode; `gateway_resilience` default follows the setting.
- [ ] Run the new file plus `tests/unit/test_llm_gateway_config.py tests/unit/test_llm_gateway_coverage_guardrails.py` — expected: pass. Commit `feat(backend): route LLM features to a private provider`.

### Task 3: Request sanitizer

**Files:** create `backend/llm_gateway/gateway/private_requests.py`, `backend/tests/unit/test_llm_gateway_private_requests.py`; modify `backend/llm_gateway/gateway/executor.py`.

- [ ] Tests: drops `service_tier`, `prompt_cache_key`, `prompt_cache_options`, `prompt_cache_retention`, `user`, `store`, `logit_bias`, `logprobs`, `top_logprobs`, `n`, `google`, `pt_overflow_origin`, `reserved_capacity_only`, and any key starting with `_`; strips `prompt_cache_breakpoint` from content parts and `extra_content` from tool calls; renames `max_completion_tokens` to `max_tokens` (an existing `max_tokens` wins); for Maple maps `reasoning_effort` `none`/`minimal` → `low`, `xhigh`/`max` → `high`, keeps `low`/`medium`/`high`; for local passes `reasoning_effort` through; keeps `model`, `messages`, `stream`, `stream_options`, `tools`, `tool_choice`, `temperature`, `top_p`, `stop`, `seed`, `frequency_penalty`, `presence_penalty`, `response_format`; in `prompt` mode replaces a `json_schema` response format with a system message that carries the schema and removes `response_format`; in `json_schema` mode leaves it.
- [ ] Implement, then call it as the last step of `_provider_request` when `is_private_provider(provider_ref.provider)`.
- [ ] Add an executor-level test that a private route's provider request carries no dropped field (build through the existing fake-provider test helpers in `tests/unit/test_llm_gateway_executor*.py`).
- [ ] Run — expected: pass. Commit `feat(gateway): trim requests for private providers`.

### Task 4: Gateway registration, lanes, readiness

**Files:** modify `providers.py`, `config_loader.py`, `routers/dependencies.py`, `routers/openai_compatible.py`, `routers/health.py`; create `backend/tests/unit/test_llm_gateway_private_config.py`.

- [ ] Tests under the reload fixture:
  - **route census** — in Maple mode every route artifact's primary provider is `maple`, except an explicit allowlist: `omi:auto:web-search` (perplexity), lanes starting `omi:auto:desktop-`, Dream lanes, the two Jev lanes, and `omi:auto:gemini-embeddings`; every private artifact has `fallbacks == []`;
  - private feature lanes declare `streaming: True`; structured features keep `structured_output: json_schema`;
  - private lanes carry no OpenAI model name and no `extra_body`; `request_ms` is at least `120000`;
  - `omi:auto:chat-structured` and `omi:auto:public-shared-conversation-chat` point at the private provider with no fallbacks;
  - `omi:auto:openai-embeddings` points at `maple` / `nomic-embed-text`; with `PRIVATE_LLM_EMBEDDINGS=off` it stays `openai` / `text-embedding-3-large`;
  - `get_provider_registry()` has `maple` (and not `local`) in Maple mode, and neither when unset;
  - a local provider with no `LOCAL_LLM_API_KEY` sends `Authorization: Bearer local` (httpx `MockTransport`);
  - `/ready` in private mode does not require `OPENAI_API_KEY`, requires `MAPLE_API_KEY`, and reports `managed_chat_provider: 'maple'`;
  - `_request_stream_usage` adds `include_usage` for `maple` and `local`.
- [ ] Implement each seam; keep the non-private branches byte-identical.
- [ ] Run the new file plus `tests/unit/test_llm_gateway_config.py tests/unit/test_llm_gateway_dependencies.py tests/unit/test_llm_gateway_openai_provider.py tests/unit/test_llm_gateway_coverage_guardrails.py` — expected: pass. Commit `feat(gateway): Maple and local OpenAI-compatible providers`.

### Task 5: Embeddings

**Files:** modify `backend/utils/llm/clients.py`, `backend/utils/llm/gateway_client.py`, `backend/utils/app_integrations.py`; extend `test_private_llm_routing.py`.

- [ ] Tests: `embedding_dimensions()` is 3072 by default and 768 in Maple mode; `_OpenAIEmbeddingsProxy._gateway_mode()` is `True` in private-embeddings mode regardless of `OMI_LLM_GATEWAY_FEATURE_MODE`; a route-absent gateway error re-raises instead of falling back to direct OpenAI; the embedding input limit follows `embedding_max_input_tokens`.
- [ ] Implement; replace `[0] * 3072`.
- [ ] Run — expected: pass. Commit `feat(backend): private embeddings with a configurable vector size`.

### Task 6: Operator check, documentation, templates

**Files:** create `backend/scripts/check_private_llm.py`, `backend/docs/private-llm.md`, `backend/tests/unit/test_check_private_llm.py`; modify `backend/.env.template`, `backend/docs/llm/model_endpoint_inventory.yaml` (a `private_providers` note under `model_config_features`, if the guardrail schema allows it).

- [ ] The script takes no arguments, reads the environment through `load_private_llm_settings(require_credentials=True)`, and runs: `GET /models`; one chat completion per distinct tier model; one `json_schema` completion; one tool call; one embedding (asserting the vector length); then, if `PINECONE_API_KEY` and `PINECONE_INDEX_NAME` are set, compares the index dimension. It prints one `PASS`/`FAIL`/`SKIP` line per check and exits non-zero on any `FAIL`. It never prints the key.
- [ ] Test it against an in-process fake server built on `httpx.MockTransport`: all-pass exit 0; a 400 on `response_format` produces a `FAIL` line that suggests `PRIVATE_LLM_STRUCTURED_OUTPUT=prompt`; a wrong vector length fails.
- [ ] Write the guide: Maple (Docker and binary), Ollama, Tailscale, the variable table, the egress table (every LLM surface and where it goes in private mode), the embedding-dimension warning, and what was not verified against a live Maple account.
- [ ] Run `black` on touched files, the full targeted suite, and `make preflight` from the repository root. Commit `docs(backend): private LLM setup guide and check script`.
