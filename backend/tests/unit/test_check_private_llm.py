"""The operator check must tell a working private provider from a broken one, and keep the key to itself."""

from __future__ import annotations

import importlib.util
import json
import sys
from pathlib import Path

import httpx
import pytest

BACKEND_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = BACKEND_ROOT / 'scripts' / 'check_private_llm.py'

MAPLE_KEY = 'maple-test-key-do-not-print'
MAPLE_ENV = {'PRIVATE_LLM_PROVIDER': 'maple', 'MAPLE_API_KEY': MAPLE_KEY}
LOCAL_ENV = {
    'PRIVATE_LLM_PROVIDER': 'local',
    'PRIVATE_LLM_MODEL_HEAVY': 'gpt-oss:20b',
    'PRIVATE_LLM_MODEL_LIGHT': 'qwen3:4b',
}
GATEWAY_TOKEN = 'gateway-test-token-do-not-print'
GATEWAY_ENV = {
    'OMI_LLM_GATEWAY_URL': 'http://gateway.internal:9080/',
    'OMI_LLM_GATEWAY_SERVICE_TOKEN': GATEWAY_TOKEN,
}


@pytest.fixture(scope='module')
def check():
    spec = importlib.util.spec_from_file_location('check_private_llm', SCRIPT)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    # dataclasses resolves annotations through sys.modules, so the module must be there while it loads.
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
        yield module
    finally:
        sys.modules.pop(spec.name, None)


class FakeServer:
    """An OpenAI-compatible server that does what a healthy Maple proxy does, unless told otherwise."""

    def __init__(
        self,
        *,
        dimensions: int = 768,
        reject_response_format: bool = False,
        call_tools: bool = True,
        image_answer: str | None = 'Red.',
        ready: dict | None = None,
        ready_status: int = 200,
    ):
        # The same stand-in plays the LLM gateway: what its /ready answers, and with which status.
        self.ready = ready or {}
        self.ready_status = ready_status
        self.ready_requests: list[httpx.Request] = []
        self.dimensions = dimensions
        self.reject_response_format = reject_response_format
        self.call_tools = call_tools
        # What the server says of a picture; None for a server that refuses pictures.
        self.image_answer = image_answer
        self.requests: list[tuple[str, str, dict]] = []
        self.authorizations: set[str] = set()

    def __call__(self, request: httpx.Request) -> httpx.Response:
        if request.url.path == '/ready':
            return self._ready(request)
        self.authorizations.add(request.headers.get('authorization', ''))
        body = json.loads(request.content) if request.content else {}
        self.requests.append((request.method, request.url.path, body))

        if request.url.path == '/v1/models':
            return httpx.Response(200, json={'data': [{'id': 'gpt-oss-120b'}, {'id': 'glm-5-3-flash'}]})
        if request.url.path == '/v1/embeddings':
            return httpx.Response(200, json={'data': [{'embedding': [0.1] * self.dimensions}]})
        if request.url.path == '/v1/chat/completions':
            return self._chat(request, body)
        return httpx.Response(404, json={'error': 'not found'})

    def _ready(self, request: httpx.Request) -> httpx.Response:
        self.ready_requests.append(request)
        if self.ready_status != 200:
            # A gateway that echoes the caller's token back in its error.
            echoed = request.headers.get('authorization', '')
            return httpx.Response(self.ready_status, json={'detail': f'invalid service authentication ({echoed})'})
        return httpx.Response(200, json={'status': 'ready', **self.ready})

    def _chat(self, request: httpx.Request, body: dict) -> httpx.Response:
        if any(isinstance(message.get('content'), list) for message in body['messages']):
            if self.image_answer is None:
                return httpx.Response(400, json={'error': 'this model does not support images'})
            return _message({'content': self.image_answer})
        if 'response_format' in body:
            if self.reject_response_format:
                # A server that echoes the caller's credentials back in its error.
                echoed = request.headers.get('authorization', '')
                return httpx.Response(400, json={'error': f'unknown field response_format (caller {echoed})'})
            return _message({'content': '{"answer": "ok"}'})
        if 'tools' in body:
            if not self.call_tools:
                return _message({'content': 'It is noon.'})
            call = {
                'id': 'call_1',
                'type': 'function',
                'function': {'name': 'get_time', 'arguments': '{"city":"Paris"}'},
            }
            return _message({'content': None, 'tool_calls': [call]})
        if any(message['role'] == 'system' and 'JSON' in message['content'] for message in body['messages']):
            return _message({'content': '{"answer": "ok"}'})
        return _message({'content': 'ok'})

    def chat_bodies(self) -> list[dict]:
        return [body for _, path, body in self.requests if path == '/v1/chat/completions']


def _message(message: dict) -> httpx.Response:
    return httpx.Response(200, json={'choices': [{'message': {'role': 'assistant', **message}}]})


