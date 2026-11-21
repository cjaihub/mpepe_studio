"""3D library (contract §5): entry gates, file copies, matching order, use refusals, uses_count."""

from __future__ import annotations

import httpx
import pytest
from conftest import H, make_container

from oneova3d.api.routes_library import library_api
from oneova3d.application.library import (
    EMBEDDING_DIM,
    FakeEmbedder,
    LibraryEntry,
    LibraryService,
    MemoryLibraryProducts,
    MemoryLibraryStore,
    ProductInfo,
    StorageLibraryFiles,
    library_asset_id,
    normalize,
)
from oneova3d.domain.errors import Conflict, NotFound, PermissionDenied
from oneova3d.domain.models import Principal, Role
from oneova3d.infrastructure.memory import MemoryBlobStorage
from oneova3d.main import create_app

SELLER_A = Principal(uid="seller1", roles=frozenset({Role.SELLER}))
SELLER_B = Principal(uid="seller2", roles=frozenset({Role.SELLER}))

PARTS = [
    {"id": "main", "kind": "exterior", "label": "Outside", "glbUrl": "https://cdn/x/main.glb",
     "usdzUrl": "https://cdn/x/main.usdz", "splatUrl": "https://cdn/x/scene.spz",
     "posterUrl": "https://cdn/x/poster.webp", "notFilmedRatio": 0.03},
]


def unit(*head: float) -> list[float]:
    """768-d vector whose first components are `head` (the rest 0)."""
    return normalize(list(head) + [0.0] * (EMBEDDING_DIM - len(head)))


class SellerCdn:
    """The seller's published files, reachable over HTTPS until the seller deletes them."""

    def __init__(self) -> None:
        self.files = {PARTS[0][f]: f.encode() for f in ("glbUrl", "usdzUrl", "splatUrl", "posterUrl")}
        self.fetches = 0
        self.down = False

    async def fetch(self, url: str) -> tuple[bytes, str]:
        self.fetches += 1
        if self.down or url not in self.files:
            raise httpx.HTTPError(f"404 {url}")
        return self.files[url], "application/octet-stream"


def build() -> tuple[LibraryService, MemoryLibraryStore, MemoryLibraryProducts, FakeEmbedder]:
    store, products = MemoryLibraryStore(), MemoryLibraryProducts()
    emb = FakeEmbedder({
        b"phone-a": unit(1, 0), b"phone-b": unit(0.95, 0.31),   # cosine ≈ 0.95 (same item, other photo)
        b"kettle": unit(0, 1),                                   # unrelated
        b"near": unit(0.6, 0.8),
    })
    products.consents["seller1"] = True
    products.products["src"] = ProductInfo(product_id="src", seller_id="seller1", title="Pixel 9 128GB",
                                           brand="Google", model="Pixel 9", gtin="0840244706111",
                                           image_keys=["shops/seller1/products/src/a.jpg"])
    products.images["shops/seller1/products/src/a.jpg"] = b"phone-a"
    products.products["dst"] = ProductInfo(product_id="dst", seller_id="seller2", title="Pixel 9",
                                           image_keys=["shops/seller2/products/dst/b.jpg"])
    products.images["shops/seller2/products/dst/b.jpg"] = b"phone-b"
    cdn = SellerCdn()
    files = StorageLibraryFiles(MemoryBlobStorage(), None, fetch=cdn.fetch)
    files.cdn = cdn  # type: ignore[attr-defined]
    return LibraryService(store, products, emb, files=files), store, products, emb


# ── entry gates ───────────────────────────────────────────────────────────────


async def test_scan_enters_library_when_all_gates_pass():
    svc, store, _, _ = build()
    d = await svc.record_scan("src", PARTS, quality_passed=True, quality_score=0.9, source_versions={"main": "v1"})
    assert d.added and d.created and d.asset_id == library_asset_id("src")
    e = store.entries[d.asset_id]
    assert e.owner_shop_id == "seller1" and e.share_ok and e.condition_class == "new"
    assert e.gtin == "0840244706111" and e.part_kinds == ["exterior"] and e.uses_count == 0
    assert e.embedding is not None and len(e.embedding) == EMBEDDING_DIM and e.text_embedding is not None
    assert "libraryAssetId" not in e.parts[0]


