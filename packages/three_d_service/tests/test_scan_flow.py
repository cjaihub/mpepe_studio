"""Live scan end to end with the fake providers: REST routes → SCAN job stages → finalize writes
scanParts, model3dUrl (main), AI defects (confirmed: false) and the library hook."""

from __future__ import annotations

import json

import pytest
from conftest import H, drain, fake_specs, jpeg, make_container

from oneova3d.ai_router import ProviderContext, ProviderSpec, build_router
from oneova3d.domain.errors import EntitlementRequired
from oneova3d.domain.models import Entitlement, JobKind, JobStatus, PartKind, Principal, ProductRef, Role
from oneova3d.main import create_app
from oneova3d.ports import ScanFinalized, ScanLibrary


def scan_specs(**cfg) -> list[ProviderSpec]:
    extra = [
        ProviderSpec.model_validate({
            "id": "fake-scan-gpu", "adapter": "fake", "quality": 0.85,
            "capabilities": ["scan_masks", "scan_reconstruct", "scan_mesh", "project_points"],
            "cost": {"per_unit_usd": 0.0003, "unit": "gpu_second", "typical_units": 240},
            "config": cfg.get("gpu", {})}),
        ProviderSpec.model_validate({
            "id": "fake-defects", "adapter": "fake", "quality": 0.85, "capabilities": ["defect_detection"],
            "cost": {"per_unit_usd": 0.0004, "unit": "image", "typical_units": 12},
            "config": cfg.get("defects", {})}),
    ]
    return fake_specs() + extra


class RecordingLibrary(ScanLibrary):
    def __init__(self) -> None:
        self.events: list[ScanFinalized] = []

    async def on_scan_finalized(self, event: ScanFinalized) -> str | None:
        self.events.append(event)
        return "lib_" + "a" * 24


@pytest.fixture
def sc():
    c = make_container(specs=scan_specs())
    c.deps.library = RecordingLibrary()
    return c


@pytest.fixture
async def api(sc):
    import httpx

    app = create_app(sc.settings, sc)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as cl:
        yield cl


FRAME = jpeg(7, 256)


async def upload_scan(c, start: dict, n: int = 64, manifest: bool = True, **over) -> None:
    prefix = start["uploadPrefix"]
    frames = []
    for i in range(n):
        await c.deps.storage.put(f"{prefix}f_{i:04d}.jpg", FRAME, "image/jpeg")
        frames.append({"file": f"f_{i:04d}.jpg", "t": i * 0.9, "sharpness": 120.0, "exposure": 0.5,
                       "intrinsics": None, "pose": None})
    raw = {"version": 1, "scanId": start["scanId"], "productId": over.pop("productId", "prod1"),
           "partId": start["partId"], "partKind": "exterior", "mode": "object",
           "device": {"model": "Pixel 9", "os": "android 15", "hasDepth": False}, "durationS": 58.0,
           "frames": frames, "coverage": {"azimuthBins": 24, "filled": 23}}
    raw.update(over)
    if manifest:
        await c.deps.storage.put(f"{prefix}scan.json", json.dumps(raw).encode(), "application/json")


async def start(api, part_kind="exterior", label="", product="prod1", who="seller"):
    r = await api.post("/api/v1/3d/scans", headers=H[who],
                       json={"product_id": product, "part_kind": part_kind, "part_label": label})
    return r


async def test_scan_start_contract(api):
    r = await start(api)
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["partId"] == "main" and body["maxFrames"] == 300 and body["minFrames"] == 60
    assert body["scanId"].startswith("s_")
    assert body["uploadPrefix"] == f"shops/seller1/products/prod1/scans/{body['scanId']}/"
    assert (await start(api, product="prodX")).status_code == 403  # someone else's product
    r = await api.post("/api/v1/3d/scans", headers=H["seller"],
                       json={"product_id": "prod1", "part_kind": "garage"})
    assert r.status_code == 422


