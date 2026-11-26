"""Live scan use cases: scanStart, scanSubmit, scanStatus (contract §3).

The app films the item, uploads keyframes + scan.json to the seller-only folder
`shops/{uid}/products/{pid}/scans/{scanId}/`, then submits. Validation of the frames
themselves runs in the `scan_ingest` stage, so submit stays fast.
"""

from __future__ import annotations

import posixpath
from typing import Any

from ..domain.errors import Conflict, InvalidInput, NotFound
from ..domain.models import PartKind, Principal, ScanSession, ScanStatus
from ..domain.scan import FRAME_NAME, check_part_capacity, part_id_for
from .access import owned_product
from .deps import Deps
from .generation import GenerationService, JobTicket


class ScanService:
    def __init__(self, deps: Deps, generation: GenerationService):
        self.deps = deps
        self.generation = generation

    async def start(self, principal: Principal, product_id: str, part_kind: PartKind,
                    part_label: str = "") -> dict[str, Any]:
        d, s = self.deps, self.deps.settings
        product = await owned_product(d, principal, product_id)
        existing = [p["id"] for p in product.scan_parts if isinstance(p.get("id"), str)]
        label = part_label.strip()[:40]
        part_id = part_id_for(part_kind, label, existing)
        check_part_capacity(part_id, existing)
        scan = ScanSession(seller_id=product.seller_id, product_id=product_id, part_id=part_id,
                           part_kind=part_kind, part_label=label, storage_prefix="")
        scan.storage_prefix = f"{s.media_prefix(product.seller_id, product_id)}scans/{scan.scan_id}/"
        await d.live_scans.save(scan, None)
        await d.audit.record(principal.uid, "scan.start", product_id,
                             details={"scan_id": scan.scan_id, "part_id": part_id})
        return {"scanId": scan.scan_id, "partId": part_id, "uploadPrefix": scan.storage_prefix,
                "maxFrames": s.scan_max_frames, "minFrames": s.scan_min_frames}

    async def _owned_scan(self, principal: Principal, scan_id: str) -> ScanSession:
        scan = await self.deps.live_scans.get(scan_id)
        if scan is None or (scan.seller_id != principal.uid and not principal.is_admin):
            raise NotFound("Scan not found")  # never reveal other sellers' scans
        return scan

    async def submit(self, principal: Principal, scan_id: str, *, idempotency_key: str | None = None) -> JobTicket:
        d, s = self.deps, self.deps.settings
        scan = await self._owned_scan(principal, scan_id)
        if scan.job_id:  # already submitted: same answer again (double tap, retried callable)
            job = await d.jobs.get(scan.job_id)
            if job is not None:
                from .cost_engine import CostDecision

                return JobTicket(decision=CostDecision(action="join_active_job", reason="Scan already submitted",
                                                       job_id=job.job_id), job=job)
        product = await owned_product(d, principal, scan.product_id)
        if await d.storage.stat(scan.manifest_key) is None:
            raise InvalidInput("The scan isn't uploaded yet. Keep the app open until it finishes.")
        frames = [b for b in await d.storage.list(scan.storage_prefix)
                  if FRAME_NAME.match(posixpath.basename(b.key))]
        if len(frames) < s.scan_min_frames:
            raise InvalidInput(f"Only {len(frames)} frames arrived (need {s.scan_min_frames}). "
                               "Keep the app open until the upload finishes.")
        if len(frames) > s.scan_max_frames:
            raise InvalidInput(f"Too many frames (max {s.scan_max_frames})")
        ticket = await self.generation.launch_scan(
            principal, product, part_id=scan.part_id, manifest_key=scan.manifest_key,
            scan_meta={"scan_id": scan.scan_id, "part_kind": scan.part_kind.value, "part_label": scan.part_label},
            frame_count=len(frames), idempotency_key=idempotency_key)
        if ticket.job is not None:
            rev = scan.revision
            scan.status, scan.job_id, scan.frame_count = ScanStatus.PROCESSING, ticket.job.job_id, len(frames)
            try:
                await d.live_scans.save(scan, rev)
            except Conflict:
                pass  # a parallel submit won; both point at the job that holds the part's lock
        return ticket

    async def status(self, principal: Principal, scan_id: str) -> dict[str, Any]:
        scan = await self._owned_scan(principal, scan_id)
        job = await self.deps.jobs.get(scan.job_id) if scan.job_id else None
        status = scan.status
        if job is not None and status == ScanStatus.PROCESSING:
            if job.status.value == "failed" or job.status.value == "cancelled":
                status = ScanStatus.FAILED
            elif job.status.value == "succeeded":
                status = ScanStatus.READY
        view = scan.model_dump(mode="json", exclude={"revision", "storage_prefix"})
        view["status"] = status.value
        view["upload_prefix"] = scan.storage_prefix
        view["job"] = None if job is None else {
            "job_id": job.job_id, "status": job.status.value, "progress": job.progress,
            "stage": job.current_stage.value if job.current_stage else None,
            "error": job.error.model_dump(mode="json") if job.error else None,
            "tips": job.artifacts.get("tips") or job.artifacts.get("scan_tips", []),
            "not_filmed_ratio": job.artifacts.get("not_filmed_ratio"),
        }
        return view
