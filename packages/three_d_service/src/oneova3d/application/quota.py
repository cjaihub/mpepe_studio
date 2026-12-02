"""Monthly generation quota refunds — exactly once per job."""

from __future__ import annotations

from ..domain.models import GenerationJob
from .deps import Deps


def take_refund(job: GenerationJob) -> str | None:
    """Mark the job's quota as returned (before saving) and return the period to refund, if any."""
    if not job.quota_consumed:
        return None
    job.quota_consumed = False
    return job.quota_period or job.created_at.strftime("%Y%m")


async def apply_refund(deps: Deps, job: GenerationJob, period: str | None) -> None:
    """Call after the job save succeeded, so a failed save never refunds twice."""
    if period:
        await deps.usage.refund(job.seller_id, period)
