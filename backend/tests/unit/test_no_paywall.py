"""The fork sells nothing: with the switch on, every account is unmetered and sees no plan UI."""

import pytest

from config.no_paywall import no_paywall
from config.plan_catalog import allocation_limit
from config.plan_catalog_generated import PlanType
from database import users as users_db
from database.app_review_config import should_hide_subscription_ui
from models.users import PlanLimits, Subscription, SubscriptionStatus
from utils.subscription import get_plan_limits


@pytest.fixture
def switch_on(monkeypatch):
    monkeypatch.setenv('OMI_NO_PAYWALL', 'true')


def test_on_by_default(monkeypatch):
    monkeypatch.delenv('OMI_NO_PAYWALL', raising=False)
    assert no_paywall() is True


def test_explicit_false_restores_plans(monkeypatch):
    monkeypatch.setenv('OMI_NO_PAYWALL', 'false')
    assert no_paywall() is False
    assert get_plan_limits(PlanType.basic).chat_questions_per_month is not None


@pytest.mark.parametrize('plan', list(PlanType))
def test_every_plan_is_unlimited(switch_on, plan):
    limits = get_plan_limits(plan)
    assert limits == PlanLimits()
    assert allocation_limit(plan, 'transcription') is None


def test_subscription_ui_is_hidden(switch_on):
    assert should_hide_subscription_ui('uid-1', 'ios', '1.0.0') is True


def test_a_free_account_reads_as_the_top_plan(switch_on, monkeypatch):
    free = Subscription(
        plan=PlanType.basic,
        status=SubscriptionStatus.inactive,
        limits=PlanLimits(transcription_seconds=60, chat_questions_per_month=3),
        cancel_at_period_end=True,
    )
    monkeypatch.setattr(users_db, '_get_user_subscription', lambda uid, **_: free)
    monkeypatch.setattr(users_db, 'get_existing_user_subscription', lambda uid, **_: free)

    for subscription in (
        users_db.get_user_subscription('uid-1'),
        users_db.get_user_valid_subscription('uid-1', provision=False),
    ):
        assert subscription.plan == PlanType.unlimited_v2
        assert subscription.status == SubscriptionStatus.active
        assert subscription.limits == PlanLimits()
        assert subscription.cancel_at_period_end is False