def _run(check, env, server, **kwargs):
    lines: list[str] = []
    code = check.main(env, transport=httpx.MockTransport(server), out=lines.append, **kwargs)
    return code, lines


def _statuses(lines):
    return [line.split()[0] for line in lines]


def _named(lines, name):
    """Lines of the checks whose name starts with ``name``; a line reads ``STATUS  name: detail``."""
    return [line for line in lines if line.split('  ', 1)[1].startswith(name)]


def _line(lines, name):
    matches = _named(lines, name)
    assert len(matches) == 1, f'expected one check named {name!r} in {lines}'
    return matches[0]


def test_healthy_maple_passes_every_check(check):
    code, lines = _run(check, MAPLE_ENV, FakeServer())

    assert code == 0
    assert 'FAIL' not in _statuses(lines)
    for name in (
        'models',
        'chat gpt-oss-120b',
        'chat glm-5-3-flash',
        'images glm-5-3-flash',
        'tool call gpt-oss-120b',
        'embeddings',
    ):
        assert _line(lines, name).startswith('PASS'), lines
    assert [line.split()[0] for line in _named(lines, 'structured output')] == ['PASS', 'PASS']
    assert _line(lines, 'vector index').startswith('SKIP')


def test_rejected_response_format_fails_and_names_the_setting_that_fixes_it(check):
    code, lines = _run(check, MAPLE_ENV, FakeServer(reject_response_format=True))

    assert code == 1
    failed = [line for line in lines if line.startswith('FAIL')]
    assert failed == _named(lines, 'structured output')
    assert len(failed) == 2
    assert all('PRIVATE_LLM_STRUCTURED_OUTPUT=prompt' in line for line in failed)


def test_the_key_never_reaches_the_output_even_when_the_server_echoes_it(check):
    server = FakeServer(reject_response_format=True)
    _, lines = _run(check, MAPLE_ENV, server)

    assert server.authorizations == {f'Bearer {MAPLE_KEY}'}
    assert MAPLE_KEY not in '\n'.join(lines)


def test_wrong_vector_length_fails_with_the_length_the_server_returned(check):
    code, lines = _run(check, MAPLE_ENV, FakeServer(dimensions=1024))

    assert code == 1
    line = _line(lines, 'embeddings')
    assert line.startswith('FAIL')
    assert '1024' in line and '768' in line
    assert 'PRIVATE_LLM_EMBEDDING_DIMENSIONS' in line


def test_the_advice_for_a_wrong_vector_length_is_a_configuration_that_passes(check):
    _, lines = _run(check, MAPLE_ENV, FakeServer(dimensions=1024))

    line = _line(lines, 'embeddings')
    # A size other than the default model's is refused unless the model is named beside it.
    assert 'PRIVATE_LLM_EMBEDDING_MODEL=nomic-embed-text' in line
    assert 'PRIVATE_LLM_EMBEDDING_DIMENSIONS=1024' in line

    advised = {
        **MAPLE_ENV,
        'PRIVATE_LLM_EMBEDDING_MODEL': 'nomic-embed-text',
        'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '1024',
    }
    code, lines = _run(check, advised, FakeServer(dimensions=1024))
    assert code == 0, lines


@pytest.mark.parametrize('image_answer', [None, 'I cannot see any image.'])
def test_a_vision_model_that_cannot_read_a_picture_fails_and_names_the_setting(check, image_answer):
    code, lines = _run(check, MAPLE_ENV, FakeServer(image_answer=image_answer))

    assert code == 1
    line = _line(lines, 'images glm-5-3-flash')
    assert line.startswith('FAIL')
    assert 'PRIVATE_LLM_MODEL_VISION' in line


def test_the_picture_is_sent_to_the_vision_model(check):
    server = FakeServer()
    env = {**MAPLE_ENV, 'PRIVATE_LLM_MODEL_VISION': 'eyes'}
    code, lines = _run(check, env, server)

    assert code == 0, lines
    assert _line(lines, 'images eyes').startswith('PASS')
    with_pictures = [body for body in server.chat_bodies() if isinstance(body['messages'][-1]['content'], list)]
    assert [body['model'] for body in with_pictures] == ['eyes']
    assert with_pictures[0]['messages'][-1]['content'][1]['image_url']['url'].startswith('data:image/png;base64,')


def test_a_model_that_answers_without_calling_the_tool_fails(check):
    code, lines = _run(check, MAPLE_ENV, FakeServer(call_tools=False))

    assert code == 1
    assert _line(lines, 'tool call').startswith('FAIL')