@pytest.mark.parametrize("change, reason", [
    (lambda p: p.consents.update(seller1=False), "no_consent"),
    (lambda p: setattr(p.products["src"], "condition_grade", "good"), "used_item"),
    (None, "quality_failed"),
])
async def test_entry_gates(change, reason):
    svc, store, products, _ = build()
    if change:
        change(products)
    d = await svc.record_scan("src", PARTS, quality_passed=change is not None)
    assert not d.added and d.reason == reason
    assert store.entries == {}


async def test_condition_new_counts_as_new_and_rescan_updates_same_entry():
    svc, store, products, _ = build()
    products.products["src"].condition_grade = "new"
    await svc.record_scan("src", PARTS, quality_passed=True)
    store.entries[library_asset_id("src")].uses_count = 4
    inside = {"id": "inside", "kind": "interior", "label": "Inside", "glbUrl": "https://cdn/x/in.glb"}
    svc.files.cdn.files["https://cdn/x/in.glb"] = b"in"
    d = await svc.record_scan("src", [inside], quality_passed=True, source_versions={"inside": "v2"})
    assert d.added and not d.created
    e = store.entries[d.asset_id]
    assert [p["id"] for p in e.parts] == ["main", "inside"] and e.part_kinds == ["exterior", "interior"]
    assert e.uses_count == 4 and e.source_versions == {"inside": "v2"}


async def test_withdrawn_consent_hides_existing_entry():
    svc, store, products, _ = build()
    await svc.record_scan("src", PARTS, quality_passed=True)
    products.consents["seller1"] = False
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    assert not d.added and store.entries[library_asset_id("src")].share_ok is False


async def test_record_scan_never_raises():
    svc, _, products, _ = build()

    async def boom(_):
        raise RuntimeError("firestore down")

    products.get = boom  # type: ignore[method-assign]
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    assert not d.added and d.reason == "error"


# ── match ─────────────────────────────────────────────────────────────────────


async def _seed_other(store: MemoryLibraryStore, asset: str, vec: list[float], gtin: str | None = None,
                      share_ok: bool = True, kinds=("exterior",)) -> None:
    await store.save(LibraryEntry(asset_id=asset, owner_shop_id="seller9", source_product_id=asset, title=asset,
                                  gtin=gtin, share_ok=share_ok, part_kinds=list(kinds), embedding=vec,
                                  embedding_model="fake-siglip", parts=[dict(PARTS[0])]))


async def test_match_by_image_threshold_and_exclusions():
    svc, store, _, _ = build()
    await svc.record_scan("src", PARTS, quality_passed=True)
    await _seed_other(store, "lib_kettle", unit(0, 1))
    await _seed_other(store, "lib_near", unit(0.6, 0.8))           # 0.818 to phone-b → just below 0.82
    await _seed_other(store, "lib_hidden", unit(0.95, 0.31), share_ok=False)
    res = await svc.match(SELLER_B, product_id="dst")
    ids = [m["assetId"] for m in res["matches"]]
    assert ids == [library_asset_id("src")]
    m = res["matches"][0]
    assert m["matchedBy"] == "image" and m["score"] >= 0.82 and m["brand"] == "Google"
    assert m["posterUrl"].endswith("/poster.webp?alt=media") and m["parts"] == ["exterior"] and not m["ownedByYou"]


async def test_gtin_match_wins_and_comes_first():
    svc, store, _, _ = build()
    await svc.record_scan("src", PARTS, quality_passed=True)
    await _seed_other(store, "lib_gtin", unit(0, 1), gtin="5000000000017")  # image would never match
    res = await svc.match(SELLER_B, product_id="dst", gtin="5000000000017")
    assert [m["assetId"] for m in res["matches"]] == ["lib_gtin", library_asset_id("src")]
    assert res["matches"][0]["matchedBy"] == "gtin" and res["matches"][0]["score"] == 1.0


