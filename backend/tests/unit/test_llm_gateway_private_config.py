"""In private mode the gateway's lanes, providers, and readiness follow the private provider."""

import pytest
from fastapi.testclient import TestClient

from llm_gateway.gateway.config_loader import load_gateway_config
from llm_gateway.gateway.auth import ServiceCaller
from llm_gateway.gateway.credentials import build_omi_managed_credential_context
from llm_gateway.gateway.provider_types import ProviderFailure
from llm_gateway.gateway.providers import OpenAICompatibleChatCompletionProvider, _resolve_provider_api_key
from llm_gateway.gateway.schemas import FailureClass, ProviderRef
from llm_gateway.routers import dependencies
from llm_gateway.routers.openai_compatible import _request_stream_usage
from tests.unit.private_llm_mode import LOCAL_ENV, MAPLE_ENV, private_llm_mode

# Lanes a private provider cannot serve. They keep their own provider and are listed in
# backend/docs/private-llm.md; a lane missing from here must route privately.
KEPT_LANES = {
    # Web search has no private equivalent.
    'omi:auto:web-search',
    # Vertex embeddings for screen activity and the desktop proxy.
    'omi:auto:gemini-embeddings',
    # The request names a document by its OpenAI file id, which only OpenAI can read.
    'omi:auto:file-chat-documents',
}
KEPT_LANE_PREFIXES = (
    # Desktop app lanes; the desktop client is out of scope for private mode.
    'omi:auto:desktop-',
    # Dream runs on reserved Vertex capacity only.
    'omi:auto:dream-',
)
# Jev decision models (off unless CONVERSATION_RELEVANCE_JEV_PERCENT is set) and Anthropic Messages.
KEPT_SURFACES = {'openrouter.systemone', 'anthropic.messages'}


def _is_kept(lane) -> bool:
    return (
        lane.lane_id in KEPT_LANES or lane.lane_id.startswith(KEPT_LANE_PREFIXES) or lane.surface.value in KEPT_SURFACES
    )


def _routes(config, lane):
    return [config.route_artifacts[lane.active_route], config.route_artifacts[lane.last_known_good]]


LOCAL_WITH_EMBEDDINGS_ENV = {
    **LOCAL_ENV,
    'PRIVATE_LLM_EMBEDDING_MODEL': 'nomic-embed-text',
    'PRIVATE_LLM_EMBEDDING_DIMENSIONS': '768',
}
TEXT_EMBEDDINGS = 'omi:auto:openai-embeddings -> openai/text-embedding-3-large'


@pytest.mark.parametrize(
    'env,provider,expected_strays',
    [
        (MAPLE_ENV, 'maple', []),
        (LOCAL_WITH_EMBEDDINGS_ENV, 'local', []),
        # A local server serves embeddings only once a model and its dimension are named.
        (LOCAL_ENV, 'local', [TEXT_EMBEDDINGS]),
        ({**MAPLE_ENV, 'PRIVATE_LLM_EMBEDDINGS': 'off'}, 'maple', [TEXT_EMBEDDINGS]),
    ],
)
def test_every_lane_a_private_provider_can_serve_routes_to_it(env, provider, expected_strays):
    with private_llm_mode(env):
        config = load_gateway_config(prod_mode=True)

    strays = sorted(
        {
            f'{lane.lane_id} -> {route.primary.provider}/{route.primary.model}'
            for lane in config.lanes.values()
            if not _is_kept(lane)
            for route in _routes(config, lane)
            if route.primary.provider != provider
        }
    )

    assert strays == expected_strays


@pytest.mark.parametrize('env', [MAPLE_ENV, LOCAL_ENV])
def test_document_file_chat_stays_with_the_provider_that_stores_the_document(env):
    with private_llm_mode(env):
        config = load_gateway_config(prod_mode=True)

    lane = config.lanes['omi:auto:file-chat-documents']

    assert {route.primary.provider for route in _routes(config, lane)} == {'openai'}


@pytest.mark.parametrize('env', [MAPLE_ENV, LOCAL_ENV])
def test_private_routes_never_fall_back_to_another_provider(env):
    with private_llm_mode(env):
        config = load_gateway_config(prod_mode=True)

    private_routes = [
        route for route in config.route_artifacts.values() if route.primary.provider in {'maple', 'local'}
    ]

    assert len(private_routes) > 40
    assert [route.route_artifact_id for route in private_routes if route.fallbacks] == []


def test_feature_lanes_use_the_private_model_for_their_tier():
    with private_llm_mode(MAPLE_ENV):
        config = load_gateway_config(prod_mode=True)

    def model(lane_id):
        return config.route_artifacts[config.lanes[lane_id].active_route].primary.model

    assert model('omi:auto:conv-structure') == 'gpt-oss-120b'
    assert model('omi:auto:conv-discard') == 'glm-5-3-flash'
    assert model('omi:auto:openglass') == 'glm-5-3-flash'


