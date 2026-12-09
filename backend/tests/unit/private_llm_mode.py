"""Test helper: run a block with a private LLM provider configured.

``utils.llm.model_config`` resolves its feature map at import, so entering and leaving
private mode reloads it. The module object is reused, so functions other modules already
imported from it see the reloaded state.
"""

from __future__ import annotations

import importlib
from contextlib import contextmanager
from typing import Iterator, Mapping

import pytest

from config import private_llm

MAPLE_ENV = {'PRIVATE_LLM_PROVIDER': 'maple', 'MAPLE_API_KEY': 'test-maple-key-not-real'}
LOCAL_ENV = {
    'PRIVATE_LLM_PROVIDER': 'local',
    'LOCAL_LLM_BASE_URL': 'http://100.101.102.103:11434/v1',
    'PRIVATE_LLM_MODEL_HEAVY': 'gpt-oss:20b',
    'PRIVATE_LLM_MODEL_LIGHT': 'gemma3:4b',
}
_PRIVATE_ENV_NAMES = (
    'PRIVATE_LLM_PROVIDER',
    'MAPLE_BASE_URL',
    'MAPLE_API_KEY',
    'LOCAL_LLM_BASE_URL',
    'LOCAL_LLM_API_KEY',
    'PRIVATE_LLM_MODEL_HEAVY',
    'PRIVATE_LLM_MODEL_LIGHT',
    'PRIVATE_LLM_MODEL_VISION',
    'PRIVATE_LLM_EMBEDDINGS',
    'PRIVATE_LLM_EMBEDDING_MODEL',
    'PRIVATE_LLM_EMBEDDING_DIMENSIONS',
    'PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS',
    'PRIVATE_LLM_STRUCTURED_OUTPUT',
    'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS',
)


def _reload_routing() -> None:
    from utils.llm import model_config

    private_llm.private_llm_settings.cache_clear()
    importlib.reload(model_config)


@contextmanager
def private_llm_mode(env: Mapping[str, str]) -> Iterator[None]:
    """Configure private mode from ``env`` (and only ``env``) for the block."""
    try:
        with pytest.MonkeyPatch.context() as patch:
            for name in _PRIVATE_ENV_NAMES:
                patch.delenv(name, raising=False)
            for name, value in env.items():
                patch.setenv(name, value)
            _reload_routing()
            yield
    finally:
        _reload_routing()
