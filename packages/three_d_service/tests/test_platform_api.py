"""3D job retry/cancel/delete, PATCH replace/regenerate, /ai/*, admin and webhooks."""

from __future__ import annotations

import base64
import json
import time

import httpx
import pytest
from conftest import H, drain, fake_specs, jpeg, make_container, upload_images
from pydantic import SecretStr

from oneova3d.ai_router import ProviderSpec
from oneova3d.application.events import sign
from oneova3d.domain.models import JobStatus
from oneova3d.main import create_app


async def _client(c):
    app = create_app(c.settings, c)
    return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://t")


async def generate(cl, keys, product="prod1", headers=None):
    return await cl.post("/api/v1/3d/generate", headers=headers or H["seller"],
                         json={"product_id": product, "media_type": "images", "media_paths": keys})


# ── 3D jobs ──────────────────────────────────────────────────────────────────


async def test_retry_resumes_from_failed_stage_without_rerunning_earlier_stages():
    c = make_container(specs=fake_specs(**{"fake-3d": {"fail_times": 10}}))
    async with await _client(c) as cl:
        r = await generate(cl, await upload_images(c))
        job_id = r.json()["job"]["job_id"]
        await drain(c)
        job = await c.deps.jobs.get(job_id)
        assert job.status == JobStatus.FAILED and job.current_stage.value == "generate"
        assert await c.deps.usage.used("seller1", c.deps.period()) == 0  # refunded

        vision = c.deps.router.get("fake-vision")
        analyze_calls = len(vision.calls)
        c.deps.router.get("fake-3d")._failures_left = 0
        c.deps.router.health("fake-3d").state = "closed"
        c.deps.router.health("fake-3d").consecutive_failures = 0

        rr = await cl.post(f"/api/v1/3d/jobs/{job_id}/retry", headers=H["seller"])
        assert rr.status_code == 202, rr.text
        assert rr.json()["reason"] == "Resumed at generate"
        assert await c.deps.usage.used("seller1", c.deps.period()) == 1
        await drain(c)
        job = await c.deps.jobs.get(job_id)
        assert job.status == JobStatus.SUCCEEDED
        # analyze didn't run again; only the validate-stage AI review used the vision provider
        assert [x.payload.get("task") for x in vision.calls[analyze_calls:]] == [None]
        assert (await cl.post(f"/api/v1/3d/jobs/{job_id}/retry", headers=H["seller"])).status_code == 409


async def test_retry_refuses_jobs_that_need_new_photos():
    c = make_container(specs=fake_specs(**{"fake-vision": {"unsafe": True}}))
    async with await _client(c) as cl:
        r = await generate(cl, await upload_images(c))
        await drain(c)
        rr = await cl.post(f"/api/v1/3d/jobs/{r.json()['job']['job_id']}/retry", headers=H["seller"])
        assert rr.status_code == 409


async def test_delete_job_cancels(client, container):
    r = await generate(client, await upload_images(container))
    job_id = r.json()["job"]["job_id"]
    d = await client.delete(f"/api/v1/3d/jobs/{job_id}", headers=H["seller"])
    assert d.json()["status"] == "cancelled"


async def _ready(client, container):
    await generate(client, await upload_images(container))
    await drain(container)


async def test_patch_model_regenerate_replace_and_validation(client, container):
    await _ready(client, container)
    r = await client.patch("/api/v1/3d/models/prod1", headers=H["seller"], json={"action": "regenerate"})
    assert r.status_code == 202, r.text
    await drain(container)

    new_keys = []
    for i in range(6):
        key = f"shops/seller1/products/prod1/n{i}.jpg"
        await container.deps.storage.put(key, jpeg(100 + i), "image/jpeg")
        new_keys.append(key)
    r = await client.patch("/api/v1/3d/models/prod1", headers=H["seller"],
                           json={"action": "replace", "media_type": "images", "media_paths": new_keys})
    assert r.status_code == 202 and r.json()["decision"] == "proceed"
    await drain(container)
    model = await container.deps.models.get("prod1")
    assert model.source_media_keys == new_keys

    bad = await client.patch("/api/v1/3d/models/prod1", headers=H["seller"],
                             json={"action": "regenerate", "camera": {"theta_deg": 1}})
    assert bad.status_code == 422
    assert (await client.patch("/api/v1/3d/models/prod1", headers=H["seller"], json={})).status_code == 422


async def test_delete_model_removes_everything(client, container):
    await _ready(client, container)
    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]
    await client.post("/api/v1/3d/models/prod1/publish", headers={**H["seller"], "If-Match": rev})
    assert (await client.delete("/api/v1/3d/models/prod1", headers=H["seller2"])).status_code == 403
    d = await client.delete("/api/v1/3d/models/prod1", headers=H["seller"])
    assert d.status_code == 204
    assert (await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])).status_code == 404
    assert await container.deps.storage.list("three_d/assets/prod1/") == []
    # product photos belong to the product and stay; the product no longer points at the model
    assert len(await container.deps.storage.list("shops/seller1/products/prod1/")) == 6
    assert "prod1" not in container.deps.catalog.models
    assert await container.deps.versions.list("prod1") == []
    assert (await client.delete("/api/v1/3d/models/prod1", headers=H["seller"])).status_code == 404


