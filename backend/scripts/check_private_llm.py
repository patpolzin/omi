#!/usr/bin/env python3
"""Check that the private LLM provider this backend is configured for can serve it.

Reads the same environment as the backend and the LLM gateway (PRIVATE_LLM_PROVIDER and
the settings beside it), then sends the provider the kinds of request Omi depends on:

    models             the server answers and accepts the key
    chat               each configured model completes a prompt
    images             the vision model reads a picture
    structured output  each model returns JSON for a schema, sent the way the gateway
                       sends it under PRIVATE_LLM_STRUCTURED_OUTPUT
    tool call          the heavy model calls a function (chat agent, memories, summaries)
    embeddings         the vector has the configured length
    vector index       the Pinecone index was created at that length

Then it asks the LLM gateway, a separate process with its own environment, which provider
it routes to:

    gateway            the gateway sends chat, and text embeddings when they are private,
                       to the same provider

It prints one PASS, FAIL or SKIP line per check, then a NOTE for every other provider
that is still configured, and exits non-zero if anything failed. It never prints a key.

Usage, from backend/ with the environment of the deployment loaded:
    python scripts/check_private_llm.py

See backend/docs/private-llm.md.
"""

from __future__ import annotations

import base64
import json
import os
import struct
import sys
import zlib
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from config.private_llm import (  # noqa: E402
    MODEL_VISION_ENV,
    STRUCTURED_OUTPUT_ENV,
    STRUCTURED_OUTPUT_JSON_SCHEMA,
    STRUCTURED_OUTPUT_PROMPT,
    PrivateLLMConfigError,
    PrivateLLMSettings,
    load_private_llm_settings,
)
from llm_gateway.gateway.auth import CALLER_HEADER, SERVICE_TOKEN_ENV_VARS  # noqa: E402
from llm_gateway.gateway.private_requests import sanitize_private_request  # noqa: E402

PASS, FAIL, SKIP = 'PASS', 'FAIL', 'SKIP'

_MAX_DETAIL = 200

# Where the backend looks for the gateway and the name it calls it by (utils/llm/gateway_client.py,
# which is too heavy to import here; a test holds the two in step).
GATEWAY_URL_ENV = 'OMI_LLM_GATEWAY_URL'
DEFAULT_GATEWAY_URL = 'http://127.0.0.1:9080'
GATEWAY_CALLER = 'backend'
_GATEWAY_TIMEOUT_SECONDS = 10.0

_ANSWER_SCHEMA = {
    'type': 'json_schema',
    'json_schema': {
        'name': 'check',
        'strict': True,
        'schema': {
            'type': 'object',
            'properties': {'answer': {'type': 'string'}},
            'required': ['answer'],
            'additionalProperties': False,
        },
    },
}

_TIME_TOOL = {
    'type': 'function',
    'function': {
        'name': 'get_time',
        'description': 'Get the current time in a city.',
        'parameters': {
            'type': 'object',
            'properties': {'city': {'type': 'string'}},
            'required': ['city'],
        },
    },
}


def _red_square_data_url(side: int = 64) -> str:
    """A plain red PNG: a picture whose one fact any model that sees it can report."""

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

    row = bytes([0]) + bytes([255, 0, 0]) * side  # filter byte, then RGB pixels
    png = (
        bytes([0x89])
        + b'PNG'
        + bytes([0x0D, 0x0A, 0x1A, 0x0A])
        + chunk(b'IHDR', struct.pack('>IIBBBBB', side, side, 8, 2, 0, 0, 0))
        + chunk(b'IDAT', zlib.compress(row * side))
        + chunk(b'IEND', b'')
    )
    return 'data:image/png;base64,' + base64.b64encode(png).decode('ascii')


# Providers private mode leaves alone, and what still reaches them while the variable is set.
_OTHER_PROVIDERS = (
    (
        'OPENAI_API_KEY',
        'OpenAI still stores every chat attachment and answers questions about them (about pictures the private '
        'vision model answers instead when OMI_LLM_GATEWAY_FEATURE_MODE=gateway), draws app icons, and serves the '
        'desktop realtime, voice and relay routes, memory import, and text embeddings unless private embeddings '
        'are on',
    ),
    ('PERPLEXITY_API_KEY', 'Perplexity still serves web search in chat'),
    ('ANTHROPIC_API_KEY', 'Anthropic still serves the gateway messages route'),
    (
        'GEMINI_API_KEY',
        'Gemini still serves speech synthesis and the desktop realtime, relay and proxy routes, and embeds the '
        'text of screen-activity searches in chat',
    ),
    (
        'GOOGLE_CLOUD_PROJECT',
        'with Google Cloud credentials, Vertex AI still serves the desktop lanes and Dream, and embeds the text of '
        'screen-activity searches when OMI_LLM_GATEWAY_FEATURE_MODE=gateway; it needs no Gemini key',
    ),
    ('OPENROUTER_API_KEY', 'OpenRouter still serves the Jev lanes'),
    ('ELEVENLABS_API_KEY', 'ElevenLabs still serves speech synthesis when TTS_PROVIDER=legacy'),
)


