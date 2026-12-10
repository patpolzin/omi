import os

from fastapi import APIRouter, HTTPException, status
from pydantic import ValidationError

from config.private_llm import PrivateLLMSettings, private_llm_settings
from llm_gateway.gateway.auth import ServiceAuthDependency
from llm_gateway.gateway.config_loader import ConfigValidationError, GatewayConfig
from llm_gateway.gateway.schemas import RolloutStage, Surface
from llm_gateway.routers.dependencies import get_gateway_config

router = APIRouter()

# The lane the backend embeds text through (utils.llm.gateway_client.OPENAI_EMBEDDINGS_AUTO_LANE_ID).
_TEXT_EMBEDDINGS_LANE = 'omi:auto:openai-embeddings'


@router.get('/health')
def get_health() -> dict[str, str]:
    return {'status': 'healthy'}


@router.get('/ready')
def get_ready(caller: ServiceAuthDependency) -> dict[str, object]:
    try:
        config = get_gateway_config()
    except (ConfigValidationError, ValidationError) as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway config is invalid',
        ) from exc

    private = private_llm_settings()
    if private is not None:
        return _private_ready(config, private)

    if _managed_anthropic_messages_enabled(config) and not os.getenv('ANTHROPIC_API_KEY', '').strip():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway managed messages provider is not configured',
        )
    if _managed_openai_chat_enabled(config) and not os.getenv('OPENAI_API_KEY', '').strip():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway managed chat provider is not configured',
        )
    if _managed_perplexity_chat_enabled(config) and not os.getenv('PERPLEXITY_API_KEY', '').strip():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway managed web search provider is not configured',
        )
    if _managed_systemone_provider_enabled(config) and not os.getenv('OPENROUTER_API_KEY', '').strip():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway managed systemone provider is not configured',
        )

    return {
        'status': 'ready',
        'lanes': sorted(config.lanes.keys()),
        'route_artifact_count': len(config.route_artifacts),
        # Keep the messages field backwards compatible; the desktop chat route
        # now has its own explicit provider readiness signal.
        'managed_messages_provider': 'anthropic' if _managed_anthropic_messages_enabled(config) else 'none',
        'managed_chat_provider': 'openai' if _managed_openai_chat_enabled(config) else 'none',
        'managed_web_search_provider': 'perplexity' if _managed_perplexity_chat_enabled(config) else 'none',
    }


def _private_ready(config: GatewayConfig, private: PrivateLLMSettings) -> dict[str, object]:
    """Readiness when a private provider serves generation.

    Only the private provider is required. Web search, Anthropic Messages and OpenAI text
    embeddings are optional extras here: each is reported when its key is set, and its lane
    fails per request with invalid_config when it is not. Requiring them would force an
    operator who wants no hosted provider to configure one anyway.
    """
    if not (os.getenv(private.api_key_env, '').strip() or private.default_api_key):
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail='llm gateway private provider is not configured',
        )
    messages = _managed_anthropic_messages_enabled(config) and os.getenv('ANTHROPIC_API_KEY', '').strip()
    web_search = _managed_perplexity_chat_enabled(config) and os.getenv('PERPLEXITY_API_KEY', '').strip()
    embeddings = _text_embeddings_provider(config)
    if embeddings == 'openai' and not os.getenv('OPENAI_API_KEY', '').strip():
        embeddings = 'none'
    return {
        'status': 'ready',
        'lanes': sorted(config.lanes.keys()),
        'route_artifact_count': len(config.route_artifacts),
        'managed_messages_provider': 'anthropic' if messages else 'none',
        'managed_chat_provider': private.provider,
        'managed_embeddings_provider': embeddings,
        'managed_web_search_provider': 'perplexity' if web_search else 'none',
    }


def _text_embeddings_provider(config: GatewayConfig) -> str:
    lane = config.lanes.get(_TEXT_EMBEDDINGS_LANE)
    route = config.route_artifacts.get(lane.active_route) if lane is not None else None
    return route.primary.provider if route is not None else 'none'


def _managed_anthropic_messages_enabled(config: GatewayConfig) -> bool:
    for lane in config.lanes.values():
        route = config.route_artifacts.get(lane.active_route)
        if lane.surface == Surface.ANTHROPIC_MESSAGES and route is not None and route.primary.provider == 'anthropic':
            return True
    return False


def _managed_openai_chat_enabled(config: GatewayConfig) -> bool:
    for lane in config.lanes.values():
        route = config.route_artifacts.get(lane.active_route)
        if lane.surface == Surface.OPENAI_CHAT_COMPLETIONS and route is not None and route.primary.provider == 'openai':
            return True
    return False


def _managed_perplexity_chat_enabled(config: GatewayConfig) -> bool:
    # The web-search lane is served by Perplexity over the OpenAI-compatible
    # surface. Desktop public-web turns have no direct-provider fallback, so a
    # gateway without the credential must report NotReady rather than accept
    # traffic it can only answer with a 502.
    for lane in config.lanes.values():
        route = config.route_artifacts.get(lane.active_route)
        if (
            lane.surface == Surface.OPENAI_CHAT_COMPLETIONS
            and route is not None
            and route.primary.provider == 'perplexity'
        ):
            return True
    return False


def _managed_systemone_provider_enabled(config: GatewayConfig) -> bool:
    for lane in config.lanes.values():
        route = config.route_artifacts.get(lane.active_route)
        if (
            lane.surface == Surface.OPENROUTER_SYSTEMONE
            and route is not None
            and route.primary.provider == 'openrouter'
            and route.rollout.stage == RolloutStage.ACTIVE
        ):
            return True
    return False