# ── /ai/* ────────────────────────────────────────────────────────────────────


async def test_ai_endpoints(client, container):
    keys = await upload_images(container, n=2)
    base = {"product_id": "prod1", "title": "wooden box"}
    r = await client.post("/api/v1/ai/analyze", headers=H["seller"], json={**base, "image_paths": keys})
    assert r.status_code == 200, r.text
    assert r.json()["result"]["category"] == "Home & Kitchen"

    r = await client.post("/api/v1/ai/description", headers=H["seller"], json={**base, "tone": "premium"})
    assert r.json()["result"]["title"]

    r = await client.post("/api/v1/ai/category", headers=H["seller"],
                          json={**base, "categories": ["Toys", "Home & Kitchen"]})
    assert r.json()["result"]["category"] == "Toys"

    r = await client.post("/api/v1/ai/tags", headers=H["seller"], json=base)
    tags = r.json()["result"]["tags"]
    assert tags == ["wooden box", "storage", "handmade", "gift"]

    r = await client.post("/api/v1/ai/moderate", headers=H["seller"], json=base)
    assert r.json()["result"]["safe"] is True

    # Buyers may translate listings, but not run seller tools.
    r = await client.post("/api/v1/ai/translate", headers=H["buyer"],
                          json={"title": "Wooden box", "description": "Solid", "target_languages": ["fr", "sw"]})
    assert r.status_code == 200, r.text
    assert set(r.json()["result"]["translations"]) == {"fr", "sw"}
    assert (await client.post("/api/v1/ai/description", headers=H["buyer"], json=base)).status_code == 403


async def test_ai_input_rules(client, container):
    other = await upload_images(container, "prodX", "seller2", n=1)
    r = await client.post("/api/v1/ai/analyze", headers=H["seller"], json={"image_paths": other})
    assert r.status_code == 422  # someone else's files
    r = await client.post("/api/v1/ai/analyze", headers=H["seller"], json={"title": "x"})
    assert r.status_code == 422  # analyze needs a photo
    r = await client.post("/api/v1/ai/translate", headers=H["seller"],
                          json={"title": "x", "target_languages": ["french"]})
    assert r.status_code == 422
    r = await client.post("/api/v1/ai/description", headers=H["seller"], json={"product_id": "prodX"})
    assert r.status_code == 403  # not their product


async def test_ai_bad_output_falls_back_then_fails():
    def specs(bad_both: bool):
        out = []
        for i, bad in enumerate([True, bad_both]):
            out.append(ProviderSpec.model_validate({
                "id": f"vision-{i}", "adapter": "fake", "quality": 0.9 - i * 0.1,
                "capabilities": ["description_generation", "product_understanding", "translation",
                                 "content_moderation"],
                "config": {"bad_output": bad}}))
        return out

    c = make_container(specs=specs(bad_both=False))
    async with await _client(c) as cl:
        r = await cl.post("/api/v1/ai/description", headers=H["seller"], json={"title": "box"})
        assert r.status_code == 200 and r.json()["provider"] == "vision-1"
    c = make_container(specs=specs(bad_both=True))
    async with await _client(c) as cl:
        r = await cl.post("/api/v1/ai/description", headers=H["seller"], json={"title": "box"})
        assert r.status_code == 502


# ── Admin ────────────────────────────────────────────────────────────────────


async def test_admin_jobs_and_health(client, container):
    await generate(client, await upload_images(container))
    assert (await client.get("/api/v1/admin/jobs", headers=H["seller"])).status_code == 403
    r = await client.get("/api/v1/admin/jobs?status=queued", headers=H["admin"])
    assert r.status_code == 200 and len(r.json()["jobs"]) == 1
    await drain(container)
    r = await client.get("/api/v1/admin/jobs?status=succeeded&kind=generate", headers=H["admin"])
    assert r.json()["jobs"][0]["status"] == "succeeded"
    h = await client.get("/api/v1/admin/system-health", headers=H["admin"])
    assert h.status_code == 200
    body = h.json()
    assert body["status"] == "ok" and body["queue_depth"] == {"light": 0, "heavy": 0}
    assert {p["id"] for p in body["providers"]} == {"fake-vision", "fake-3d", "fake-toolchain"}


# ── Webhooks ─────────────────────────────────────────────────────────────────


@pytest.fixture
def async_container():
    c = make_container(specs=fake_specs(**{"fake-3d": {"async_capabilities": ["image_to_3d"]}}))
    c.settings.ai_webhook_secret = SecretStr("s3cret")
    return c


