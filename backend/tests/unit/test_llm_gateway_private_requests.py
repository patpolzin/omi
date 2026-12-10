"""The request a private provider receives carries only fields it documents."""

import copy

import pytest

from llm_gateway.gateway.private_requests import sanitize_private_request

SCHEMA_FORMAT = {
    'type': 'json_schema',
    'json_schema': {
        'name': 'Verdict',
        'strict': True,
        'schema': {'type': 'object', 'properties': {'discard': {'type': 'boolean'}}, 'required': ['discard']},
    },
}


def _request(**extra):
    return {'model': 'gpt-oss-120b', 'messages': [{'role': 'user', 'content': 'hi'}], 'stream': False, **extra}


def _sanitized(request, *, provider='maple', structured_output='json_schema'):
    sanitize_private_request(request, provider=provider, structured_output=structured_output)
    return request


@pytest.mark.parametrize(
    'field,value',
    [
        ('service_tier', 'flex'),
        ('prompt_cache_key', 'gateway-abc'),
        ('prompt_cache_options', {'mode': 'explicit'}),
        ('prompt_cache_retention', '24h'),
        ('user', 'uid-1'),
        ('store', True),
        ('logit_bias', {'1': 2}),
        ('logprobs', True),
        ('top_logprobs', 3),
        ('n', 2),
        ('google', {'thinking_config': {'thinking_budget': 0}}),
        ('pt_overflow_origin', 'x'),
        ('reserved_capacity_only', True),
        ('extra_body', {'prompt_cache_retention': '24h'}),
        ('_dream_capacity_mode', 'reserved'),
    ],
)
def test_drops_fields_a_private_provider_does_not_document(field, value):
    assert field not in _sanitized(_request(**{field: value}))


def test_keeps_the_documented_chat_fields():
    kept = {
        'stream_options': {'include_usage': True},
        'tools': [{'type': 'function', 'function': {'name': 'search', 'parameters': {'type': 'object'}}}],
        'tool_choice': 'auto',
        'temperature': 0.2,
        'top_p': 0.9,
        'stop': ['\n\n'],
        'seed': 7,
        'frequency_penalty': 0.1,
        'presence_penalty': 0.1,
        'max_tokens': 256,
        'response_format': copy.deepcopy(SCHEMA_FORMAT),
    }
    request = _sanitized(_request(**copy.deepcopy(kept)))

    assert {key: request[key] for key in kept} == kept
    assert request['model'] == 'gpt-oss-120b'
    assert request['stream'] is False


def test_renames_the_openai_output_limit():
    assert _sanitized(_request(max_completion_tokens=150))['max_tokens'] == 150
    assert 'max_completion_tokens' not in _sanitized(_request(max_completion_tokens=150))


def test_an_explicit_max_tokens_wins_over_the_renamed_limit():
    request = _sanitized(_request(max_completion_tokens=150, max_tokens=90))

    assert request['max_tokens'] == 90
    assert 'max_completion_tokens' not in request


@pytest.mark.parametrize(
    'effort,expected',
    [
        ('none', 'low'),
        ('minimal', 'low'),
        ('low', 'low'),
        ('medium', 'medium'),
        ('high', 'high'),
        ('xhigh', 'high'),
        ('max', 'high'),
    ],
)
def test_maple_reasoning_effort_is_clamped_to_its_vocabulary(effort, expected):
    assert _sanitized(_request(reasoning_effort=effort))['reasoning_effort'] == expected


def test_maple_drops_an_unrecognized_reasoning_effort():
    assert 'reasoning_effort' not in _sanitized(_request(reasoning_effort='extreme'))
    assert 'reasoning_effort' not in _sanitized(_request(reasoning_effort=7))


def test_maple_sends_reasoning_effort_only_to_models_that_document_it():
    request = _request(reasoning_effort='medium')
    request['model'] = 'glm-5-3-flash'

    assert 'reasoning_effort' not in _sanitized(request)


def test_gateway_bookkeeping_survives_for_the_provider_adapter_to_remove():
    policy = {'lane': 'omi:auto:memories', 'mode': 'off', 'prefix_tokens': 0, 'seed': False}

    assert _sanitized(_request(_gateway_cache_policy=policy))['_gateway_cache_policy'] == policy


def test_local_servers_are_always_told_when_not_to_think():
    request = _request(reasoning_effort='none')
    request['model'] = 'gemma3:4b'

    assert _sanitized(request, provider='local')['reasoning_effort'] == 'none'


def test_local_models_without_documented_levels_get_no_reasoning_effort():
    # Ollama answers 400 "does not support thinking" when a level reaches a model without thinking.
    request = _request(reasoning_effort='medium')
    request['model'] = 'gemma3:4b'

    assert 'reasoning_effort' not in _sanitized(request, provider='local')