async def test_full_scan_publishes_main_part_with_defect_pins(api, sc):
    s = (await start(api)).json()
    await upload_scan(sc, s)
    r = await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])
    assert r.status_code == 202, r.text
    job = r.json()["job"]
    assert job["kind"] == "scan" and job["part_id"] == "main" and job["quota_consumed"] is True
    assert job["cost_estimate_usd"] > 0

    outcomes = await drain(sc)
    assert all(o.endswith(":ack") for o in outcomes), outcomes
    stored = await sc.deps.jobs.get(job["job_id"])
    assert stored.status == JobStatus.SUCCEEDED, stored.error
    assert [o.split(":")[0] for o in outcomes][:8] == [
        "scan_ingest", "scan_masks", "scan_poses", "scan_splat", "scan_mesh", "scan_texture",
        "scan_defects", "scan_fill"]
    assert stored.artifacts["not_filmed_ratio"] == pytest.approx(0.08)
    assert stored.artifacts.get("gap_filled") is True  # 8 % unseen ≥ 5 % threshold

    cat = sc.deps.catalog
    product = cat.products["prod1"]
    [part] = product.scan_parts
    assert part["id"] == "main" and part["kind"] == "exterior" and part["label"] == "Outside"
    assert part["glbUrl"] == cat.models["prod1"]["model3dUrl"]  # main mirrors model3dUrl
    assert part["usdzUrl"] == cat.models["prod1"]["model3dIosUrl"]
    assert part["splatUrl"].endswith(".spz?alt=media") and part["notFilmedRatio"] == 0.08
    assert part["libraryAssetId"] == "lib_" + "a" * 24
    assert cat.scan_fields["prod1"]["modelSource"] == "scan"
    [defect] = cat.scan_fields["prod1"]["defects"]
    assert defect["source"] == "ai" and defect["confirmed"] is False and defect["partId"] == "main"
    assert defect["kind"] == "scratch" and defect["id"].startswith("d_") and len(defect["id"]) == 14
    assert defect["photoUrl"].startswith("https://") and defect["photoUrl"].split("?")[0].endswith(".webp")
    x, y, z = (float(v) for v in defect["position"].split())
    assert z == pytest.approx(0.05) and abs(x) <= 0.15 and abs(y) <= 0.1  # on the box's front face
    assert defect["normal"] == "0 0 1"

    model = await sc.deps.models.get("prod1")
    assert model.published_version_id == stored.result_version_id
    version = await sc.deps.versions.get("prod1", model.published_version_id)
    assert version.source.value == "scan" and version.analysis["scan"]["scan_id"] == s["scanId"]
    assert any(a.kind.value == "splat" for a in version.base_assets)

    [event] = sc.deps.library.events
    assert event.part_id == "main" and event.quality_passed and len(event.keyframe_keys) == 4

    status = (await api.get(f"/api/v1/3d/scans/{s['scanId']}", headers=H["seller"])).json()
    assert status["status"] == "ready" and status["frame_count"] == 64 and status["job"]["progress"] == 100
    assert (await api.get(f"/api/v1/3d/scans/{s['scanId']}", headers=H["seller2"])).status_code == 404
    assert sc.deps.notifier.sent[-1]["data"]["type"] == "three_d_scan_ready"


async def test_interior_part_gets_its_own_model_doc(api, sc):
    s = (await start(api)).json()
    await upload_scan(sc, s)
    await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])
    await drain(sc)
    main_url = sc.deps.catalog.models["prod1"]["model3dUrl"]

    s2 = (await start(api, part_kind="interior")).json()
    assert s2["partId"] == "interior"
    await upload_scan(sc, s2)
    r = await api.post(f"/api/v1/3d/scans/{s2['scanId']}/submit", headers=H["seller"])
    assert r.status_code == 202 and r.json()["job"]["part_id"] == "interior"
    await drain(sc)
    assert "prod1--interior" in sc.deps.models.items
    parts = sc.deps.catalog.products["prod1"].scan_parts
    assert [p["id"] for p in parts] == ["main", "interior"] and parts[1]["label"] == "Inside"
    assert sc.deps.catalog.models["prod1"]["model3dUrl"] == main_url  # main untouched
    defects = sc.deps.catalog.scan_fields["prod1"]["defects"]
    assert sorted(d["partId"] for d in defects) == ["interior", "main"]