def _tidy(text: str, secret: str) -> str:
    """``text`` on one line of bounded length, with ``secret`` blanked."""
    cleaned = text.replace(secret, '[key]') if secret else text
    cleaned = ' '.join(cleaned.split())
    return cleaned if len(cleaned) <= _MAX_DETAIL else cleaned[: _MAX_DETAIL - 3] + '...'


@dataclass(frozen=True)
class CheckResult:
    status: str
    name: str
    detail: str

    def line(self) -> str:
        return f'{self.status}  {self.name}: {self.detail}'


class _CallFailed(Exception):
    """A request the provider refused, could not answer, or answered in the wrong shape."""

    def __init__(self, detail: str, *, unreachable: bool = False):
        super().__init__(detail)
        self.unreachable = unreachable


class _Checker:
    def __init__(self, settings: PrivateLLMSettings, client: httpx.Client, api_key: str):
        self._settings = settings
        self._client = client
        self._api_key = api_key
        # Set when the first call gets no answer at all: the other checks would only repeat it.
        self.unreachable = False

    # --- transport -----------------------------------------------------------------

    def _redact(self, text: str) -> str:
        return _tidy(text, self._api_key)

    def _call(self, method: str, path: str, body: dict[str, Any] | None = None) -> Any:
        try:
            response = self._client.request(method, path, json=body)
        except httpx.HTTPError as error:
            detail = self._redact(f'{self._settings.base_url} did not answer: {error}')
            raise _CallFailed(detail, unreachable=True) from error
        if response.status_code >= 400:
            raise _CallFailed(self._redact(f'HTTP {response.status_code}: {response.text}'))
        try:
            return response.json()
        except ValueError as error:
            raise _CallFailed(self._redact(f'the answer is not JSON: {response.text}')) from error

    def _chat(self, request: dict[str, Any]) -> dict[str, Any]:
        """Send ``request`` as the gateway would, and return the assistant message."""
        sanitize_private_request(
            request,
            provider=self._settings.provider,
            structured_output=self._settings.structured_output,
            vision_model=self._settings.vision_model,
        )
        answer = self._call('POST', '/chat/completions', request)
        try:
            message = answer['choices'][0]['message']
        except (KeyError, IndexError, TypeError) as error:
            raise _CallFailed(self._redact(f'no message in the answer: {json.dumps(answer)}')) from error
        if not isinstance(message, dict):
            raise _CallFailed('no message in the answer')
        return message

    # --- checks --------------------------------------------------------------------

    def models(self) -> CheckResult:
        try:
            answer = self._call('GET', '/models')
        except _CallFailed as error:
            self.unreachable = error.unreachable
            return CheckResult(FAIL, 'models', str(error))
        listed = answer.get('data') if isinstance(answer, dict) else None
        count = len(listed) if isinstance(listed, list) else 0
        return CheckResult(PASS, 'models', f'{self._settings.base_url} lists {count} models')

    def chat(self, model: str) -> CheckResult:
        name = f'chat {model}'
        request = {
            'model': model,
            'messages': [{'role': 'user', 'content': 'Reply with the single word: ok'}],
            'max_completion_tokens': 512,
        }
        try:
            message = self._chat(request)
        except _CallFailed as error:
            return CheckResult(FAIL, name, str(error))
        if not (message.get('content') or '').strip():
            return CheckResult(FAIL, name, 'the model returned an empty answer')
        return CheckResult(PASS, name, 'completed a prompt')

    def images(self) -> CheckResult:
        model = self._settings.vision_model
        name = f'images {model}'
        request = {
            'model': model,
            'messages': [
                {
                    'role': 'user',
                    'content': [
                        {'type': 'text', 'text': 'What colour fills this picture? Answer in one word.'},
                        {'type': 'image_url', 'image_url': {'url': _red_square_data_url()}},
                    ],
                }
            ],
            'max_completion_tokens': 512,
        }
        hint = f'; set {MODEL_VISION_ENV} to a model that reads images'
        try:
            message = self._chat(request)
        except _CallFailed as error:
            return CheckResult(FAIL, name, f'{error}{"" if error.unreachable else hint}')
        answer = (message.get('content') or '').strip()
        if 'red' not in answer.lower():
            shown = self._redact(answer) or 'nothing'
            return CheckResult(FAIL, name, f'shown a red picture, the model answered {shown}{hint}')
        return CheckResult(PASS, name, 'read a picture')

    def structured_output(self, model: str) -> CheckResult:
        name = f'structured output {model}'
        mode = self._settings.structured_output
        request = {
            'model': model,
            'messages': [{'role': 'user', 'content': 'Is water wet? Put a one-word answer in the field "answer".'}],
            'max_completion_tokens': 512,
            'response_format': _ANSWER_SCHEMA,
        }
        try:
            message = self._chat(request)
        except _CallFailed as error:
            hint = '' if error.unreachable else self._structured_output_hint()
            return CheckResult(FAIL, name, f'{error}{hint}')
        content = message.get('content') or ''
        try:
            parsed = json.loads(content)
        except ValueError:
            parsed = None
        if not isinstance(parsed, dict) or not isinstance(parsed.get('answer'), str):
            shown = self._redact(content) or 'nothing'
            return CheckResult(
                FAIL, name, f'expected a JSON object with "answer", got {shown}{self._structured_output_hint()}'
            )
        return CheckResult(PASS, name, f'returned JSON for a schema ({mode} mode)')

    def _structured_output_hint(self) -> str:
        if self._settings.structured_output == STRUCTURED_OUTPUT_JSON_SCHEMA:
            return f'. If the provider lacks response_format, set {STRUCTURED_OUTPUT_ENV}={STRUCTURED_OUTPUT_PROMPT}'
        return ''

    def tool_call(self, model: str) -> CheckResult:
        name = f'tool call {model}'
        request = {
            'model': model,
            'messages': [{'role': 'user', 'content': 'What time is it in Paris? Use the get_time tool.'}],
            'max_completion_tokens': 512,
            'tools': [_TIME_TOOL],
        }
        try:
            message = self._chat(request)
        except _CallFailed as error:
            return CheckResult(FAIL, name, str(error))
        calls = message.get('tool_calls')
        called = [call.get('function', {}).get('name') for call in calls] if isinstance(calls, list) else []
        if 'get_time' not in called:
            return CheckResult(FAIL, name, 'the model answered without calling the tool; the chat agent needs one')
        return CheckResult(PASS, name, 'called a function')

    def embeddings(self) -> CheckResult:
        settings = self._settings
        if not settings.private_embeddings:
            return CheckResult(SKIP, 'embeddings', 'private embeddings are off; text embeddings stay with OpenAI')
        request = {'model': settings.embedding_model, 'input': ['Omi private embedding check']}
        try:
            answer = self._call('POST', '/embeddings', request)
            vector = answer['data'][0]['embedding']
        except _CallFailed as error:
            return CheckResult(FAIL, 'embeddings', str(error))
        except (KeyError, IndexError, TypeError):
            return CheckResult(FAIL, 'embeddings', 'no embedding in the answer')
        if len(vector) != settings.embedding_dimensions:
            return CheckResult(
                FAIL,
                'embeddings',
                f'{settings.embedding_model} returned {len(vector)} values, not the configured '
                f'{settings.embedding_dimensions}; set PRIVATE_LLM_EMBEDDING_MODEL={settings.embedding_model} and '
                f'PRIVATE_LLM_EMBEDDING_DIMENSIONS={len(vector)}',
            )
        return CheckResult(PASS, 'embeddings', f'{settings.embedding_model} returned {len(vector)} values')

    def vector_index(self, index_dimension: Callable[[], int] | None) -> CheckResult:
        settings = self._settings
        if not settings.private_embeddings:
            return CheckResult(SKIP, 'vector index', 'private embeddings are off')
        if index_dimension is None:
            return CheckResult(SKIP, 'vector index', 'PINECONE_API_KEY and PINECONE_INDEX_NAME are not both set')
        try:
            dimension = index_dimension()
        except Exception as error:  # the Pinecone SDK raises its own hierarchy
            return CheckResult(FAIL, 'vector index', self._redact(f'could not read the index: {error}'))
        if dimension != settings.embedding_dimensions:
            return CheckResult(
                FAIL,
                'vector index',
                f'the index holds {dimension} values a vector, the embeddings {settings.embedding_dimensions}; '
                'create a new index at that size (vectors of two sizes cannot share one)',
            )
        return CheckResult(PASS, 'vector index', f'the index holds {dimension} values a vector')

    def run(self, index_dimension: Callable[[], int] | None) -> list[CheckResult]:
        settings = self._settings
        models = list(dict.fromkeys([settings.heavy_model, settings.light_model, settings.vision_model]))
        results = [self.models()]
        if self.unreachable:
            return results + [CheckResult(SKIP, 'other checks', 'the provider did not answer')]
        results += [self.chat(model) for model in models]
        results.append(self.images())
        results += [self.structured_output(model) for model in models]
        # Every feature that calls tools runs on the heavy model.
        results.append(self.tool_call(settings.heavy_model))
        results.append(self.embeddings())
        results.append(self.vector_index(index_dimension))
        return results


