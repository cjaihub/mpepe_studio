"""How the service plugs into Oneova 3D Shops (products/{id}, shops/{uid}/products/{pid}/, callables)."""

from __future__ import annotations

import pytest
from conftest import H, drain, upload_images

from oneova3d.domain.errors import Unauthenticated
from oneova3d.infrastructure.firestore import storage_path_from_url
from oneova3d.infrastructure.gcp import principal_from_gateway_headers


async def test_generate_uses_product_photos_by_default_and_publish_sets_model3d_url(client, container):
    keys = await upload_images(container)
    product = container.deps.catalog.products["prod1"]
    container.deps.catalog.products["prod1"] = product.model_copy(update={"image_keys": keys})

    r = await client.post("/api/v1/3d/generate", headers=H["seller"], json={"product_id": "prod1"})
    assert r.status_code == 202, r.text
    assert r.json()["job"]["input"]["media_keys"] == keys
    await drain(container)

    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]
    pub = await client.post("/api/v1/3d/models/prod1/publish", headers={**H["seller"], "If-Match": rev})
    assert pub.status_code == 200
    written = container.deps.catalog.models["prod1"]
    assert written["model3dUrl"].startswith("https://storage.local/public/three_d/assets/prod1/")
    assert written["model3dUrl"].endswith(".glb?alt=media")
    assert written["model3dIosUrl"].endswith(".usdz?alt=media")
    assert written["model3dVersionId"] == pub.json()["version_id"]
    assert written["model3dSource"] == "oneova_ai"

    note = container.deps.notifier.sent[0]
    assert note["data"]["deepLink"] == "/shops/product/model?id=prod1"


async def test_delete_keeps_a_sellers_own_glb(client, container):
    await upload_images(container)
    keys = [b.key for b in await container.deps.storage.list("shops/seller1/products/prod1/")]
    await client.post("/api/v1/3d/generate", headers=H["seller"],
                      json={"product_id": "prod1", "media_paths": keys})
    await drain(container)
    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]
    await client.post("/api/v1/3d/models/prod1/publish", headers={**H["seller"], "If-Match": rev})
    # seller later uploads their own GLB in the product editor
    container.deps.catalog.models["prod1"]["model3dUrl"] = "https://firebasestorage.googleapis.com/own.glb"
    assert (await client.delete("/api/v1/3d/models/prod1", headers=H["seller"])).status_code == 204
    assert container.deps.catalog.models["prod1"]["model3dUrl"].endswith("own.glb")


async def test_any_signed_in_owner_can_use_it_without_a_seller_role(client, container):
    container.deps.catalog.products["prodB"] = container.deps.catalog.products["prod1"].model_copy(
        update={"product_id": "prodB", "seller_id": "buyer1"})
    keys = await upload_images(container, "prodB", "buyer1")
    r = await client.post("/api/v1/3d/generate", headers=H["buyer"],
                          json={"product_id": "prodB", "media_paths": keys})
    assert r.status_code == 202, r.text


async def test_storage_webhook_ignores_seller_glb_uploads(client, container):
    import base64
    import json

    key = "shops/seller1/products/prod1/model.glb"
    from oneova3d.domain.glb import make_box_glb

    info = await container.deps.storage.put(key, make_box_glb(), "model/gltf-binary")
    obj = {"name": key, "generation": info.generation, "size": str(info.size)}
    env = {"message": {"data": base64.b64encode(json.dumps(obj).encode()).decode(),
                       "attributes": {"eventType": "OBJECT_FINALIZE"}}}
    r = await client.post("/api/v1/webhooks/storage", json=env, headers=H["worker"])
    assert r.headers["x-outcome"] == "ignored"
    assert await container.deps.storage.stat(key) is not None


async def test_texture_from_storage(client, container):
    from io import BytesIO

    from PIL import Image

    keys = await upload_images(container)
    await client.post("/api/v1/3d/generate", headers=H["seller"], json={"product_id": "prod1", "media_paths": keys})
    await drain(container)
    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]
    buf = BytesIO()
    Image.new("RGB", (128, 128), (200, 30, 30)).save(buf, format="PNG")
    path = "shops/seller1/products/prod1/tex_red.png"
    await container.deps.storage.put(path, buf.getvalue(), "image/png")
    r = await client.post("/api/v1/3d/models/prod1/textures/from-storage", headers={**H["seller"], "If-Match": rev},
                          json={"storage_path": path, "material_index": 0})
    assert r.status_code == 200, r.text
    other = await client.post("/api/v1/3d/models/prod1/textures/from-storage",
                              headers={**H["seller"], "If-Match": r.headers["etag"]},
                              json={"storage_path": "shops/seller2/products/prodX/x.png"})
    assert other.status_code == 422


def test_gateway_headers_make_every_account_a_potential_seller():
    p = principal_from_gateway_headers({"x-oneova-uid": "abc_123", "x-oneova-roles": "admin"})
    assert p.uid == "abc_123" and p.is_admin and p.has("seller")
    with pytest.raises(Unauthenticated):
        principal_from_gateway_headers({"x-oneova-uid": "bad uid!"})


def test_storage_path_from_firebase_download_url():
    url = ("https://firebasestorage.googleapis.com/v0/b/mpepe.appspot.com/o/"
           "shops%2Fu1%2Fproducts%2Fp1%2F1700.jpg?alt=media&token=abc")
    assert storage_path_from_url(url, "mpepe.appspot.com") == "shops/u1/products/p1/1700.jpg"
    assert storage_path_from_url(url, "other-bucket") is None
    assert storage_path_from_url("https://example.com/a.jpg", None) is None
