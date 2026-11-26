"""3D library routes: /api/v1/3d/library/* (sellers, through the `library3d` callable).

Register in main.py next to the other API routers:

    from .api.routes_library import library_api
    app.include_router(library_api)
"""

from __future__ import annotations

from typing import Annotated, Literal

from fastapi import APIRouter, Depends
from pydantic import BaseModel, ConfigDict, Field

from ..application.library import LibraryService, build_library_service
from ..container import Container
from .dependencies import PRODUCT_ID, AiCaller, Writer, container

library_api = APIRouter(prefix="/api/v1/3d/library", tags=["library"])

STORAGE_PATH = r"^shops/[A-Za-z0-9_-]{1,128}/[A-Za-z0-9_./-]{1,400}$"


def library_service(c: Annotated[Container, Depends(container)]) -> LibraryService:
    """Built once per container (no container.py change needed); tests may set `c.library`."""
    svc = getattr(c, "library", None)
    if svc is None:
        svc = build_library_service(c.settings, c.deps)
        c.library = svc  # type: ignore[attr-defined]
    return svc


Library = Annotated[LibraryService, Depends(library_service)]


class MatchRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    product_id: str | None = Field(default=None, pattern=PRODUCT_ID)
    image_paths: list[Annotated[str, Field(pattern=STORAGE_PATH)]] = Field(default_factory=list, max_length=10)
    title: str | None = Field(default=None, max_length=200)
    brand: str | None = Field(default=None, max_length=80)
    model: str | None = Field(default=None, max_length=80)
    gtin: str | None = Field(default=None, pattern=r"^\d{8,14}$")
    part_kind: Literal["exterior", "interior", "detail"] | None = None


class UseRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    product_id: str = Field(pattern=PRODUCT_ID)
    asset_id: str = Field(pattern=r"^lib_[a-f0-9]{24}$")


@library_api.post("/match", summary="Find library 3D models that match this item (GTIN first, then image)")
async def match(body: MatchRequest, p: AiCaller, lib: Library) -> dict:
    return await lib.match(p, product_id=body.product_id, image_paths=body.image_paths, title=body.title,
                           brand=body.brand, model=body.model, gtin=body.gtin, part_kind=body.part_kind)


@library_api.post("/use", summary="Reuse a library 3D model for a new item (no GPU cost)")
async def use(body: UseRequest, p: Writer, lib: Library) -> dict:
    return await lib.use(p, body.product_id, body.asset_id)
