"""End-to-end: seller uploads → job → pipeline → draft → publish → buyer views."""

from __future__ import annotations

from conftest import H, drain, fake_specs, make_container, upload_images

from oneova3d.domain.models import JobStatus


async def create(client, keys, product="prod1", headers=None, idem=None):
    h = dict(headers or H["seller"])
    if idem:
        h["Idempotency-Key"] = idem
    return await client.post("/api/v1/3d/generate", headers=h,
                             json={"product_id": product, "media_type": "images", "media_paths": keys})


async def test_full_generation_publish_and_buyer_view(client, container):
    keys = await upload_images(container)
    r = await create(client, keys)
    assert r.status_code == 202, r.text
    job_id = r.json()["job"]["job_id"]
    assert r.headers["location"].endswith(job_id)

    outcomes = await drain(container)
    assert all(o.endswith(":ack") for o in outcomes), outcomes
    job = (await client.get(f"/api/v1/3d/jobs/{job_id}", headers=H["seller"])).json()
    assert job["status"] == "succeeded" and job["progress"] == 100
    assert job["cost_actual_usd"] > 0
    assert [c["stage"] for c in job["provider_calls"]][:2] == ["analyze", "analyze"]

    # Seller was notified through the existing notifications module contract.
    assert container.deps.notifier.sent[-1]["data"]["type"] == "three_d_ready"

    # Buyer can't see an unpublished model.
    assert (await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])).status_code == 404

    editor = await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])
    assert editor.status_code == 200
    rev = editor.headers["etag"]
    draft = editor.json()["draft"]
    assert draft["quality"]["passed"] is True
    assert {"glb", "usdz", "thumbnail"} <= set(draft["formats"])
    assert len(editor.json()["assets"]["lods"]) == 4

    pub = await client.post("/api/v1/3d/models/prod1/publish", headers={**H["seller"], "If-Match": rev})
    assert pub.status_code == 200, pub.text

    buyer = await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])
    assert buyer.status_code == 200
    body = buyer.json()
    assert body["status"] == "published"
    assert body["lods"][0]["url"].startswith("https://cdn.local/three_d/assets/prod1/")
    assert body["usdz"] and body["poster"]
    assert container.deps.audit.entries[-1]["action"] == "model.publish"


async def test_existing_model_is_reused_not_regenerated(client, container):
    keys = await upload_images(container)
    await create(client, keys)
    await drain(container)
    calls_before = container.deps.router.health("fake-3d").successes
    again = await create(client, keys)
    assert again.status_code == 200
    assert again.json()["decision"] == "reuse_existing"
    assert container.deps.router.health("fake-3d").successes == calls_before
    assert await container.deps.usage.used("seller1", container.deps.period()) == 1


async def test_identical_media_on_another_product_is_cloned(client, container):
    keys = await upload_images(container, "prod1")
    await create(client, keys)
    await drain(container)
    keys2 = await upload_images(container, "prod2")  # same bytes, other product, same seller
    r = await create(client, keys2, product="prod2")
    assert r.json()["decision"] == "clone_from"
    editor = await client.get("/api/v1/3d/models/prod2/editor", headers=H["seller"])
    assert editor.status_code == 200
    assert await container.deps.usage.used("seller1", container.deps.period()) == 1


async def test_running_job_is_joined_and_idempotency_replays(client, container):
    keys = await upload_images(container)
    r1 = await create(client, keys, idem="abcdefgh1")
    r2 = await create(client, keys, idem="abcdefgh1")
    r3 = await create(client, keys)
    assert r1.json()["job"]["job_id"] == r2.json()["job"]["job_id"] == r3.json()["job"]["job_id"]
    assert r3.json()["decision"] == "join_active_job"


async def test_quota_exhausted_returns_402(client, container):
    container.deps.entitlements.monthly = 0
    keys = await upload_images(container)
    r = await create(client, keys)
    assert r.status_code == 402
    assert r.json()["error"]["code"] == "entitlement_required"


async def test_daily_budget_kill_switch(client, container):
    await container.deps.usage.add_spend(container.deps.day(), container.settings.daily_budget_usd)
    r = await create(client, await upload_images(container))
    assert r.status_code == 503 and r.json()["error"]["code"] == "budget_exhausted"


