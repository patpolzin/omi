"""Settings parser for private LLM providers (Maple Proxy, local OpenAI-compatible servers)."""

import pytest

from config.private_llm import (
    LOCAL,
    MAPLE,
    PrivateLLMConfigError,
    is_private_provider,
    load_private_llm_settings,
    validate_base_url,
)

LOCAL_ENV = {
    'PRIVATE_LLM_PROVIDER': 'local',
    'PRIVATE_LLM_MODEL_HEAVY': 'gpt-oss:20b',
    'PRIVATE_LLM_MODEL_LIGHT': 'gemma3:4b',
}


def test_unset_provider_means_no_private_mode():
    assert load_private_llm_settings({}) is None
    assert load_private_llm_settings({'PRIVATE_LLM_PROVIDER': '  '}) is None


def test_unknown_provider_names_the_variable():
    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_PROVIDER'):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'openai'})


def test_maple_defaults():
    settings = load_private_llm_settings({'PRIVATE_LLM_PROVIDER': ' Maple '})

    assert settings is not None
    assert settings.provider == MAPLE
    assert settings.base_url == 'http://127.0.0.1:8080/v1'
    assert settings.api_key_env == 'MAPLE_API_KEY'
    assert settings.default_api_key is None
    assert (settings.heavy_model, settings.light_model, settings.vision_model) == (
        'gpt-oss-120b',
        'glm-5-3-flash',
        'glm-5-3-flash',
    )
    assert settings.private_embeddings is True
    assert (settings.embedding_model, settings.embedding_dimensions) == ('nomic-embed-text', 768)
    assert settings.embedding_max_input_tokens == 2000
    assert settings.structured_output == 'json_schema'
    assert settings.request_timeout_seconds == 120.0


def test_maple_key_is_required_only_where_credentials_are_used():
    env = {'PRIVATE_LLM_PROVIDER': 'maple'}

    assert load_private_llm_settings(env) is not None
    with pytest.raises(PrivateLLMConfigError, match='MAPLE_API_KEY'):
        load_private_llm_settings(env, require_credentials=True)
    assert load_private_llm_settings({**env, 'MAPLE_API_KEY': 'k'}, require_credentials=True) is not None


def test_model_overrides_and_tiers():
    settings = load_private_llm_settings(
        {
            'PRIVATE_LLM_PROVIDER': 'maple',
            'PRIVATE_LLM_MODEL_HEAVY': 'glm-5-3',
            'PRIVATE_LLM_MODEL_LIGHT': 'auto:quick',
            'PRIVATE_LLM_MODEL_VISION': 'gemma4-31b',
        }
    )

    assert settings is not None
    assert settings.model_for_tier('heavy') == 'glm-5-3'
    assert settings.model_for_tier('light') == 'auto:quick'
    assert settings.model_for_tier('vision') == 'gemma4-31b'
    with pytest.raises(ValueError):
        settings.model_for_tier('huge')


def test_local_requires_explicit_models():
    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_MODEL_HEAVY'):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'local'})
    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_MODEL_LIGHT'):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'local', 'PRIVATE_LLM_MODEL_HEAVY': 'gpt-oss:20b'})


def test_local_defaults():
    settings = load_private_llm_settings(LOCAL_ENV, require_credentials=True)

    assert settings is not None
    assert settings.provider == LOCAL
    assert settings.base_url == 'http://127.0.0.1:11434/v1'
    assert settings.api_key_env == 'LOCAL_LLM_API_KEY'
    assert settings.default_api_key == 'local'
    assert settings.vision_model == 'gpt-oss:20b'
    assert settings.private_embeddings is False
    assert settings.embedding_model is None
    assert settings.embedding_dimensions is None