async def test_new_items_skip_ai_defects(api, sc):
    sc.deps.catalog.products["prod1"] = ProductRef(product_id="prod1", seller_id="seller1", revision="r1",
                                                   condition_grade="new")
    s = (await start(api)).json()
    await upload_scan(sc, s)
    await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])
    await drain(sc)
    assert sc.deps.catalog.scan_fields["prod1"]["defects"] == []


async def test_submit_checks_upload_and_is_idempotent(api, sc):
    s = (await start(api)).json()
    url = f"/api/v1/3d/scans/{s['scanId']}/submit"
    await upload_scan(sc, s, manifest=False)
    r = await api.post(url, headers=H["seller"])
    assert r.status_code == 422 and "uploaded" in r.json()["error"]["message"]

    s2 = (await start(api)).json()
    await upload_scan(sc, s2, n=30)
    r = await api.post(f"/api/v1/3d/scans/{s2['scanId']}/submit", headers=H["seller"])
    assert r.status_code == 422 and "30 frames" in r.json()["error"]["message"]

    await upload_scan(sc, s)
    first = await api.post(url, headers=H["seller"])
    again = await api.post(url, headers=H["seller"])
    assert first.status_code == again.status_code == 202
    assert first.json()["job"]["job_id"] == again.json()["job"]["job_id"]
    assert (await api.post(url, headers=H["seller2"])).status_code == 404
    # A second scan of the same part while the first one runs is refused.
    s3 = (await start(api)).json()
    await upload_scan(sc, s3)
    assert (await api.post(f"/api/v1/3d/scans/{s3['scanId']}/submit", headers=H["seller"])).status_code == 409


async def test_bad_manifest_fails_in_ingest_and_refunds_quota(api, sc):
    s = (await start(api)).json()
    await upload_scan(sc, s, productId="prod2")  # scan.json for another product
    job = (await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])).json()["job"]
    await drain(sc)
    stored = await sc.deps.jobs.get(job["job_id"])
    assert stored.status == JobStatus.FAILED and stored.error.code == "invalid_input"
    assert await sc.deps.usage.used("seller1", sc.deps.period()) == 0
    status = (await api.get(f"/api/v1/3d/scans/{s['scanId']}", headers=H["seller"])).json()
    assert status["status"] == "failed"


async def test_budget_kill_switch_stops_gpu_stages_and_resumes(api, sc):
    s = (await start(api)).json()
    await upload_scan(sc, s)
    job = (await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])).json()["job"]
    item = sc.deps.queue.pop()
    assert await sc.runner.handle(item[1]) == "ack"  # scan_ingest (light, no GPU)
    await sc.deps.usage.add_spend(sc.deps.day(), sc.settings.daily_budget_usd)  # budget used up
    await drain(sc)
    stored = await sc.deps.jobs.get(job["job_id"])
    assert stored.status == JobStatus.FAILED and stored.error.code == "budget_exhausted"
    assert stored.current_stage.value == "scan_masks"
    assert not any(c.capability.startswith("scan_") for c in stored.provider_calls)
    assert await sc.deps.usage.used("seller1", sc.deps.period()) == 0  # quota refunded

    # Next day (budget reset) the seller retries and it resumes at scan_masks, not from scratch.
    sc.deps.usage.daily.clear()
    r = await api.post(f"/api/v1/3d/jobs/{job['job_id']}/retry", headers=H["seller"])
    assert r.status_code == 202, r.text
    outcomes = await drain(sc)
    assert outcomes[0].startswith("scan_masks")
    assert (await sc.deps.jobs.get(job["job_id"])).status == JobStatus.SUCCEEDED


async def test_scan_estimate_and_per_scan_ceiling(sc):
    est = sc.generation.cost.estimate(JobKind.SCAN, 120)
    gpu = 0.0003 * 240
    assert est == pytest.approx(0.0004 * 12 + gpu * 6 + 0.0004 * 12 + gpu + 0.0005 * 2 + 0.0007 * 60 + 0.0004 * 8,
                                rel=0.05)
    assert est > sc.generation.cost.estimate(JobKind.GENERATE, 8)


