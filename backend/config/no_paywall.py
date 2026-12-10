"""Self-hosted switch: nobody pays and nothing is metered.

On (the default for this fork) every account is treated as the top plan with no limits, and the
app is told to hide all subscription UI. Set ``OMI_NO_PAYWALL=false`` to restore Omi's plans,
quotas and paywalls.
"""

import os

ENV = 'OMI_NO_PAYWALL'


def no_paywall() -> bool:
    """True unless the deployment opted back into plans and quotas."""
    return os.getenv(ENV, 'true').strip().lower() != 'false'
