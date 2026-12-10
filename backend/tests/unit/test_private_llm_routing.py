"""Feature routing when a private LLM provider is configured."""

import pytest

from config.private_llm import load_private_llm_settings
from tests.unit.private_llm_mode import LOCAL_ENV, MAPLE_ENV, private_llm_mode
from utils.llm import gateway_resilience, model_config
from utils.llm.model_constants import LUNA_MODEL

MAPLE = load_private_llm_settings(
    {
        'PRIVATE_LLM_PROVIDER': 'maple',
        'PRIVATE_LLM_MODEL_HEAVY': 'heavy-model',
        'PRIVATE_LLM_MODEL_LIGHT': 'light-model',
        'PRIVATE_LLM_MODEL_VISION': 'vision-model',
    }
)


def test_overlay_maps_each_tier():
    routes = {
        'memories': (LUNA_MODEL, 'openai'),
        'conv_discard': ('gpt-5-nano', 'openai'),
        'file_chat_vision': (LUNA_MODEL, 'openai'),
        'openglass': (LUNA_MODEL, 'openai'),
        'screen_frame_judge': (LUNA_MODEL, 'openai'),
        'wrapped_analysis': ('gemini-3-flash-preview', 'openrouter'),
        'session_titles': ('gemini-3.5-flash-lite', 'gemini'),
    }

    overlaid = model_config.apply_private_overlay(routes, MAPLE)

    assert overlaid == {
        'memories': ('heavy-model', 'maple'),
        'conv_discard': ('light-model', 'maple'),
        'file_chat_vision': ('vision-model', 'maple'),
        'openglass': ('vision-model', 'maple'),
        'screen_frame_judge': ('vision-model', 'maple'),
        'wrapped_analysis': ('heavy-model', 'maple'),
        'session_titles': ('heavy-model', 'maple'),
    }


def test_overlay_keeps_surfaces_a_private_provider_cannot_serve():
    routes = {'web_search': ('sonar-pro', 'perplexity'), 'legacy_agent': ('claude-sonnet-4-6', 'anthropic')}

    assert model_config.apply_private_overlay(routes, MAPLE) == routes


def test_overlay_keeps_document_file_chat_where_the_document_is_stored():
    # The request names a file by its OpenAI id; no other provider can read it.
    routes = {'file_chat_documents': (LUNA_MODEL, 'openai'), 'file_chat_vision': (LUNA_MODEL, 'openai')}

    assert model_config.apply_private_overlay(routes, MAPLE) == {
        'file_chat_documents': (LUNA_MODEL, 'openai'),
        'file_chat_vision': ('vision-model', 'maple'),
    }


def test_overlay_does_not_mutate_its_input():
    routes = {'memories': (LUNA_MODEL, 'openai')}

    model_config.apply_private_overlay(routes, MAPLE)

    assert routes == {'memories': (LUNA_MODEL, 'openai')}


def test_default_routing_is_unchanged_without_private_mode():
    assert model_config.get_model_config('memories') == (LUNA_MODEL, 'openai')
    assert model_config.feature_request_timeout('conv_discard') is None
    assert model_config.feature_request_timeout('conv_structure') == 60.0


def test_maple_mode_routes_every_text_feature_privately():
    with private_llm_mode(MAPLE_ENV):
        assert model_config.get_model_config('chat_agent') == ('gpt-oss-120b', 'maple')
        assert model_config.get_model_config('conv_discard') == ('glm-5-3-flash', 'maple')
        assert model_config.get_model_config('fair_use') == ('gpt-oss-120b', 'maple')
        assert model_config.get_model_config('web_search') == ('sonar-pro', 'perplexity')
        elsewhere = {
            feature: model_config.get_model_config(feature)
            for feature in model_config.get_all_configured_features()
            if model_config.get_provider(feature) not in {'maple', 'perplexity'}
        }
        # The one feature a private provider cannot serve: its document is stored at OpenAI.
        assert elsewhere == {'file_chat_documents': (LUNA_MODEL, 'openai')}

    assert model_config.get_model_config('chat_agent') == (LUNA_MODEL, 'openai')


def test_private_routes_carry_no_openai_cache_options():
    with private_llm_mode(MAPLE_ENV):
        for feature in sorted(model_config.get_all_configured_features()):
            model, provider = model_config.get_model_config(feature)
            if provider == 'maple':
                assert model_config.get_route_options(feature, model, provider) == {}, feature


def test_local_mode_uses_the_configured_models():
    with private_llm_mode(LOCAL_ENV):
        assert model_config.get_model_config('memories') == ('gpt-oss:20b', 'local')
        assert model_config.get_model_config('conv_folder') == ('gemma3:4b', 'local')
        assert model_config.get_model_config('openglass') == ('gpt-oss:20b', 'local')


def test_private_mode_lengthens_request_deadlines():
    with private_llm_mode(MAPLE_ENV):
        assert model_config.feature_request_timeout('conv_discard') == 120.0
        assert model_config.feature_request_timeout('conv_structure') == 120.0
        assert gateway_resilience.gateway_first_byte_timeout_seconds() == 120.0
        assert gateway_resilience.gateway_transport_timeout().read == 120.0

    with private_llm_mode({**MAPLE_ENV, 'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS': '30'}):
        assert model_config.feature_request_timeout('conv_discard') == 30.0
        # A feature that already needs longer keeps its own deadline.
        assert model_config.feature_request_timeout('conv_structure') == 60.0

    assert gateway_resilience.gateway_first_byte_timeout_seconds() == 15.0


def test_explicit_gateway_deadline_wins_over_the_private_default(monkeypatch):
    monkeypatch.setenv('OMI_LLM_GATEWAY_FIRST_BYTE_TIMEOUT_SECONDS', '45')

    with private_llm_mode(MAPLE_ENV):
        assert gateway_resilience.gateway_first_byte_timeout_seconds() == 45.0


def test_unusable_private_configuration_stops_the_import():
    with pytest.raises(Exception, match='PRIVATE_LLM_PROVIDER'):
        with private_llm_mode({'PRIVATE_LLM_PROVIDER': 'not-a-provider'}):
            pass

    assert model_config.get_model_config('memories') == (LUNA_MODEL, 'openai')