def test_prompt_mode_sends_the_schema_in_the_prompt_as_the_gateway_would(check):
    server = FakeServer(reject_response_format=True)
    code, lines = _run(check, {**MAPLE_ENV, 'PRIVATE_LLM_STRUCTURED_OUTPUT': 'prompt'}, server)

    assert code == 0, lines
    assert all('response_format' not in body for body in server.chat_bodies())
    assert [line.split()[0] for line in _named(lines, 'structured output')] == ['PASS', 'PASS']


def test_requests_carry_only_what_the_gateway_sends_a_private_provider(check):
    server = FakeServer()
    _run(check, MAPLE_ENV, server)

    for body in server.chat_bodies():
        assert 'max_completion_tokens' not in body
        assert 'max_tokens' in body


def test_each_model_is_checked_once(check):
    server = FakeServer()
    env = {
        **MAPLE_ENV,
        'PRIVATE_LLM_MODEL_HEAVY': 'one',
        'PRIVATE_LLM_MODEL_LIGHT': 'one',
        'PRIVATE_LLM_MODEL_VISION': 'one',
    }
    _, lines = _run(check, env, server)

    assert len(_named(lines, 'chat one')) == 1
    assert len(_named(lines, 'structured output one')) == 1


def test_local_server_without_a_key_and_without_embeddings(check):
    server = FakeServer()
    code, lines = _run(check, LOCAL_ENV, server)

    assert code == 0, lines
    assert server.authorizations == {'Bearer local'}
    assert _line(lines, 'embeddings').startswith('SKIP')
    assert not any(path == '/v1/embeddings' for _, path, _ in server.requests)


def test_unset_provider_fails_without_calling_anything(check):
    server = FakeServer()
    code, lines = _run(check, {}, server)

    assert code == 1
    assert _statuses(lines) == ['FAIL']
    assert 'PRIVATE_LLM_PROVIDER' in lines[0]
    assert server.requests == []


def test_maple_without_a_key_fails_at_configuration(check):
    server = FakeServer()
    code, lines = _run(check, {'PRIVATE_LLM_PROVIDER': 'maple'}, server)

    assert code == 1
    assert _statuses(lines) == ['FAIL']
    assert 'MAPLE_API_KEY' in lines[0]
    assert server.requests == []


def test_unreachable_server_fails_once_and_skips_the_rest(check):
    calls = []

    def refuse(request: httpx.Request) -> httpx.Response:
        calls.append(request.url.path)
        raise httpx.ConnectError('connection refused', request=request)

    code, lines = _run(check, MAPLE_ENV, refuse)

    assert code == 1
    # The provider's own checks stop at the first unanswered call; the gateway is a different server.
    assert _statuses(lines) == ['FAIL', 'SKIP', 'SKIP']
    assert 'connection refused' in _line(lines, 'models')
    assert calls == ['/v1/models']


def test_a_server_without_a_model_list_is_still_checked(check):
    server = FakeServer()

    def no_model_list(request: httpx.Request) -> httpx.Response:
        if request.url.path == '/v1/models':
            return httpx.Response(404, json={'error': 'not found'})
        return server(request)

    code, lines = _run(check, MAPLE_ENV, no_model_list)

    assert code == 1
    assert _line(lines, 'models').startswith('FAIL')
    assert _line(lines, 'tool call').startswith('PASS')


@pytest.mark.parametrize(('index_dimension', 'status'), [(768, 'PASS'), (3072, 'FAIL')])
def test_vector_index_dimension_is_compared_when_an_index_is_configured(check, index_dimension, status):
    env = {**MAPLE_ENV, 'PINECONE_API_KEY': 'pinecone-test-key', 'PINECONE_INDEX_NAME': 'memories'}
    code, lines = _run(check, env, FakeServer(), index_dimension=lambda: index_dimension)

    line = _line(lines, 'vector index')
    assert line.startswith(status)
    assert code == (0 if status == 'PASS' else 1)
    if status == 'FAIL':
        assert '3072' in line and '768' in line


def test_other_keyed_providers_are_listed_so_remaining_egress_is_visible(check):
    env = {**MAPLE_ENV, 'OPENAI_API_KEY': 'openai-test-key', 'PERPLEXITY_API_KEY': 'perplexity-test-key'}
    _, lines = _run(check, env, FakeServer())

    notes = [line for line in lines if line.startswith('NOTE')]
    assert any('OPENAI_API_KEY' in line for line in notes)
    assert any('PERPLEXITY_API_KEY' in line for line in notes)
    assert 'openai-test-key' not in '\n'.join(lines)
    assert not any('ANTHROPIC_API_KEY' in line for line in notes)


def test_a_google_cloud_project_is_listed_because_vertex_needs_no_gemini_key(check):
    _, lines = _run(check, {**MAPLE_ENV, 'GOOGLE_CLOUD_PROJECT': 'omi-self-hosted'}, FakeServer())

    notes = [line for line in lines if line.startswith('NOTE')]
    assert any('GOOGLE_CLOUD_PROJECT' in line and 'Vertex' in line for line in notes)
    assert not any('GEMINI_API_KEY' in line for line in notes)


