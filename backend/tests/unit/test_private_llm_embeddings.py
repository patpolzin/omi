"""Private embeddings go to the private provider through the gateway and nowhere else."""

from __future__ import annotations

import os
from unittest.mock import MagicMock, patch

import httpx
import pytest

os.environ.setdefault('OPENAI_API_KEY', 'sk-test-not-real')
os.environ.setdefault('ENCRYPTION_SECRET', 'omi_ZwB2ZNqB2HHpMK6wStk7sTpavJiPTFg7gXUHnc4tFABPU6pZ2c2DKgehtfgi4RZv')

import utils.llm.clients as clients  # noqa: E402
from config.private_llm import text_embedding_dimensions  # noqa: E402
from tests.unit.private_llm_mode import LOCAL_ENV, MAPLE_ENV, private_llm_mode  # noqa: E402
from utils.llm import gateway_client  # noqa: E402
from utils.llm.gateway_client import LLM_GATEWAY_FEATURE_MODE_ENV_VAR  # noqa: E402


def _no_direct_openai():
    """Fail the test if anything builds a direct OpenAI embeddings client."""
    return patch.object(clients, 'OpenAIEmbeddings', MagicMock(side_effect=AssertionError('direct OpenAI client')))


def test_maple_embeddings_use_the_gateway_even_when_the_feature_switch_is_off(monkeypatch):
    monkeypatch.delenv(LLM_GATEWAY_FEATURE_MODE_ENV_VAR, raising=False)
    gateway_call = MagicMock(return_value=[[0.1, 0.2], [0.3, 0.4]])

    with private_llm_mode(MAPLE_ENV), _no_direct_openai(), patch.object(
        clients, 'invoke_openai_embeddings_gateway', gateway_call
    ):
        vectors = clients.embeddings.embed_documents(['alpha', 'beta'])

    assert vectors == [[0.1, 0.2], [0.3, 0.4]]
    assert gateway_call.call_args.args == (['alpha', 'beta'],)
    assert 'byok_api_key' not in gateway_call.call_args.kwargs


def test_a_users_openai_key_is_never_used_for_private_embeddings():
    # A BYOK OpenAI vector has 3072 dimensions and would corrupt a 768-dimension index.
    gateway_call = MagicMock(return_value=[[0.5]])

    with private_llm_mode(MAPLE_ENV), _no_direct_openai(), patch.object(
        clients, 'invoke_openai_embeddings_gateway', gateway_call
    ), patch.object(clients, 'get_byok_key', MagicMock(return_value='sk-user')):
        vector = clients.embeddings.embed_query('q')

    assert vector == [0.5]
    assert 'byok_api_key' not in gateway_call.call_args.kwargs


@pytest.mark.parametrize('status_code', [404, 500])
def test_a_failed_private_embedding_is_not_retried_against_openai(status_code):
    failure = httpx.HTTPStatusError('gateway error', request=MagicMock(), response=MagicMock(status_code=status_code))

    with private_llm_mode(MAPLE_ENV), _no_direct_openai(), patch.object(
        clients, 'invoke_openai_embeddings_gateway', MagicMock(side_effect=failure)
    ):
        with pytest.raises(httpx.HTTPStatusError):
            clients.embeddings.embed_query('q')


@pytest.mark.asyncio
async def test_async_private_embeddings_use_the_gateway_too():
    async def fake_async(texts, **kwargs):
        assert 'byok_api_key' not in kwargs
        return [[0.7] for _ in texts]

    with private_llm_mode(MAPLE_ENV), _no_direct_openai(), patch.object(
        clients, 'ainvoke_openai_embeddings_gateway', fake_async
    ):
        assert await clients.embeddings.aembed_documents(['x', 'y']) == [[0.7], [0.7]]
        assert await clients.embeddings.aembed_query('x') == [0.7]


def test_private_embeddings_wait_as_long_as_private_generation():
    gateway_call = MagicMock(return_value=[[0.5]])

    with private_llm_mode({**MAPLE_ENV, 'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS': '90'}), patch.object(
        clients, 'invoke_openai_embeddings_gateway', gateway_call
    ):
        clients.embeddings.embed_query('q')

    assert gateway_call.call_args.kwargs['timeout_seconds'] == 90.0


def test_openai_embeddings_are_unchanged_when_private_embeddings_are_off(monkeypatch):
    monkeypatch.delenv(LLM_GATEWAY_FEATURE_MODE_ENV_VAR, raising=False)
    direct = MagicMock()
    direct.embed_query.return_value = [0.9]
    proxy = clients._OpenAIEmbeddingsProxy(model='text-embedding-3-large', default=None, ctor_kwargs={})

    with private_llm_mode(LOCAL_ENV), patch.object(
        clients, 'OpenAIEmbeddings', MagicMock(return_value=direct)
    ), patch.object(clients, 'get_byok_key', MagicMock(return_value=None)):
        assert proxy.embed_query('q') == [0.9]


# --- vector size ---


def test_the_vector_size_follows_the_embedding_model():
    assert text_embedding_dimensions() == 3072
    with private_llm_mode(MAPLE_ENV):
        assert text_embedding_dimensions() == 768
    with private_llm_mode(LOCAL_ENV):
        assert text_embedding_dimensions() == 3072
    with private_llm_mode(
        {**LOCAL_ENV, 'PRIVATE_LLM_EMBEDDING_MODEL': 'bge-m3', 'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '1024'}
    ):
        assert text_embedding_dimensions() == 1024


# --- request sizing ---


class _CharEncoding:
    """One token per character keeps the arithmetic in these tests visible."""

    def encode_ordinary(self, text):
        return list(text)


@pytest.fixture
def char_tokens(monkeypatch):
    monkeypatch.setattr(gateway_client, '_openai_embedding_encoding', lambda: _CharEncoding())


def test_private_inputs_are_cut_to_the_private_models_context(char_tokens):
    with private_llm_mode({**MAPLE_ENV, 'PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS': '10'}):
        batches = gateway_client._openai_embedding_batches(['a' * 25])

    assert batches == [['a' * 10]]


def test_private_batches_stay_small(char_tokens):
    with private_llm_mode(MAPLE_ENV):
        batches = gateway_client._openai_embedding_batches(['x'] * 70)

    assert [len(batch) for batch in batches] == [32, 32, 6]


def test_openai_inputs_keep_the_openai_limits(char_tokens):
    batches = gateway_client._openai_embedding_batches(['a' * 5000] + ['x'] * 70)

    assert batches == [['a' * 5000] + ['x'] * 70]