async def test_match_top5_part_filter_and_own_product_excluded():
    svc, store, _, _ = build()
    for i in range(7):
        kinds = ("exterior", "interior") if i % 2 else ("exterior",)
        await _seed_other(store, f"lib_{i}", unit(1, 0.01 * i), kinds=kinds)
    res = await svc.match(SELLER_B, product_id="dst")
    assert len(res["matches"]) == 5
    scores = [m["score"] for m in res["matches"]]
    assert scores == sorted(scores, reverse=True)
    inside = await svc.match(SELLER_B, product_id="dst", part_kind="interior")
    assert {m["assetId"] for m in inside["matches"]} <= {"lib_1", "lib_3", "lib_5"}
    # A seller never gets their own product's entry back.
    await svc.record_scan("src", PARTS, quality_passed=True)
    own = await svc.match(SELLER_A, product_id="src")
    assert library_asset_id("src") not in [m["assetId"] for m in own["matches"]]


async def test_text_rerank_orders_close_images():
    svc, store, products, emb = build()
    emb.vectors["Google Pixel 9"] = unit(0, 0, 1)
    await _seed_other(store, "lib_a", unit(1, 0.2))
    await _seed_other(store, "lib_b", unit(1, 0.25))
    store.entries["lib_b"].text_embedding = unit(0, 0, 1)  # same text as the query
    store.entries["lib_a"].text_embedding = unit(0, 0, 0, 1)
    res = await svc.match(SELLER_B, product_id="dst", brand="Google", model="Pixel 9", title="")
    assert [m["assetId"] for m in res["matches"]][:2] == ["lib_b", "lib_a"]


async def test_match_used_item_and_access_rules():
    svc, _, products, _ = build()
    products.products["dst"].condition_grade = "fair"
    assert await svc.match(SELLER_B, product_id="dst") == {"matches": [], "usedItem": True}
    with pytest.raises(PermissionDenied):
        await svc.match(SELLER_A, product_id="dst")
    with pytest.raises(PermissionDenied):
        await svc.match(SELLER_B, image_paths=["shops/seller1/products/src/a.jpg"])


async def test_match_without_embedder_is_gtin_only():
    _, store, products, _ = build()
    svc = LibraryService(store, products, None, files=StorageLibraryFiles(MemoryBlobStorage(), None))
    await _seed_other(store, "lib_gtin", unit(1, 0), gtin="5000000000017")
    assert (await svc.match(SELLER_B, product_id="dst"))["matches"] == []
    assert len((await svc.match(SELLER_B, gtin="5000000000017"))["matches"]) == 1


# ── use ───────────────────────────────────────────────────────────────────────


async def test_use_copies_parts_and_counts_once():
    svc, store, products, _ = build()
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    r = await svc.use(SELLER_B, "dst", d.asset_id)
    assert r["changed"] and r["usesCount"] == 1 and r["modelSource"] == "library"
    w = products.written["dst"]
    assert w["libraryAssetId"] == d.asset_id
    assert w["model3dUrl"].startswith(f"https://storage.local/public/library/{d.asset_id}/main/")
    assert all(p["libraryAssetId"] == d.asset_id for p in w["scanParts"])
    again = await svc.use(SELLER_B, "dst", d.asset_id)  # idempotent: no double count
    assert not again["changed"] and store.entries[d.asset_id].uses_count == 1
    # The owner keeps their own entry untouched.
    assert "libraryAssetId" not in store.entries[d.asset_id].parts[0]


async def test_use_refusals():
    svc, store, products, _ = build()
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    with pytest.raises(PermissionDenied):
        await svc.use(SELLER_A, "dst", d.asset_id)                     # not your product
    with pytest.raises(NotFound):
        await svc.use(SELLER_B, "dst", "lib_" + "0" * 24)              # unknown asset
    with pytest.raises(Conflict) as own:
        await svc.use(SELLER_A, "src", d.asset_id)                     # your own scan
    assert own.value.code == "library_own_scan"
    products.products["dst"].condition_grade = "like_new"
    with pytest.raises(Conflict) as used:
        await svc.use(SELLER_B, "dst", d.asset_id)                     # used items must scan
    assert used.value.code == "used_item_must_scan"
    products.products["dst"].condition_grade = None
    store.entries[d.asset_id].share_ok = False
    with pytest.raises(NotFound):
        await svc.use(SELLER_B, "dst", d.asset_id)                     # withdrawn from the library
    assert store.entries[d.asset_id].uses_count == 0