def _signed(body: dict, secret: str = "s3cret", ts: int | None = None):
    raw = json.dumps(body).encode()
    t = str(ts or int(time.time()))
    return raw, {"X-Oneova-Timestamp": t, "X-Oneova-Signature": sign(secret, t, raw),
                 "Content-Type": "application/json"}


async def test_ai_callback_completes_parked_stage(async_container):
    c = async_container
    async with await _client(c) as cl:
        r = await generate(cl, await upload_images(c))
        job_id = r.json()["job"]["job_id"]
        outcomes = await drain(c)
        assert outcomes[-1] == "generate:ack"
        job = await c.deps.jobs.get(job_id)
        assert job.status == JobStatus.RUNNING and job.current_stage.value == "generate"

        task = c.deps.router.get("fake-3d").pending_tasks[0]
        payload = {"job_id": job_id, "stage": "generate", "capability": "image_to_3d", "task_id": task["task_id"],
                   "status": "succeeded", "outputs": {"glb": "model.glb"}, "gpu_seconds": 42}
        raw, headers = _signed(payload)
        bad = await cl.post("/api/v1/webhooks/ai", content=raw, headers={**headers, "X-Oneova-Signature": "sha256=0"})
        assert bad.status_code == 401
        old_raw, old_headers = _signed(payload, ts=int(time.time()) - 3600)
        assert (await cl.post("/api/v1/webhooks/ai", content=old_raw, headers=old_headers)).status_code == 401

        ok = await cl.post("/api/v1/webhooks/ai", content=raw, headers=headers)
        assert ok.status_code == 204 and ok.headers["x-outcome"] == "accepted"
        dup = await cl.post("/api/v1/webhooks/ai", content=raw, headers=headers)
        assert dup.headers["x-outcome"] == "ignored"
        await drain(c)
        job = await c.deps.jobs.get(job_id)
        assert job.status == JobStatus.SUCCEEDED
        assert job.attempts["generate"] == 1


async def test_ai_webhook_disabled_without_secret(client):
    raw, headers = _signed({"x": 1})
    assert (await client.post("/api/v1/webhooks/ai", content=raw, headers=headers)).status_code == 404


async def test_sweep_requeues_timed_out_callbacks(async_container):
    c = async_container
    async with await _client(c) as cl:
        await generate(cl, await upload_images(c))
        await drain(c)
        assert (await cl.post("/internal/v1/sweep", headers=H["seller"])).status_code == 403
        r = await cl.post("/internal/v1/sweep", headers=H["worker"])
        assert r.json() == {"requeued": 0}
        c.settings.callback_timeout_s = 0
        r = await cl.post("/internal/v1/sweep", headers=H["worker"])
        assert r.json() == {"requeued": 1}
        await drain(c)
        assert len(c.deps.router.get("fake-3d").pending_tasks) == 2  # resubmitted


def _storage_envelope(name: str, generation: str, size: int, event: str = "OBJECT_FINALIZE") -> dict:
    obj = {"name": name, "generation": generation, "size": str(size)}
    return {"message": {"data": base64.b64encode(json.dumps(obj).encode()).decode(),
                        "attributes": {"eventType": event, "objectId": name, "objectGeneration": generation}}}


async def test_storage_webhook_scans_uploads_and_pipeline_skips_rescan(client, container):
    keys = await upload_images(container)
    for k in keys:
        info = await container.deps.storage.stat(k)
        env = _storage_envelope(k, info.generation, info.size)
        assert (await client.post("/api/v1/webhooks/storage", json=env)).status_code == 401
        r = await client.post("/api/v1/webhooks/storage", json=env, headers=H["worker"])
        assert r.headers["x-outcome"] == "clean"

    scanned = []
    original = container.deps.scanner.scan

    async def spy(data):
        scanned.append(len(data))
        return await original(data)

    container.deps.scanner.scan = spy
    await generate(client, keys)
    await drain(container)
    assert scanned == []  # every upload was already scanned at this generation

    evil = "shops/seller1/products/prod1/evil.jpg"
    await container.deps.storage.put(evil, jpeg(9) + b"EICAR-STANDARD-ANTIVIRUS-TEST-FILE", "image/jpeg")
    info = await container.deps.storage.stat(evil)
    r = await client.post("/api/v1/webhooks/storage", json=_storage_envelope(evil, info.generation, info.size),
                          headers=H["worker"])
    assert r.headers["x-outcome"] == "rejected"
    assert await container.deps.storage.stat(evil) is None

    other = _storage_envelope("three_d/assets/prod1/x.glb", "1", 10)
    r = await client.post("/api/v1/webhooks/storage", json=other, headers=H["worker"])
    assert r.headers["x-outcome"] == "ignored"