def check_gateway(
    settings: PrivateLLMSettings, env: Mapping[str, str], transport: httpx.BaseTransport | None = None
) -> CheckResult:
    """Ask the gateway which provider it routes to.

    The backend and the gateway read the same settings in separate processes. A gateway started
    without them still answers, and routes the same work to OpenAI.
    """
    name = 'gateway'
    tokens = ((env.get(variable) or '').strip() for variable in SERVICE_TOKEN_ENV_VARS)
    token = next((value for value in tokens if value), '')
    if not token:
        return CheckResult(
            SKIP, name, f'{SERVICE_TOKEN_ENV_VARS[0]} is not set, so the gateway was not asked which provider it uses'
        )
    base_url = (env.get(GATEWAY_URL_ENV) or '').strip().rstrip('/') or DEFAULT_GATEWAY_URL

    def fail(detail: str) -> CheckResult:
        return CheckResult(FAIL, name, _tidy(detail, token))

    try:
        with httpx.Client(timeout=_GATEWAY_TIMEOUT_SECONDS, transport=transport) as client:
            response = client.get(
                f'{base_url}/ready', headers={'Authorization': f'Bearer {token}', CALLER_HEADER: GATEWAY_CALLER}
            )
    except (httpx.HTTPError, httpx.InvalidURL) as error:
        return fail(f'{base_url} did not answer: {error}')
    if response.status_code != 200:
        return fail(f'{base_url}/ready answered {response.status_code}: {response.text}')
    try:
        body = response.json()
    except ValueError:
        body = None
    if not isinstance(body, dict):
        return fail(f'{base_url}/ready did not answer with a JSON object')

    same_settings = 'start the gateway with the same PRIVATE_LLM_PROVIDER and PRIVATE_LLM_* settings as the backend'
    chat = body.get('managed_chat_provider')
    if chat != settings.provider:
        return fail(f'it sends chat to {chat or "no provider"}, not {settings.provider}; {same_settings}')
    if not settings.private_embeddings:
        return CheckResult(PASS, name, f'it sends chat to {settings.provider}')
    embeddings = body.get('managed_embeddings_provider')
    if embeddings != settings.provider:
        return fail(f'it embeds text with {embeddings or "no provider"}, not {settings.provider}; {same_settings}')
    return CheckResult(PASS, name, f'it sends chat and text embeddings to {settings.provider}')