# ── HTTP ──────────────────────────────────────────────────────────────────────


async def test_routes():
    c = make_container()
    svc, store, products, _ = build()
    c.library = svc  # type: ignore[attr-defined]
    products.products["dst"].seller_id = "seller2"
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    app = create_app(c.settings, c)
    app.include_router(library_api)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as cl:
        r = await cl.post("/api/v1/3d/library/match", json={"product_id": "dst"}, headers=H["seller2"])
        assert r.status_code == 200, r.text
        assert r.json()["matches"][0]["assetId"] == d.asset_id
        r = await cl.post("/api/v1/3d/library/match", json={"gtin": "abc"}, headers=H["seller2"])
        assert r.status_code == 422
        r = await cl.post("/api/v1/3d/library/use", json={"product_id": "dst", "asset_id": d.asset_id},
                          headers=H["seller2"])
        assert r.status_code == 200 and r.json()["usesCount"] == 1
        products.products["dst"].condition_grade = "good"
        products.products["dst"].library_asset_id = None
        r = await cl.post("/api/v1/3d/library/use", json={"product_id": "dst", "asset_id": d.asset_id},
                          headers=H["seller2"])
        assert r.status_code == 409 and r.json()["error"]["code"] == "used_item_must_scan"
        r = await cl.post("/api/v1/3d/library/use", json={"product_id": "dst", "asset_id": d.asset_id})
        assert r.status_code == 401


async def test_default_build_uses_memory_and_no_embedder():
    c = make_container()
    from oneova3d.api.routes_library import library_service

    svc = library_service(c)
    assert isinstance(svc.store, MemoryLibraryStore) and svc.embedder is None
    assert library_service(c) is svc


# ── library-owned files ───────────────────────────────────────────────────────


async def test_entry_keeps_its_own_copies_after_the_seller_deletes():
    svc, store, products, _ = build()
    cdn, storage = svc.files.cdn, svc.files.storage
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    e = store.entries[d.asset_id]
    for f in ("glbUrl", "usdzUrl", "splatUrl", "posterUrl"):
        assert e.parts[0][f].startswith(f"https://storage.local/public/library/{d.asset_id}/main/")
    assert cdn.fetches == 4 and len(e.file_sources) == 4
    # The seller deletes the model, the product and their account: their files are gone.
    cdn.files.clear()
    cdn.down = True
    del products.products["src"]
    r = await svc.use(SELLER_B, "dst", d.asset_id)
    assert r["scanParts"][0]["glbUrl"] == e.parts[0]["glbUrl"]
    keys = [k for k in storage.blobs if k.startswith(f"library/{d.asset_id}/")]
    assert len(keys) == 4 and storage.blobs[next(k for k in keys if k.endswith("main.glb"))][0] == b"glbUrl"
    assert (await svc.match(SELLER_B, product_id="dst"))["matches"][0]["assetId"] == d.asset_id


async def test_rescan_copies_only_new_files_and_keeps_old_copies():
    svc, store, _, _ = build()
    cdn, storage = svc.files.cdn, svc.files.storage
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    old_glb = store.entries[d.asset_id].parts[0]["glbUrl"]
    await svc.record_scan("src", PARTS, quality_passed=True)
    assert cdn.fetches == 4  # same files: not copied again
    cdn.files["https://cdn/x/v2/main.glb"] = b"v2"
    await svc.record_scan("src", [{**PARTS[0], "glbUrl": "https://cdn/x/v2/main.glb"}], quality_passed=True)
    new_glb = store.entries[d.asset_id].parts[0]["glbUrl"]
    assert new_glb != old_glb and cdn.fetches == 5
    assert len([k for k in storage.blobs if k.endswith("main.glb")]) == 2  # products on v1 keep working


async def test_copy_failure_keeps_scan_out_of_library():
    svc, store, _, _ = build()
    svc.files.cdn.down = True
    d = await svc.record_scan("src", PARTS, quality_passed=True)
    assert not d.added and d.reason == "copy_failed" and store.entries == {}