def test_private_chat_lanes_stream_and_wait_long_enough():
    with private_llm_mode({**MAPLE_ENV, 'PRIVATE_LLM_REQUEST_TIMEOUT_SECONDS': '200'}):
        config = load_gateway_config(prod_mode=True)

    lane = config.lanes['omi:auto:chat-responses']
    route = config.route_artifacts[lane.active_route]

    assert lane.capabilities.streaming is True
    assert route.timeouts.request_ms >= 200_000
    assert all(
        route.timeouts.request_ms >= 200_000
        for route in config.route_artifacts.values()
        if route.primary.provider == 'maple'
    )


def test_a_longer_reviewed_deadline_is_kept():
    with private_llm_mode(MAPLE_ENV):
        config = load_gateway_config(prod_mode=True)

    longest = max(
        route.timeouts.request_ms for route in config.route_artifacts.values() if route.primary.provider == 'maple'
    )

    assert longest == 900_000


def test_hand_written_lanes_route_privately_too():
    with private_llm_mode(LOCAL_ENV):
        config = load_gateway_config(prod_mode=True)

    for lane_id, expected in (
        ('omi:auto:chat-structured', 'gpt-oss:20b'),
        ('omi:auto:public-shared-conversation-chat', 'gpt-oss:20b'),
    ):
        lane = config.lanes[lane_id]
        for route in _routes(config, lane):
            assert (route.primary.provider, route.primary.model) == ('local', expected)


def test_maple_serves_the_text_embedding_lane():
    with private_llm_mode(MAPLE_ENV):
        config = load_gateway_config(prod_mode=True)

    route = config.route_artifacts[config.lanes['omi:auto:openai-embeddings'].active_route]

    assert (route.primary.provider, route.primary.model) == ('maple', 'nomic-embed-text')
    assert route.fallbacks == []


@pytest.mark.parametrize('env', [{**MAPLE_ENV, 'PRIVATE_LLM_EMBEDDINGS': 'off'}, LOCAL_ENV])
def test_the_embedding_lane_stays_on_openai_without_a_private_embedding_model(env):
    with private_llm_mode(env):
        config = load_gateway_config(prod_mode=True)

    route = config.route_artifacts[config.lanes['omi:auto:openai-embeddings'].active_route]

    assert (route.primary.provider, route.primary.model) == ('openai', 'text-embedding-3-large')


def test_private_mode_off_leaves_openai_routes_alone():
    config = load_gateway_config(prod_mode=True)

    providers = {route.primary.provider for route in config.route_artifacts.values()}

    assert providers.isdisjoint({'maple', 'local'})
    assert config.route_artifacts[config.lanes['omi:auto:conv-structure'].active_route].primary.provider == 'openai'


# --- provider registry ---


@pytest.fixture
def fresh_registry():
    dependencies.get_provider_registry.cache_clear()
    yield
    dependencies.get_provider_registry.cache_clear()


def test_the_registry_holds_maple_at_its_configured_address(fresh_registry):
    with private_llm_mode({**MAPLE_ENV, 'MAPLE_BASE_URL': 'http://100.64.0.7:8080/v1/'}):
        provider = dependencies.get_provider_registry().provider_for('maple')

    assert isinstance(provider, OpenAICompatibleChatCompletionProvider)
    assert provider._base_url == 'http://100.64.0.7:8080/v1'
    assert provider._api_key_env == 'MAPLE_API_KEY'
    assert provider._default_api_key is None


def test_the_registry_holds_a_keyless_local_server(fresh_registry):
    with private_llm_mode(LOCAL_ENV):
        provider = dependencies.get_provider_registry().provider_for('local')

    assert provider._base_url == 'http://100.101.102.103:11434/v1'
    assert provider._default_api_key == 'local'


def test_the_registry_has_no_private_provider_when_the_mode_is_off(fresh_registry):
    registry = dependencies.get_provider_registry()

    assert registry.provider_for('maple') is None
    assert registry.provider_for('local') is None


def _managed():
    return build_omi_managed_credential_context(ServiceCaller(name='backend'))


def test_a_keyless_server_gets_the_placeholder_key(monkeypatch):
    monkeypatch.delenv('LOCAL_LLM_API_KEY', raising=False)

    key = _resolve_provider_api_key(
        credentials=_managed(),
        provider_ref=ProviderRef(provider='local', model='gpt-oss:20b'),
        api_key_env='LOCAL_LLM_API_KEY',
        default_api_key='local',
    )

    assert key == 'local'