async def test_scan_over_ceiling_needs_bigger_plan():
    c = make_container(specs=scan_specs(gpu={}))
    c.deps.router = build_router(
        [s.model_copy(update={"cost": s.cost.model_copy(update={"typical_units": 100_000})})
         if s.id == "fake-scan-gpu" else s for s in scan_specs()],
        ProviderContext(storage=c.deps.storage))
    c.__post_init__()
    c.deps.entitlements.overrides["seller1"] = Entitlement(seller_id="seller1", monthly_generations=5,
                                                           max_cost_per_job_usd=0.75, max_cost_per_scan_usd=2.0)
    s = await c.scans.start(_seller(), "prod1", PartKind.EXTERIOR)
    await upload_scan(c, s)
    with pytest.raises(EntitlementRequired):
        await c.scans.submit(_seller(), s["scanId"])


def _seller():
    return Principal(uid="seller1", roles=frozenset({Role.SELLER}))


async def test_sixth_detail_limit(api, sc):
    sc.deps.catalog.products["prod1"] = ProductRef(
        product_id="prod1", seller_id="seller1", revision="r1",
        scan_parts=[{"id": i} for i in ("main", "interior", "detail_1", "detail_2", "detail_3", "detail_4")])
    r = await start(api, part_kind="detail", label="Engine")
    assert r.status_code == 422
    assert (await start(api, part_kind="interior")).status_code == 201  # re-scan of an existing part


async def test_async_gpu_stages_resume_from_callbacks(api):
    """Production runs long scan stages asynchronously: the model server answers 202, the stage
    parks, and the signed webhook brings back files plus inline results (not_filmed_ratio)."""
    from oneova3d.application.events import AiCallback
    from oneova3d.domain.glb import make_box_glb

    c = make_container(specs=scan_specs(gpu={"async_capabilities": ["scan_mesh"]}))
    import httpx

    app = create_app(c.settings, c)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as cl:
        s = (await start(cl)).json()
        await upload_scan(c, s)
        job_id = (await cl.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])).json()["job"]["job_id"]
    gpu = c.deps.router.get("fake-scan-gpu")
    for expected_stage, ratio in (("scan_mesh", None), ("scan_texture", 0.02)):
        await drain(c)
        task = gpu.pending_tasks.pop()
        assert task["stage"] == expected_stage
        name = "mesh.glb" if expected_stage == "scan_mesh" else "textured.glb"
        await c.deps.storage.put(f"{task['output_prefix']}/{name}", make_box_glb((0.3, 0.2, 0.1)), "model/gltf-binary")
        outcome = await c.events.ai_completed(AiCallback(
            job_id=job_id, stage=expected_stage, capability="scan_mesh", task_id=task["task_id"], status="succeeded",
            outputs={"glb": name}, gpu_seconds=120, result={"not_filmed_ratio": ratio} if ratio is not None else {}))
        assert outcome != "ignored"
    await drain(c)
    job = await c.deps.jobs.get(job_id)
    assert job.status == JobStatus.SUCCEEDED, job.error
    assert job.artifacts["not_filmed_ratio"] == 0.02 and "scan_fill" in [st.value for st in job.skipped_stages]
    assert c.deps.catalog.products["prod1"].scan_parts[0]["notFilmedRatio"] == 0.02


async def test_delete_model_removes_scan_parts_and_ai_pins(api, sc):
    for kind in ("exterior", "interior"):
        s = (await start(api, part_kind=kind)).json()
        await upload_scan(sc, s)
        await api.post(f"/api/v1/3d/scans/{s['scanId']}/submit", headers=H["seller"])
        await drain(sc)
    sc.deps.catalog.scan_fields["prod1"]["defects"].append({"id": "d_mine", "source": "seller", "confirmed": True})
    assert (await api.delete("/api/v1/3d/models/prod1", headers=H["seller"])).status_code == 204
    assert sc.deps.catalog.products["prod1"].scan_parts == []
    assert [d["id"] for d in sc.deps.catalog.scan_fields["prod1"]["defects"]] == ["d_mine"]
    assert "prod1" not in sc.deps.catalog.models and "prod1--interior" not in sc.deps.models.items
