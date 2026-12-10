"""Settings for a private LLM provider: Maple Proxy or a local OpenAI-compatible server.

Pure: standard library only, no app imports. The backend (``utils/llm/model_config.py``)
and the LLM gateway both read these settings, so the two processes cannot disagree about
where a feature is served. With ``PRIVATE_LLM_PROVIDER`` unset nothing changes.

Setup guide and the full variable table: ``backend/docs/private-llm.md``.
"""

from __future__ import annotations

import ipaddress
import math
import os
from dataclasses import dataclass
from functools import lru_cache
from typing import Mapping, Optional
from urllib.parse import urlsplit

MAPLE = 'maple'
LOCAL = 'local'
PRIVATE_PROVIDERS = frozenset({MAPLE, LOCAL})

PROVIDER_ENV = 'PRIVATE_LLM_PROVIDER'
MAPLE_BASE_URL_ENV = 'MAPLE_BASE_URL'
MAPLE_API_KEY_ENV = 'MAPLE_API_KEY'
LOCAL_BASE_URL_ENV = 'LOCAL_LLM_BASE_URL'
LOCAL_API_KEY_ENV = 'LOCAL_LLM_API_KEY'
MODEL_HEAVY_ENV = 'PRIVATE_LLM_MODEL_HEAVY'
MODEL_LIGHT_ENV = 'PRIVATE_LLM_MODEL_LIGHT'
MODEL_VISION_ENV = 'PRIVATE_LLM_MODEL_VISION'
EMBEDDINGS_ENV = 'PRIVATE_LLM_EMBEDDINGS'
EMBEDDING_MODEL_ENV = 'PRIVATE_LLM_EMBEDDING_MODEL'
EMBEDDING_DIMENSIONS_ENV = 'PRIVATE_LLM_EMBEDDING_DIMENSIONS'
EMBEDDING_MAX_INPUT_TOKENS_ENV = 'PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS'
STRUCTURED_OUTPUT_ENV = 'PRIVATE_LLM_STRUCTURED_OUTPUT'
REQUEST_TIMEOUT_ENV = 'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS'

DEFAULT_MAPLE_BASE_URL = 'http://127.0.0.1:8080/v1'
DEFAULT_LOCAL_BASE_URL = 'http://127.0.0.1:11434/v1'
# Maple's published model ids. Heavy carries the reasoning work and must accept tools;
# light and vision use the image-capable flash model with the largest context window.
DEFAULT_MAPLE_HEAVY_MODEL = 'gpt-oss-120b'
DEFAULT_MAPLE_LIGHT_MODEL = 'glm-5-3-flash'
DEFAULT_MAPLE_VISION_MODEL = 'glm-5-3-flash'
DEFAULT_MAPLE_EMBEDDING_MODEL = 'nomic-embed-text'
DEFAULT_MAPLE_EMBEDDING_DIMENSIONS = 768
# text-embedding-3-large, the model that serves text embeddings when no private model does.
OPENAI_EMBEDDING_DIMENSIONS = 3072
# Counted with the OpenAI tokenizer as an estimate; open embedding models use other
# tokenizers and smaller default contexts, so this stays well under their limits.
DEFAULT_EMBEDDING_MAX_INPUT_TOKENS = 2000
# Open-weight models answer more slowly than the hosted models the default gateway
# deadlines were tuned for, and a non-streamed answer sends no byte until it is complete.
DEFAULT_REQUEST_TIMEOUT_SECONDS = 120.0
# Ollama and similar servers ignore the key, but OpenAI-compatible clients must send one.
KEYLESS_LOCAL_API_KEY = 'local'

STRUCTURED_OUTPUT_JSON_SCHEMA = 'json_schema'
STRUCTURED_OUTPUT_PROMPT = 'prompt'
_STRUCTURED_OUTPUT_MODES = frozenset({STRUCTURED_OUTPUT_JSON_SCHEMA, STRUCTURED_OUTPUT_PROMPT})
_ON_VALUES = frozenset({'on', '1', 'true', 'yes'})
_OFF_VALUES = frozenset({'off', '0', 'false', 'no'})

_TIERS = ('heavy', 'light', 'vision')

# Networks where plaintext HTTP stays on the machine, a private LAN, or a WireGuard
# tunnel. 100.64.0.0/10 is the range Tailscale assigns; fc00::/7 covers its IPv6 ULA.
_PLAINTEXT_NETWORKS = tuple(
    ipaddress.ip_network(network)
    for network in (
        '127.0.0.0/8',
        '10.0.0.0/8',
        '172.16.0.0/12',
        '192.168.0.0/16',
        '100.64.0.0/10',
        '::1/128',
        'fc00::/7',
    )
)
_PLAINTEXT_HOST_SUFFIXES = ('.ts.net', '.local', '.internal', '.localhost')


class PrivateLLMConfigError(ValueError):
    """The private LLM environment is set but unusable. The message names the variable."""