# --- the gateway ---


def test_a_gateway_on_the_same_provider_passes(check):
    server = FakeServer(ready={'managed_chat_provider': 'maple', 'managed_embeddings_provider': 'maple'})
    code, lines = _run(check, {**MAPLE_ENV, **GATEWAY_ENV}, server)

    assert code == 0, lines
    assert _line(lines, 'gateway').startswith('PASS')
    (request,) = server.ready_requests
    assert str(request.url) == 'http://gateway.internal:9080/ready'
    assert request.headers['authorization'] == f'Bearer {GATEWAY_TOKEN}'
    assert request.headers['x-omi-service-caller'] == 'backend'
    # Each server is sent its own secret and never the other's.
    assert server.authorizations == {f'Bearer {MAPLE_KEY}'}


def test_a_gateway_started_without_private_mode_fails(check):
    server = FakeServer(ready={'managed_chat_provider': 'openai'})
    code, lines = _run(check, {**MAPLE_ENV, **GATEWAY_ENV}, server)

    assert code == 1
    line = _line(lines, 'gateway')
    assert line.startswith('FAIL')
    assert 'openai' in line and 'maple' in line and 'PRIVATE_LLM_PROVIDER' in line


def test_a_gateway_that_embeds_text_elsewhere_fails(check):
    server = FakeServer(ready={'managed_chat_provider': 'maple', 'managed_embeddings_provider': 'openai'})
    code, lines = _run(check, {**MAPLE_ENV, **GATEWAY_ENV}, server)

    assert code == 1
    line = _line(lines, 'gateway')
    assert line.startswith('FAIL')
    assert 'embed' in line and 'openai' in line


def test_gateway_embeddings_are_not_compared_while_private_embeddings_are_off(check):
    server = FakeServer(ready={'managed_chat_provider': 'local', 'managed_embeddings_provider': 'openai'})
    code, lines = _run(check, {**LOCAL_ENV, **GATEWAY_ENV}, server)

    assert code == 0, lines
    assert _line(lines, 'gateway').startswith('PASS')


def test_a_gateway_that_refuses_the_token_fails_without_printing_it(check):
    code, lines = _run(check, {**MAPLE_ENV, **GATEWAY_ENV}, FakeServer(ready_status=401))

    assert code == 1
    line = _line(lines, 'gateway')
    assert line.startswith('FAIL')
    assert '401' in line
    assert GATEWAY_TOKEN not in '\n'.join(lines)


def test_an_unreachable_gateway_fails_and_names_its_address(check):
    server = FakeServer()

    def no_gateway(request: httpx.Request) -> httpx.Response:
        if request.url.path == '/ready':
            raise httpx.ConnectError('connection refused', request=request)
        return server(request)

    code, lines = _run(check, {**MAPLE_ENV, **GATEWAY_ENV}, no_gateway)

    assert code == 1
    line = _line(lines, 'gateway')
    assert line.startswith('FAIL')
    assert 'gateway.internal:9080' in line


def test_the_legacy_token_name_and_the_default_address_are_used_like_the_backend_uses_them(check):
    server = FakeServer(ready={'managed_chat_provider': 'maple', 'managed_embeddings_provider': 'maple'})
    code, lines = _run(check, {**MAPLE_ENV, 'LLM_GATEWAY_SERVICE_TOKEN': GATEWAY_TOKEN}, server)

    assert code == 0, lines
    (request,) = server.ready_requests
    assert str(request.url) == 'http://127.0.0.1:9080/ready'
    assert request.headers['authorization'] == f'Bearer {GATEWAY_TOKEN}'


def test_without_a_gateway_token_the_gateway_is_not_asked(check):
    server = FakeServer()
    code, lines = _run(check, MAPLE_ENV, server)

    assert code == 0, lines
    line = _line(lines, 'gateway')
    assert line.startswith('SKIP')
    assert 'OMI_LLM_GATEWAY_SERVICE_TOKEN' in line
    assert server.ready_requests == []


def test_the_gateway_is_looked_for_where_the_backend_looks_for_it(check):
    from utils.llm import gateway_client

    assert check.GATEWAY_URL_ENV == gateway_client.LLM_GATEWAY_URL_ENV_VAR
    assert check.DEFAULT_GATEWAY_URL == gateway_client.DEFAULT_LLM_GATEWAY_URL
    assert check.GATEWAY_CALLER == gateway_client.LLM_GATEWAY_CALLER
    assert check.SERVICE_TOKEN_ENV_VARS == (
        gateway_client.LLM_GATEWAY_SERVICE_TOKEN_ENV_VAR,
        gateway_client.LEGACY_LLM_GATEWAY_SERVICE_TOKEN_ENV_VAR,
    )
