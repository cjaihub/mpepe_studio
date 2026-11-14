"""Role-based access control for the 3D service.

Buyers  – read published models.
Sellers – everything on products they own (ownership comes from the marketplace product doc).
Admins  – everything, plus quality-gate override and provider management.
"""

from __future__ import annotations

from ..domain.errors import NotFound, PermissionDenied
from ..domain.models import GenerationJob, Principal, ProductRef
from .deps import Deps


async def owned_product(deps: Deps, principal: Principal, product_id: str) -> ProductRef:
    product = await deps.catalog.get(product_id)
    if product is None:
        raise NotFound("Product not found")
    if principal.is_admin:
        return product
    # On Oneova any signed-in account can run a shop: ownership of the product is what counts.
    if not product.seller_id or product.seller_id != principal.uid:
        raise PermissionDenied("You can only manage 3D models for your own products")
    return product


def can_view_job(principal: Principal, job: GenerationJob) -> None:
    if principal.is_admin or job.seller_id == principal.uid:
        return
    raise NotFound("Job not found")  # don't reveal other sellers' jobs exist


def require_admin(principal: Principal) -> None:
    if not principal.is_admin:
        raise PermissionDenied("Admin only")