async def test_rbac_and_upload_path_validation(client, container):
    keys = await upload_images(container)
    assert (await create(client, keys, headers=H["buyer"])).status_code == 403
    assert (await create(client, keys, product="prodX")).status_code == 403  # not their product
    assert (await client.post("/api/v1/3d/generate", json={})).status_code in (401, 422)
    other = await upload_images(container, "prodX", "seller2")
    r = await create(client, other)  # someone else's uploads
    assert r.status_code == 422
    traversal = [k.replace("/prod1/", "/prod1/../prodX/") for k in keys]
    assert (await create(client, traversal)).status_code == 422
    assert (await create(client, keys[:3])).status_code == 422  # too few photos


async def test_other_seller_cannot_read_job(client, container):
    r = await create(client, await upload_images(container))
    job_id = r.json()["job"]["job_id"]
    assert (await client.get(f"/api/v1/3d/jobs/{job_id}", headers=H["seller2"])).status_code == 404
    assert (await client.get(f"/api/v1/3d/jobs/{job_id}", headers=H["admin"])).status_code == 200


async def test_moderation_rejection_fails_job_and_refunds_quota(client):
    c = make_container(specs=fake_specs(**{"fake-vision": {"unsafe": True}}))
    import httpx

    from oneova3d.main import create_app

    app = create_app(c.settings, c)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://t") as cl:
        r = await create(cl, await upload_images(c))
        job_id = r.json()["job"]["job_id"]
        await drain(c)
        job = await c.deps.jobs.get(job_id)
    assert job.status == JobStatus.FAILED and job.error.code == "unsafe_content"
    assert await c.deps.usage.used("seller1", c.deps.period()) == 0
    assert c.deps.notifier.sent[-1]["data"]["type"] == "three_d_failed"
    model = await c.deps.models.get("prod1")
    assert model.active_job_id is None


async def test_transient_generator_failure_is_retried(client):
    c = make_container(specs=fake_specs(**{"fake-3d": {"fail_times": 2}}))
    import httpx

    from oneova3d.main import create_app

    app = create_app(c.settings, c)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://t") as cl:
        r = await create(cl, await upload_images(c))
    outcomes = await drain(c)
    assert "generate:retry" in outcomes
    job = await c.deps.jobs.get(r.json()["job"]["job_id"])
    assert job.status == JobStatus.SUCCEEDED
    assert job.attempts["generate"] == 3  # two injected failures, then success


async def test_malware_upload_is_blocked(client, container):
    keys = await upload_images(container)
    data = await container.deps.storage.get(keys[0])
    await container.deps.storage.put(keys[0], data + b"EICAR-STANDARD-ANTIVIRUS-TEST-FILE", "image/jpeg")
    r = await create(client, keys)
    await drain(container)
    job = await container.deps.jobs.get(r.json()["job"]["job_id"])
    assert job.status == JobStatus.FAILED and job.error.code == "unsafe_content"
    assert await container.deps.storage.stat(keys[0]) is None
    assert any(e["action"] == "malware_detected" for e in container.deps.audit.entries)


async def test_cancel_refunds(client, container):
    r = await create(client, await upload_images(container))
    job_id = r.json()["job"]["job_id"]
    c = await client.delete(f"/api/v1/3d/jobs/{job_id}", headers=H["seller"])
    assert c.json()["status"] == "cancelled"
    assert await container.deps.usage.used("seller1", container.deps.period()) == 0
    await drain(container)
    assert (await container.deps.jobs.get(job_id)).status == JobStatus.CANCELLED


async def test_rate_limit(client, container):
    container.settings.rl_read_per_minute = 2
    for _ in range(2):
        assert (await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])).status_code == 404
    r = await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])
    assert r.status_code == 429 and int(r.headers["retry-after"]) >= 1


async def test_pubsub_push_endpoint(client, container):
    import base64
    import json

    r = await create(client, await upload_images(container))
    job_id = r.json()["job"]["job_id"]
    pool, msg = container.deps.queue.pop()
    data = base64.b64encode(json.dumps({"job_id": job_id, "stage": msg.stage}).encode()).decode()
    env = {"message": {"data": data, "attributes": {}}, "subscription": "s"}
    assert (await client.post(f"/internal/v1/tasks/{pool.value}", json=env)).status_code == 401
    assert (await client.post(f"/internal/v1/tasks/{pool.value}", json=env, headers=H["buyer"])).status_code == 403
    ok = await client.post(f"/internal/v1/tasks/{pool.value}", json=env, headers=H["worker"])
    assert ok.status_code == 204
    assert (await container.deps.jobs.get(job_id)).stage_index == 1
