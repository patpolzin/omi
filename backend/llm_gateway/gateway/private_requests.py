"""Shape a chat-completions request for a private provider.

Maple Proxy and local OpenAI-compatible servers implement the common core of the
Chat Completions API and reject or ignore the rest. The gateway builds requests for
OpenAI first, so a private route passes through this allowlist last: only fields the
provider documents are sent. An allowlist fails safe; a new OpenAI-only field added
upstream is dropped here by default instead of breaking every private call.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from typing import Any

from config.private_llm import MAPLE, STRUCTURED_OUTPUT_PROMPT
from llm_gateway.gateway.cache_policy import INTERNAL_POLICY

_WIRE_FIELDS = frozenset(
    {
        'model',
        'messages',
        'stream',
        'stream_options',
        'tools',
        'tool_choice',
        'temperature',
        'top_p',
        'stop',
        'seed',
        'frequency_penalty',
        'presence_penalty',
        'max_tokens',
        'response_format',
        'reasoning_effort',
    }
)
# Gateway bookkeeping the provider adapter reads and removes before the wire.
_GATEWAY_FIELDS = frozenset({INTERNAL_POLICY})

# Maple and Ollama both document named reasoning levels for the gpt-oss family only, as
# low / medium / high. Other models get no level: Ollama answers 400 when one reaches a
# model without thinking.
_REASONING_LEVEL_MODEL_PREFIX = 'gpt-oss'
_REASONING_LEVELS = {
    'none': 'low',
    'minimal': 'low',
    'low': 'low',
    'medium': 'medium',
    'high': 'high',
    'xhigh': 'high',
    'max': 'high',
}

_JSON_ONLY_INSTRUCTION = 'Respond with a single JSON object and nothing else: no prose and no Markdown code fences.'


def sanitize_private_request(
    provider_request: dict[str, Any], *, provider: str, structured_output: str, vision_model: str | None = None
) -> None:
    """Reduce ``provider_request`` in place to what a private provider accepts.

    A request that carries images is sent to ``vision_model`` whatever its route says.
    Routes are chosen by feature, and a text feature can still be handed images:
    conversation notes take screen frames when a conversation has them. The heavy model
    of a private provider is often text-only and would refuse the whole request.
    """
    if 'max_completion_tokens' in provider_request:
        limit = provider_request.pop('max_completion_tokens')
        provider_request.setdefault('max_tokens', limit)

    for key in [key for key in provider_request if key not in _WIRE_FIELDS and key not in _GATEWAY_FIELDS]:
        del provider_request[key]

    if vision_model and _carries_images(provider_request.get('messages')):
        provider_request['model'] = vision_model

    # After the model is settled: the level depends on it.
    _fit_reasoning_effort(provider_request, provider=provider)

    messages = provider_request.get('messages')
    if isinstance(messages, list):
        provider_request['messages'] = [_plain_message(message) for message in messages]

    if structured_output == STRUCTURED_OUTPUT_PROMPT:
        _move_response_format_into_prompt(provider_request)


def _carries_images(messages: Any) -> bool:
    if not isinstance(messages, list):
        return False
    for message in messages:
        content = message.get('content') if isinstance(message, Mapping) else None
        if isinstance(content, list) and any(
            isinstance(part, Mapping) and part.get('type') == 'image_url' for part in content
        ):
            return True
    return False


def _fit_reasoning_effort(provider_request: dict[str, Any], *, provider: str) -> None:
    if 'reasoning_effort' not in provider_request:
        return
    effort = provider_request['reasoning_effort']
    if provider != MAPLE and effort == 'none':
        # Safe on any local model: a thinking model stops thinking, any other ignores it.
        return
    model = provider_request.get('model')
    level = _REASONING_LEVELS.get(effort) if isinstance(effort, str) else None
    if level is None or not isinstance(model, str) or not model.startswith(_REASONING_LEVEL_MODEL_PREFIX):
        del provider_request['reasoning_effort']
        return
    provider_request['reasoning_effort'] = level


def _plain_message(message: Any) -> Any:
    """Copy a message without OpenAI cache markers, Gemini tool-call extras or the `developer` role."""
    if not isinstance(message, Mapping):
        return message
    plain = dict(message)
    if plain.get('role') == 'developer':
        # OpenAI's name for a system message on its reasoning models; open models know only `system`.
        plain['role'] = 'system'
    content = plain.get('content')
    if isinstance(content, list):
        plain['content'] = [
            (
                {key: value for key, value in part.items() if key != 'prompt_cache_breakpoint'}
                if isinstance(part, Mapping)
                else part
            )
            for part in content
        ]
    tool_calls = plain.get('tool_calls')
    if isinstance(tool_calls, list):
        plain['tool_calls'] = [
            {key: value for key, value in call.items() if key != 'extra_content'} if isinstance(call, Mapping) else call
            for call in tool_calls
        ]
    return plain


def _move_response_format_into_prompt(provider_request: dict[str, Any]) -> None:
    """Ask for JSON in the prompt, for servers without ``response_format`` support.

    The caller still parses and validates the answer against its own schema; this
    only replaces provider-side enforcement with an instruction.
    """
    response_format = provider_request.pop('response_format', None)
    if not isinstance(response_format, Mapping):
        return
    kind = response_format.get('type')
    if kind == 'json_schema':
        json_schema = response_format.get('json_schema')
        schema = json_schema.get('schema') if isinstance(json_schema, Mapping) else None
        instruction = _JSON_ONLY_INSTRUCTION
        if isinstance(schema, Mapping):
            instruction += ' The object must validate against this JSON Schema:\n' + json.dumps(
                schema, separators=(',', ':'), sort_keys=True
            )
    elif kind == 'json_object':
        instruction = _JSON_ONLY_INSTRUCTION
    else:
        return

    messages = provider_request.get('messages')
    if not isinstance(messages, list):
        return
    # After the caller's own system prompt, so its instructions keep their position.
    index = 0
    while index < len(messages) and isinstance(messages[index], Mapping) and messages[index].get('role') == 'system':
        index += 1
    provider_request['messages'] = [*messages[:index], {'role': 'system', 'content': instruction}, *messages[index:]]