def test_local_embeddings_need_model_and_dimensions_together():
    settings = load_private_llm_settings(
        {**LOCAL_ENV, 'PRIVATE_LLM_EMBEDDING_MODEL': 'nomic-embed-text', 'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '768'}
    )
    assert settings is not None
    assert settings.private_embeddings is True
    assert settings.embedding_dimensions == 768

    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_EMBEDDING_DIMENSIONS'):
        load_private_llm_settings({**LOCAL_ENV, 'PRIVATE_LLM_EMBEDDING_MODEL': 'nomic-embed-text'})
    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_EMBEDDING_MODEL'):
        load_private_llm_settings({**LOCAL_ENV, 'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '768'})


def test_a_vector_size_other_than_the_default_models_must_name_its_model():
    # The default model has one vector size; another size can only belong to another model.
    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_EMBEDDING_MODEL'):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'maple', 'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '1024'})

    restated = load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'maple', 'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '768'})
    assert restated is not None
    assert (restated.embedding_model, restated.embedding_dimensions) == ('nomic-embed-text', 768)

    named = load_private_llm_settings(
        {
            'PRIVATE_LLM_PROVIDER': 'maple',
            'PRIVATE_LLM_EMBEDDING_MODEL': 'qwen3-embedding',
            'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '1024',
        }
    )
    assert named is not None
    assert (named.embedding_model, named.embedding_dimensions) == ('qwen3-embedding', 1024)


def test_embeddings_can_stay_on_the_existing_provider():
    settings = load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'maple', 'PRIVATE_LLM_EMBEDDINGS': 'off'})

    assert settings is not None
    assert settings.private_embeddings is False
    assert settings.embedding_model is None

    with pytest.raises(PrivateLLMConfigError, match='PRIVATE_LLM_EMBEDDINGS'):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'maple', 'PRIVATE_LLM_EMBEDDINGS': 'sometimes'})


@pytest.mark.parametrize(
    'url',
    [
        'http://127.0.0.1:8080/v1',
        'http://localhost:8080/v1',
        'http://10.0.0.5:8080/v1',
        'http://172.20.1.9/v1',
        'http://192.168.1.20:11434/v1',
        'http://100.101.102.103:11434/v1',
        'http://box.tailnet-name.ts.net:8080/v1',
        'http://maple-proxy:8080/v1',
        'http://host.docker.internal:8080/v1',
        'http://nas.local:11434/v1',
        'http://[::1]:8080/v1',
        'http://[fd7a:115c:a1e0::1]:8080/v1',
        'https://llm.example.com/v1',
    ],
)
def test_accepted_base_urls(url):
    assert validate_base_url(url, variable='MAPLE_BASE_URL') == url


@pytest.mark.parametrize(
    'url',
    [
        'http://llm.example.com/v1',
        'http://8.8.8.8/v1',
        'http://100.128.0.1/v1',
        'http://172.32.0.1/v1',
        'http://[2001:db8::1]/v1',
        'ftp://127.0.0.1/v1',
        'http://user:pw@127.0.0.1/v1',
        'http://127.0.0.1/v1?x=1',
        'http://127.0.0.1/v1#frag',
        'http:///v1',
        '127.0.0.1:8080/v1',
        '',
    ],
)
def test_rejected_base_urls(url):
    with pytest.raises(PrivateLLMConfigError, match='MAPLE_BASE_URL'):
        validate_base_url(url, variable='MAPLE_BASE_URL')


def test_rejection_message_does_not_echo_url_credentials():
    with pytest.raises(PrivateLLMConfigError) as excinfo:
        validate_base_url('http://user:hunter2@127.0.0.1/v1', variable='MAPLE_BASE_URL')

    assert 'hunter2' not in str(excinfo.value)


def test_trailing_slash_is_removed():
    settings = load_private_llm_settings(
        {'PRIVATE_LLM_PROVIDER': 'maple', 'MAPLE_BASE_URL': 'http://100.101.102.103:8080/v1/'}
    )

    assert settings is not None
    assert settings.base_url == 'http://100.101.102.103:8080/v1'


@pytest.mark.parametrize(
    'variable,value',
    [
        ('PRIVATE_LLM_EMBEDDING_DIMENSIONS', 'many'),
        ('PRIVATE_LLM_EMBEDDING_DIMENSIONS', '0'),
        ('PRIVATE_LLM_EMBEDDING_MAX_INPUT_TOKENS', '-5'),
        ('PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS', 'soon'),
        ('PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS', '0'),
        ('PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS', 'inf'),
        ('PRIVATE_LLM_STRUCTURED_OUTPUT', 'xml'),
    ],
)
def test_bad_values_name_their_variable(variable, value):
    with pytest.raises(PrivateLLMConfigError, match=variable):
        load_private_llm_settings({'PRIVATE_LLM_PROVIDER': 'maple', variable: value})


def test_structured_output_and_timeout_overrides():
    settings = load_private_llm_settings(
        {
            'PRIVATE_LLM_PROVIDER': 'maple',
            'PRIVATE_LLM_STRUCTURED_OUTPUT': 'Prompt',
            'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS': '300',
        }
    )

    assert settings is not None
    assert settings.structured_output == 'prompt'
    assert settings.request_timeout_seconds == 300.0


def test_is_private_provider():
    assert is_private_provider('maple')
    assert is_private_provider('local')
    assert not is_private_provider('openai')
    assert not is_private_provider('')