@dataclass(frozen=True)
class PrivateLLMSettings:
    provider: str
    base_url: str
    api_key_env: str
    default_api_key: Optional[str]
    heavy_model: str
    light_model: str
    vision_model: str
    embedding_model: Optional[str]
    embedding_dimensions: Optional[int]
    embedding_max_input_tokens: int
    structured_output: str
    request_timeout_seconds: float

    @property
    def private_embeddings(self) -> bool:
        return self.embedding_model is not None

    def model_for_tier(self, tier: str) -> str:
        if tier == 'heavy':
            return self.heavy_model
        if tier == 'light':
            return self.light_model
        if tier == 'vision':
            return self.vision_model
        raise ValueError(f'unknown private LLM tier {tier!r}; expected one of {_TIERS}')


def is_private_provider(provider: str) -> bool:
    return provider in PRIVATE_PROVIDERS


def validate_base_url(url: str, *, variable: str) -> str:
    """Return ``url`` without a trailing slash, or raise naming ``variable``.

    The URL itself is never echoed: it may carry credentials.
    """
    candidate = url.strip()
    try:
        parts = urlsplit(candidate)
        host = (parts.hostname or '').lower()
        has_credentials = parts.username is not None or parts.password is not None
    except ValueError as exc:
        raise PrivateLLMConfigError(f'{variable} is not a valid URL') from exc
    if parts.scheme not in ('http', 'https'):
        raise PrivateLLMConfigError(f'{variable} must start with http:// or https://')
    if not host:
        raise PrivateLLMConfigError(f'{variable} must name a host')
    if has_credentials:
        raise PrivateLLMConfigError(f'{variable} must not contain credentials; set the API key variable instead')
    if parts.query or parts.fragment:
        raise PrivateLLMConfigError(f'{variable} must not contain a query string or fragment')
    if parts.scheme == 'http' and not _plaintext_allowed(host):
        raise PrivateLLMConfigError(
            f'{variable} uses plain http:// for a host that is not loopback, a private network, or a '
            'Tailscale address. The API key and every prompt would cross the network unencrypted; use https://'
        )
    return candidate.rstrip('/')


def _plaintext_allowed(host: str) -> bool:
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        # A name: single-label hosts (a Compose service, a LAN machine) and private-use suffixes.
        return host == 'localhost' or '.' not in host or host.endswith(_PLAINTEXT_HOST_SUFFIXES)
    return any(address in network for network in _PLAINTEXT_NETWORKS)


def load_private_llm_settings(
    env: Optional[Mapping[str, str]] = None, *, require_credentials: bool = False
) -> Optional[PrivateLLMSettings]:
    """Parse the environment. ``None`` means private mode is off.

    ``require_credentials`` is for the process that calls the provider (the gateway and
    the check script). The backend only needs the routing half and never holds the key.
    """
    source = os.environ if env is None else env

    def read(name: str) -> str:
        return (source.get(name) or '').strip()

    provider = read(PROVIDER_ENV).lower()
    if not provider:
        return None
    if provider not in PRIVATE_PROVIDERS:
        raise PrivateLLMConfigError(f'{PROVIDER_ENV} must be one of {sorted(PRIVATE_PROVIDERS)} or unset')

    if provider == MAPLE:
        base_url = validate_base_url(read(MAPLE_BASE_URL_ENV) or DEFAULT_MAPLE_BASE_URL, variable=MAPLE_BASE_URL_ENV)
        api_key_env, default_api_key = MAPLE_API_KEY_ENV, None
        if require_credentials and not read(MAPLE_API_KEY_ENV):
            raise PrivateLLMConfigError(f'{MAPLE_API_KEY_ENV} is required when {PROVIDER_ENV}=maple')
        heavy = read(MODEL_HEAVY_ENV) or DEFAULT_MAPLE_HEAVY_MODEL
        light = read(MODEL_LIGHT_ENV) or DEFAULT_MAPLE_LIGHT_MODEL
        vision = read(MODEL_VISION_ENV) or DEFAULT_MAPLE_VISION_MODEL
        default_embedding = (DEFAULT_MAPLE_EMBEDDING_MODEL, DEFAULT_MAPLE_EMBEDDING_DIMENSIONS)
    else:
        base_url = validate_base_url(read(LOCAL_BASE_URL_ENV) or DEFAULT_LOCAL_BASE_URL, variable=LOCAL_BASE_URL_ENV)
        api_key_env, default_api_key = LOCAL_API_KEY_ENV, KEYLESS_LOCAL_API_KEY
        heavy = read(MODEL_HEAVY_ENV)
        light = read(MODEL_LIGHT_ENV)
        # Model names differ on every local server; guessing one would fail at the first call.
        if not heavy:
            raise PrivateLLMConfigError(f'{MODEL_HEAVY_ENV} is required when {PROVIDER_ENV}=local')
        if not light:
            raise PrivateLLMConfigError(f'{MODEL_LIGHT_ENV} is required when {PROVIDER_ENV}=local')
        vision = read(MODEL_VISION_ENV) or heavy
        default_embedding = (None, None)

    embedding_model, embedding_dimensions = _embedding_settings(read, default_embedding)

    structured_output = read(STRUCTURED_OUTPUT_ENV).lower() or STRUCTURED_OUTPUT_JSON_SCHEMA
    if structured_output not in _STRUCTURED_OUTPUT_MODES:
        raise PrivateLLMConfigError(f'{STRUCTURED_OUTPUT_ENV} must be one of {sorted(_STRUCTURED_OUTPUT_MODES)}')

    return PrivateLLMSettings(
        provider=provider,
        base_url=base_url,
        api_key_env=api_key_env,
        default_api_key=default_api_key,
        heavy_model=heavy,
        light_model=light,
        vision_model=vision,
        embedding_model=embedding_model,
        embedding_dimensions=embedding_dimensions,
        embedding_max_input_tokens=_positive_int(
            read(EMBEDDING_MAX_INPUT_TOKENS_ENV),
            variable=EMBEDDING_MAX_INPUT_TOKENS_ENV,
            default=DEFAULT_EMBEDDING_MAX_INPUT_TOKENS,
        ),
        structured_output=structured_output,
        request_timeout_seconds=_positive_float(
            read(REQUEST_TIMEOUT_ENV), variable=REQUEST_TIMEOUT_ENV, default=DEFAULT_REQUEST_TIMEOUT_SECONDS
        ),
    )