def test_local_gpt_oss_gets_its_documented_levels():
    request = _request(reasoning_effort='xhigh')
    request['model'] = 'gpt-oss:20b'

    assert _sanitized(request, provider='local')['reasoning_effort'] == 'high'


def test_strips_cache_breakpoints_and_tool_call_extras_from_messages():
    request = _request(
        messages=[
            {
                'role': 'system',
                'content': [{'type': 'text', 'text': 'rules', 'prompt_cache_breakpoint': {'mode': 'explicit'}}],
            },
            {
                'role': 'assistant',
                'content': None,
                'tool_calls': [
                    {
                        'id': 'c1',
                        'type': 'function',
                        'function': {'name': 'search', 'arguments': '{}'},
                        'extra_content': {'google': {'thought_signature': 'x'}},
                    }
                ],
            },
            'not-a-mapping',
        ]
    )

    messages = _sanitized(request)['messages']

    assert messages[0]['content'] == [{'type': 'text', 'text': 'rules'}]
    assert messages[1]['tool_calls'] == [
        {'id': 'c1', 'type': 'function', 'function': {'name': 'search', 'arguments': '{}'}}
    ]
    assert messages[2] == 'not-a-mapping'


def test_a_developer_message_is_sent_as_a_system_message():
    # OpenAI's reasoning models renamed the role; open models know only `system`.
    original = [{'role': 'developer', 'content': 'rules'}, {'role': 'user', 'content': 'hi'}]

    messages = _sanitized(_request(messages=original))['messages']

    assert messages == [{'role': 'system', 'content': 'rules'}, {'role': 'user', 'content': 'hi'}]
    assert original[0]['role'] == 'developer'


def test_does_not_mutate_the_callers_messages():
    part = {'type': 'text', 'text': 'rules', 'prompt_cache_breakpoint': {'mode': 'explicit'}}
    original = [{'role': 'system', 'content': [part]}]
    request = _request(messages=original)

    _sanitized(request)

    assert 'prompt_cache_breakpoint' in part


def test_json_schema_mode_leaves_the_response_format():
    request = _sanitized(_request(response_format=copy.deepcopy(SCHEMA_FORMAT)))

    assert request['response_format'] == SCHEMA_FORMAT
    assert request['messages'] == [{'role': 'user', 'content': 'hi'}]


def test_prompt_mode_moves_the_schema_into_a_system_message():
    request = _sanitized(_request(response_format=copy.deepcopy(SCHEMA_FORMAT)), structured_output='prompt')

    assert 'response_format' not in request
    assert request['messages'][-1] == {'role': 'user', 'content': 'hi'}
    instruction = request['messages'][0]
    assert instruction['role'] == 'system'
    assert '"discard"' in instruction['content']
    assert 'JSON' in instruction['content']


def test_prompt_mode_keeps_an_existing_system_message_first():
    request = _request(
        messages=[{'role': 'system', 'content': 'You judge transcripts.'}, {'role': 'user', 'content': 'hi'}],
        response_format=copy.deepcopy(SCHEMA_FORMAT),
    )

    messages = _sanitized(request, structured_output='prompt')['messages']

    assert [message['role'] for message in messages] == ['system', 'system', 'user']
    assert messages[0]['content'] == 'You judge transcripts.'
    assert '"discard"' in messages[1]['content']


def test_prompt_mode_turns_json_object_into_an_instruction_too():
    request = _sanitized(_request(response_format={'type': 'json_object'}), structured_output='prompt')

    assert 'response_format' not in request
    assert 'JSON' in request['messages'][0]['content']


def test_prompt_mode_leaves_a_text_response_format_alone():
    request = _sanitized(_request(response_format={'type': 'text'}), structured_output='prompt')

    assert request['messages'] == [{'role': 'user', 'content': 'hi'}]
    assert 'response_format' not in request


# --- A request that carries images goes to the model that can read them ---

IMAGE_MESSAGE = {
    'role': 'user',
    'content': [
        {'type': 'text', 'text': 'What is on the screen?'},
        {'type': 'image_url', 'image_url': {'url': 'data:image/jpeg;base64,AAAA'}},
    ],
}


def _sanitized_with_vision(request, *, vision_model='glm-5-3-flash'):
    sanitize_private_request(request, provider='maple', structured_output='json_schema', vision_model=vision_model)
    return request


def test_a_request_with_images_goes_to_the_vision_model():
    request = _sanitized_with_vision(_request(messages=[{'role': 'system', 'content': 'Write notes.'}, IMAGE_MESSAGE]))

    assert request['model'] == 'glm-5-3-flash'
    assert request['messages'][1] == IMAGE_MESSAGE


def test_a_text_request_keeps_its_model_when_a_vision_model_is_known():
    request = _sanitized_with_vision(_request(messages=[{'role': 'user', 'content': [{'type': 'text', 'text': 'hi'}]}]))

    assert request['model'] == 'gpt-oss-120b'


