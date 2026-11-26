"""Request/response schemas (strict input validation)."""

from __future__ import annotations

from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator

from ..domain.models import Camera, Lighting, MaterialEdit


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class CreateJobRequest(Strict):
    product_id: str = Field(pattern=r"^[A-Za-z0-9_-]{1,128}$")
    media_type: Literal["images", "video"] = "images"
    # Empty = use the photos already on the product (products/{id}.imageUrls)
    media_paths: list[str] = Field(default_factory=list, max_length=20)
    language: str = Field(default="en", pattern=r"^[a-z]{2}(-[A-Z]{2})?$")


class ScanStartRequest(Strict):
    product_id: str = Field(pattern=r"^[A-Za-z0-9_-]{1,128}$")
    part_kind: Literal["exterior", "interior", "detail"] = "exterior"
    part_label: str = Field(default="", max_length=40)


class JobResponse(BaseModel):
    decision: str
    reason: str
    job: dict[str, Any] | None = None
    version_id: str | None = None
    estimate_usd: float | None = None


class EstimateResponse(BaseModel):
    kind: str
    estimate_usd: float
    monthly_generations: int
    used_this_month: int


class SaveEditsRequest(Strict):
    materials: list[MaterialEdit] | None = Field(default=None, max_length=64)
    lighting: Lighting | None = None
    camera: Camera | None = None
    note: str | None = Field(default=None, max_length=280)


class ModelPatchRequest(Strict):
    """PATCH /models/{pid}: either save edits (needs If-Match) or replace/regenerate the model."""

    action: Literal["replace", "regenerate"] | None = None
    # replace: new photos/video uploaded to the product's 3D upload folder
    media_type: Literal["images", "video"] | None = None
    media_paths: list[str] | None = Field(default=None, min_length=1, max_length=20)
    # edits (when no action)
    materials: list[MaterialEdit] | None = Field(default=None, max_length=64)
    lighting: Lighting | None = None
    camera: Camera | None = None
    note: str | None = Field(default=None, max_length=280)

    @model_validator(mode="after")
    def _one_kind(self) -> ModelPatchRequest:
        edits = any(v is not None for v in (self.materials, self.lighting, self.camera))
        if self.action and edits:
            raise ValueError("send either an action or edits, not both")
        if self.action == "replace" and not self.media_paths:
            raise ValueError("replace needs media_paths")
        if self.action != "replace" and (self.media_paths or self.media_type):
            raise ValueError("media_paths is only used with action=replace")
        if not self.action and not edits and self.note is None:
            raise ValueError("nothing to change")
        return self


class TextureFromStorageRequest(Strict):
    storage_path: str = Field(max_length=512)
    material_index: int = Field(default=0, ge=0, le=255)


class MaterialsRequest(Strict):
    materials: list[MaterialEdit] = Field(min_length=1, max_length=64)


class PublishRequest(Strict):
    version_id: str | None = Field(default=None, pattern=r"^ver_[a-f0-9]{24}$")
    override_quality: bool = False


class RevertRequest(Strict):
    version_id: str | None = Field(default=None, pattern=r"^ver_[a-f0-9]{24}$")
    publish: bool = False


class ExportRequest(Strict):
    formats: list[Literal["glb", "usdz"]] = Field(min_length=1, max_length=2)
    version_id: str | None = Field(default=None, pattern=r"^ver_[a-f0-9]{24}$")


class SavedVersion(BaseModel):
    revision: int
    version: dict[str, Any]


class ErrorBody(BaseModel):
    code: str
    message: str
    details: dict[str, Any] = {}