def _embedding_settings(read, default: tuple[Optional[str], Optional[int]]) -> tuple[Optional[str], Optional[int]]:
    switch = read(EMBEDDINGS_ENV).lower()
    if switch and switch not in _ON_VALUES | _OFF_VALUES:
        raise PrivateLLMConfigError(f'{EMBEDDINGS_ENV} must be on or off')
    if switch in _OFF_VALUES:
        return None, None

    model = read(EMBEDDING_MODEL_ENV)
    raw_dimensions = read(EMBEDDING_DIMENSIONS_ENV)
    default_model, default_dimensions = default
    if model and not raw_dimensions and model != default_model:
        # A vector store is created at one size; a wrong guess corrupts every later query.
        raise PrivateLLMConfigError(f'{EMBEDDING_DIMENSIONS_ENV} is required when {EMBEDDING_MODEL_ENV} is set')
    if raw_dimensions and not model and default_model is None:
        raise PrivateLLMConfigError(f'{EMBEDDING_MODEL_ENV} is required when {EMBEDDING_DIMENSIONS_ENV} is set')

    resolved_model = model or default_model
    if resolved_model is None:
        if switch in _ON_VALUES:
            raise PrivateLLMConfigError(f'{EMBEDDING_MODEL_ENV} is required when {EMBEDDINGS_ENV}=on')
        return None, None
    dimensions = _positive_int(raw_dimensions, variable=EMBEDDING_DIMENSIONS_ENV, default=default_dimensions)
    if not model and dimensions != default_dimensions:
        # The default model has one vector size; another size can only belong to a model not yet named.
        raise PrivateLLMConfigError(
            f'{EMBEDDING_MODEL_ENV} is required when {EMBEDDING_DIMENSIONS_ENV} is not '
            f"{default_model}'s {default_dimensions}"
        )
    return resolved_model, dimensions


def _positive_int(raw: str, *, variable: str, default: Optional[int]) -> int:
    if not raw:
        if default is None:
            raise PrivateLLMConfigError(f'{variable} is required')
        return default
    try:
        value = int(raw)
    except ValueError as exc:
        raise PrivateLLMConfigError(f'{variable} must be a whole number') from exc
    if value <= 0:
        raise PrivateLLMConfigError(f'{variable} must be greater than zero')
    return value


def _positive_float(raw: str, *, variable: str, default: float) -> float:
    if not raw:
        return default
    try:
        value = float(raw)
    except ValueError as exc:
        raise PrivateLLMConfigError(f'{variable} must be a number') from exc
    if not math.isfinite(value) or value <= 0:
        raise PrivateLLMConfigError(f'{variable} must be a finite number greater than zero')
    return value


@lru_cache(maxsize=1)
def private_llm_settings() -> Optional[PrivateLLMSettings]:
    """The process's private LLM settings, parsed once from ``os.environ``."""
    return load_private_llm_settings()


def private_embedding_settings() -> Optional[PrivateLLMSettings]:
    """The private settings when the private provider serves text embeddings, else None."""
    settings = private_llm_settings()
    return settings if settings is not None and settings.private_embeddings else None


def text_embedding_dimensions() -> int:
    """Length of a text embedding vector: the private model's when it serves embeddings."""
    private = private_embedding_settings()
    if private is not None and private.embedding_dimensions is not None:
        return private.embedding_dimensions
    return OPENAI_EMBEDDING_DIMENSIONS