def test_a_request_already_on_the_vision_model_is_left_there():
    request = _sanitized_with_vision(_request(model='glm-5-3-flash', messages=[IMAGE_MESSAGE]))

    assert request['model'] == 'glm-5-3-flash'


def test_images_stay_on_the_route_model_when_no_vision_model_is_given():
    request = _sanitized(_request(messages=[IMAGE_MESSAGE]))

    assert request['model'] == 'gpt-oss-120b'


def test_reasoning_effort_is_fitted_to_the_model_that_serves_the_request():
    # The level was meant for gpt-oss; the vision model that takes the request documents none.
    request = _sanitized_with_vision(_request(messages=[IMAGE_MESSAGE], reasoning_effort='high'))

    assert 'reasoning_effort' not in request


def test_an_image_in_a_tool_result_counts():
    tool_result = {'role': 'tool', 'tool_call_id': 'call_1', 'content': IMAGE_MESSAGE['content']}
    request = _sanitized_with_vision(_request(messages=[{'role': 'user', 'content': 'Look.'}, tool_result]))

    assert request['model'] == 'glm-5-3-flash'


# --- The gateway applies the allowlist to every request it builds for a private route ---


def _provider_request_on(provider: str, model: str, request: dict):
    from llm_gateway.gateway.config_loader import load_gateway_config
    from llm_gateway.gateway.executor import provider_request_for
    from llm_gateway.gateway.resolver import resolve_chat_completion_route
    from llm_gateway.gateway.schemas import ProviderRef

    resolved = resolve_chat_completion_route(load_gateway_config(prod_mode=True), request)
    return provider_request_for(resolved, ProviderRef(provider=provider, model=model))


def _structured_request():
    return {
        'model': 'omi:auto:conv-app-select',
        'messages': [
            {
                'role': 'system',
                'content': [{'type': 'text', 'text': 'Pick an app.', 'prompt_cache_breakpoint': {'mode': 'explicit'}}],
            },
            {'role': 'user', 'content': 'We talked about coffee.'},
        ],
        'response_format': copy.deepcopy(SCHEMA_FORMAT),
        'max_completion_tokens': 800,
        'prompt_cache_key': 'omi-conv-app-select',
        'user': 'uid-123',
    }


@pytest.mark.parametrize('provider,model', [('maple', 'gpt-oss-120b'), ('local', 'gpt-oss:20b')])
def test_gateway_builds_a_private_request_from_documented_fields_only(provider, model):
    provider_request = _provider_request_on(provider, model, _structured_request())

    assert provider_request['model'] == model
    assert provider_request['max_tokens'] == 800
    assert provider_request['response_format'] == SCHEMA_FORMAT
    assert provider_request['messages'][0]['content'] == [{'type': 'text', 'text': 'Pick an app.'}]
    wire_fields = {key for key in provider_request if not key.startswith('_')}
    assert wire_fields <= {'model', 'messages', 'stream', 'max_tokens', 'response_format', 'reasoning_effort'}


def test_gateway_leaves_an_openai_request_untouched_by_the_private_allowlist():
    provider_request = _provider_request_on('openai', 'gpt-5.4-mini', _structured_request())

    assert 'max_completion_tokens' in provider_request
    assert 'max_tokens' not in provider_request


def test_gateway_uses_the_configured_structured_output_mode():
    from tests.unit.private_llm_mode import LOCAL_ENV, private_llm_mode

    with private_llm_mode({**LOCAL_ENV, 'PRIVATE_LLM_STRUCTURED_OUTPUT': 'prompt'}):
        provider_request = _provider_request_on('local', 'gpt-oss:20b', _structured_request())

    assert 'response_format' not in provider_request
    assert [message['role'] for message in provider_request['messages']] == ['system', 'system', 'user']
    assert '"discard"' in provider_request['messages'][1]['content']


def test_gateway_sends_conversation_notes_with_screen_frames_to_the_vision_model():
    from tests.unit.private_llm_mode import MAPLE_ENV, private_llm_mode

    request = {
        'model': 'omi:auto:conv-structure',
        'messages': [{'role': 'system', 'content': 'Write the notes.'}, copy.deepcopy(IMAGE_MESSAGE)],
        'max_completion_tokens': 800,
    }
    with private_llm_mode(MAPLE_ENV):
        with_frames = _provider_request_on('maple', 'gpt-oss-120b', request)
        text_only = _provider_request_on(
            'maple', 'gpt-oss-120b', {**request, 'messages': [{'role': 'user', 'content': 'We talked about coffee.'}]}
        )

    assert with_frames['model'] == 'glm-5-3-flash'
    assert text_only['model'] == 'gpt-oss-120b'
