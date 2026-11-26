from __future__ import annotations

import io
import random

import httpx
import pytest
from PIL import Image

from oneova3d.ai_router import ProviderContext, ProviderSpec, build_router
from oneova3d.config import Settings
from oneova3d.container import Container, build_container
from oneova3d.domain.models import ProductRef
from oneova3d.main import create_app

TOKENS = {
    "seller": "seller1:seller",
    "seller2": "seller2:seller",
    "buyer": "buyer1:buyer",
    "admin": "admin1:admin",
    "worker": "svc:service",
}
H = {name: {"Authorization": f"Bearer {name}"} for name in TOKENS}


def jpeg(seed: int, size: int = 640) -> bytes:
    rnd = random.Random(seed)
    im = Image.new("RGB", (size, size))
    px = im.load()
    for y in range(0, size, 16):
        for x in range(0, size, 16):
            c = (rnd.randrange(256), rnd.randrange(256), rnd.randrange(256))
            for dy in range(16):
                for dx in range(16):
                    px[x + dx, y + dy] = c
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=85)
    return buf.getvalue()


def fake_specs(**overrides) -> list[ProviderSpec]:
    base = [
        {"id": "fake-vision", "adapter": "fake", "quality": 0.8,
         "capabilities": ["image_analysis", "content_moderation", "quality_verification",
                          "product_understanding", "description_generation", "translation"],
         "cost": {"per_unit_usd": 0.0004, "unit": "image", "typical_units": 8}},
        {"id": "fake-3d", "adapter": "fake", "quality": 0.8,
         "capabilities": ["image_to_3d", "mesh_repair", "texture_enhancement", "preview_render"],
         "cost": {"per_unit_usd": 0.0007, "unit": "gpu_second", "typical_units": 60}},
        {"id": "fake-toolchain", "adapter": "fake", "quality": 0.9,
         "capabilities": ["mesh_optimization", "format_conversion"], "cost": {"per_call_usd": 0.0005}},
    ]
    for spec in base:
        spec.setdefault("config", {}).update(overrides.get(spec["id"], {}))
    return [ProviderSpec.model_validate(s) for s in base]


def make_container(settings: Settings | None = None, specs: list[ProviderSpec] | None = None) -> Container:
    s = settings or Settings(env="test", static_tokens=TOKENS, json_logs=False, cors_origins=["*"])
    c = build_container(s, router=None)
    c.deps.router = build_router(specs or fake_specs(), ProviderContext(storage=c.deps.storage),
                                 failure_threshold=3, cooldown_s=30)
    c.__post_init__()  # rebuild services with the test router
    c.deps.catalog.products["prod1"] = ProductRef(product_id="prod1", seller_id="seller1", revision="r1")
    c.deps.catalog.products["prod2"] = ProductRef(product_id="prod2", seller_id="seller1", revision="r1")
    c.deps.catalog.products["prodX"] = ProductRef(product_id="prodX", seller_id="seller2", revision="r1")
    return c


async def upload_images(c: Container, product: str = "prod1", seller: str = "seller1", n: int = 6,
                        seed: int = 0) -> list[str]:
    keys = []
    for i in range(n):
        key = f"shops/{seller}/products/{product}/s{seed}_img{i}.jpg"
        await c.deps.storage.put(key, jpeg(seed + i), "image/jpeg")
        keys.append(key)
    return keys


async def drain(c: Container, max_steps: int = 200) -> list[str]:
    outcomes = []
    for _ in range(max_steps):
        item = c.deps.queue.pop()
        if item is None:
            break
        pool, msg = item
        outcome = await c.runner.handle(msg)
        outcomes.append(f"{msg.stage}:{outcome}")
        if outcome == "retry":
            await c.deps.queue.publish(pool, msg)  # Pub/Sub redelivery
    return outcomes


@pytest.fixture
def container() -> Container:
    return make_container()


@pytest.fixture
async def client(container: Container):
    app = create_app(container.settings, container)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as cl:
        yield cl