def _pinecone_index_dimension(env: Mapping[str, str]) -> Callable[[], int] | None:
    api_key = (env.get('PINECONE_API_KEY') or '').strip()
    index_name = (env.get('PINECONE_INDEX_NAME') or '').strip()
    if not api_key or not index_name:
        return None

    def read() -> int:
        from pinecone import Pinecone

        return int(Pinecone(api_key=api_key).describe_index(index_name).dimension)

    return read


def main(
    env: Mapping[str, str] | None = None,
    *,
    transport: httpx.BaseTransport | None = None,
    index_dimension: Callable[[], int] | None = None,
    out: Callable[[str], Any] = print,
) -> int:
    source = os.environ if env is None else env
    try:
        settings = load_private_llm_settings(source, require_credentials=True)
    except PrivateLLMConfigError as error:
        out(CheckResult(FAIL, 'configuration', str(error)).line())
        return 1
    if settings is None:
        out(CheckResult(FAIL, 'configuration', 'PRIVATE_LLM_PROVIDER is not set, so private mode is off').line())
        return 1

    api_key = (source.get(settings.api_key_env) or '').strip() or settings.default_api_key or ''
    if index_dimension is None:
        index_dimension = _pinecone_index_dimension(source)

    with httpx.Client(
        base_url=settings.base_url,
        headers={'Authorization': f'Bearer {api_key}'},
        timeout=settings.request_timeout_seconds,
        transport=transport,
    ) as client:
        results = _Checker(settings, client, api_key).run(index_dimension)
    results.append(check_gateway(settings, source, transport))

    for result in results:
        out(result.line())
    for variable, surfaces in _OTHER_PROVIDERS:
        if (source.get(variable) or '').strip():
            out(f'NOTE  {variable} is set: {surfaces}')

    return 1 if any(result.status == FAIL for result in results) else 0


if __name__ == '__main__':
    sys.exit(main())