def test_a_configured_key_wins_over_the_placeholder(monkeypatch):
    monkeypatch.setenv('LOCAL_LLM_API_KEY', 'real-local-key')

    key = _resolve_provider_api_key(
        credentials=_managed(),
        provider_ref=ProviderRef(provider='local', model='gpt-oss:20b'),
        api_key_env='LOCAL_LLM_API_KEY',
        default_api_key='local',
    )

    assert key == 'real-local-key'


def test_a_missing_maple_key_fails_the_request_as_a_config_error(monkeypatch):
    monkeypatch.delenv('MAPLE_API_KEY', raising=False)

    with pytest.raises(ProviderFailure) as raised:
        _resolve_provider_api_key(
            credentials=_managed(),
            provider_ref=ProviderRef(provider='maple', model='gpt-oss-120b'),
            api_key_env='MAPLE_API_KEY',
            default_api_key=None,
        )

    assert raised.value.failure_class == FailureClass.INVALID_CONFIG


@pytest.mark.parametrize('provider', ['maple', 'local'])
def test_streams_from_private_providers_ask_for_usage(provider):
    request = {'stream': True}

    _request_stream_usage(request, provider)

    assert request['stream_options'] == {'include_usage': True}


# --- readiness ---


@pytest.fixture
def gateway_client(monkeypatch):
    from llm_gateway.main import app

    monkeypatch.setenv('LLM_GATEWAY_SERVICE_TOKEN', 'shared-secret')
    dependencies.get_gateway_config.cache_clear()
    client = TestClient(app)
    client.headers.update({'authorization': 'Bearer shared-secret', 'x-omi-service-caller': 'backend'})
    yield client
    dependencies.get_gateway_config.cache_clear()


def test_ready_needs_only_the_maple_key_in_maple_mode(gateway_client, monkeypatch):
    for name in ('OPENAI_API_KEY', 'ANTHROPIC_API_KEY', 'PERPLEXITY_API_KEY', 'OPENROUTER_API_KEY'):
        monkeypatch.delenv(name, raising=False)

    with private_llm_mode(MAPLE_ENV):
        dependencies.get_gateway_config.cache_clear()
        response = gateway_client.get('/ready')

    assert response.status_code == 200
    body = response.json()
    assert body['managed_chat_provider'] == 'maple'
    assert body['managed_web_search_provider'] == 'none'
    assert body['managed_messages_provider'] == 'none'


def test_ready_reports_the_optional_providers_that_have_keys(gateway_client, monkeypatch):
    monkeypatch.setenv('PERPLEXITY_API_KEY', 'test-perplexity-key-not-real')

    with private_llm_mode(MAPLE_ENV):
        dependencies.get_gateway_config.cache_clear()
        body = gateway_client.get('/ready').json()

    assert body['managed_web_search_provider'] == 'perplexity'


@pytest.mark.parametrize(
    ('env', 'openai_key', 'expected'),
    [
        (MAPLE_ENV, None, 'maple'),
        (LOCAL_WITH_EMBEDDINGS_ENV, None, 'local'),
        # Embeddings left with OpenAI are reported only while OpenAI holds a key, like the other extras.
        ({**MAPLE_ENV, 'PRIVATE_LLM_EMBEDDINGS': 'off'}, 'test-openai-key-not-real', 'openai'),
        ({**MAPLE_ENV, 'PRIVATE_LLM_EMBEDDINGS': 'off'}, None, 'none'),
        (LOCAL_ENV, None, 'none'),
    ],
)
def test_ready_names_the_provider_that_embeds_text(gateway_client, monkeypatch, env, openai_key, expected):
    if openai_key is None:
        monkeypatch.delenv('OPENAI_API_KEY', raising=False)
    else:
        monkeypatch.setenv('OPENAI_API_KEY', openai_key)

    with private_llm_mode(env):
        dependencies.get_gateway_config.cache_clear()
        body = gateway_client.get('/ready').json()

    assert body['managed_embeddings_provider'] == expected


def test_ready_fails_without_the_maple_key(gateway_client, monkeypatch):
    with private_llm_mode({'PRIVATE_LLM_PROVIDER': 'maple'}):
        monkeypatch.delenv('MAPLE_API_KEY', raising=False)
        dependencies.get_gateway_config.cache_clear()
        response = gateway_client.get('/ready')

    assert response.status_code == 503
    assert response.json()['detail'] == 'llm gateway private provider is not configured'


def test_ready_needs_no_key_for_a_local_server(gateway_client, monkeypatch):
    for name in ('OPENAI_API_KEY', 'ANTHROPIC_API_KEY', 'PERPLEXITY_API_KEY', 'OPENROUTER_API_KEY'):
        monkeypatch.delenv(name, raising=False)

    with private_llm_mode(LOCAL_ENV):
        dependencies.get_gateway_config.cache_clear()
        response = gateway_client.get('/ready')

    assert response.status_code == 200
    assert response.json()['managed_chat_provider'] == 'local'
