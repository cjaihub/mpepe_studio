"""Pure-Python GLB (binary glTF 2.0) reader/writer.

Used for structural quality checks and for applying material/texture edits
without a heavy 3D toolchain. Geometry-changing work (simplification,
compression, repair) happens in the self-hosted toolchain providers.
"""

from __future__ import annotations

import json
import math
import struct
from dataclasses import dataclass, field
from typing import Any

from .errors import InvalidInput
from .models import MaterialEdit

GLB_MAGIC = 0x46546C67  # "glTF"
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
_TRIANGLES = 4


@dataclass
class Glb:
    doc: dict[str, Any]
    bin: bytearray = field(default_factory=bytearray)

    # ── IO ────────────────────────────────────────────────────────────────
    @classmethod
    def parse(cls, data: bytes) -> Glb:
        if len(data) < 20:
            raise InvalidInput("GLB too small")
        magic, version, length = struct.unpack_from("<III", data, 0)
        if magic != GLB_MAGIC:
            raise InvalidInput("Not a GLB file")
        if version != 2:
            raise InvalidInput(f"Unsupported glTF version {version}")
        if length != len(data):
            raise InvalidInput("GLB length header does not match file size")
        offset = 12
        doc: dict[str, Any] | None = None
        binary = bytearray()
        while offset < length:
            if offset + 8 > length:
                raise InvalidInput("Truncated GLB chunk header")
            chunk_len, chunk_type = struct.unpack_from("<II", data, offset)
            offset += 8
            chunk = data[offset : offset + chunk_len]
            if len(chunk) != chunk_len:
                raise InvalidInput("Truncated GLB chunk")
            if chunk_type == CHUNK_JSON and doc is None:
                try:
                    doc = json.loads(chunk.decode("utf-8").rstrip(" \x00"))
                except (UnicodeDecodeError, json.JSONDecodeError) as e:
                    raise InvalidInput(f"Invalid GLB JSON chunk: {e}") from e
            elif chunk_type == CHUNK_BIN and not binary:
                binary = bytearray(chunk)
            offset += chunk_len
        if doc is None:
            raise InvalidInput("GLB has no JSON chunk")
        return cls(doc=doc, bin=binary)

    def to_bytes(self) -> bytes:
        if self.bin:
            self.doc.setdefault("buffers", [{}])
            self.doc["buffers"][0]["byteLength"] = len(self.bin)
        json_bytes = json.dumps(self.doc, separators=(",", ":")).encode("utf-8")
        json_bytes += b" " * ((4 - len(json_bytes) % 4) % 4)
        bin_bytes = bytes(self.bin) + b"\x00" * ((4 - len(self.bin) % 4) % 4)
        total = 12 + 8 + len(json_bytes) + (8 + len(bin_bytes) if bin_bytes else 0)
        out = bytearray(struct.pack("<III", GLB_MAGIC, 2, total))
        out += struct.pack("<II", len(json_bytes), CHUNK_JSON) + json_bytes
        if bin_bytes:
            out += struct.pack("<II", len(bin_bytes), CHUNK_BIN) + bin_bytes
        return bytes(out)

    # ── Edits ────────────────────────────────────────────────────────────
    def append_buffer_view(self, data: bytes) -> int:
        pad = (4 - len(self.bin) % 4) % 4
        self.bin += b"\x00" * pad
        offset = len(self.bin)
        self.bin += data
        views = self.doc.setdefault("bufferViews", [])
        views.append({"buffer": 0, "byteOffset": offset, "byteLength": len(data)})
        self.doc.setdefault("buffers", [{"byteLength": 0}])
        return len(views) - 1

    def add_texture(self, image: bytes, mime: str) -> int:
        view = self.append_buffer_view(image)
        images = self.doc.setdefault("images", [])
        images.append({"bufferView": view, "mimeType": mime})
        samplers = self.doc.setdefault("samplers", [])
        if not samplers:
            samplers.append({"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497})
        textures = self.doc.setdefault("textures", [])
        textures.append({"source": len(images) - 1, "sampler": 0})
        return len(textures) - 1

    def apply_material_edits(self, edits: list[MaterialEdit], textures: dict[str, tuple[bytes, str]]) -> None:
        materials = self.doc.get("materials", [])
        for edit in edits:
            if edit.index >= len(materials):
                raise InvalidInput(f"Material index {edit.index} does not exist (model has {len(materials)})")
            mat = materials[edit.index]
            pbr = mat.setdefault("pbrMetallicRoughness", {})
            if edit.base_color is not None:
                pbr["baseColorFactor"] = edit.base_color.as_list()
            if edit.metallic is not None:
                pbr["metallicFactor"] = edit.metallic
            if edit.roughness is not None:
                pbr["roughnessFactor"] = edit.roughness
            if edit.emissive is not None:
                mat["emissiveFactor"] = list(edit.emissive)
            if edit.double_sided is not None:
                mat["doubleSided"] = edit.double_sided
            if edit.base_color_texture_key:
                if edit.base_color_texture_key not in textures:
                    raise InvalidInput("Referenced texture was not found")
                image, mime = textures[edit.base_color_texture_key]
                pbr["baseColorTexture"] = {"index": self.add_texture(image, mime)}

    # ── Inspection ───────────────────────────────────────────────────────
    def stats(self) -> GlbStats:
        accessors = self.doc.get("accessors", [])
        tris = 0
        verts = 0
        has_normals = True
        has_uvs = True
        mins = [math.inf] * 3
        maxs = [-math.inf] * 3
        prim_count = 0
        for mesh in self.doc.get("meshes", []):
            for prim in mesh.get("primitives", []):
                prim_count += 1
                attrs = prim.get("attributes", {})
                pos_idx = attrs.get("POSITION")
                if pos_idx is None or pos_idx >= len(accessors):
                    continue
                pos = accessors[pos_idx]
                verts += int(pos.get("count", 0))
                for i in range(3):
                    if "min" in pos and "max" in pos:
                        mins[i] = min(mins[i], float(pos["min"][i]))
                        maxs[i] = max(maxs[i], float(pos["max"][i]))
                if prim.get("mode", _TRIANGLES) == _TRIANGLES:
                    idx = prim.get("indices")
                    count = accessors[idx]["count"] if idx is not None and idx < len(accessors) else pos["count"]
                    tris += int(count) // 3
                has_normals &= "NORMAL" in attrs
                has_uvs &= "TEXCOORD_0" in attrs
        extents = [maxs[i] - mins[i] if math.isfinite(mins[i]) else 0.0 for i in range(3)]
        return GlbStats(
            triangles=tris,
            vertices=verts,
            primitives=prim_count,
            materials=len(self.doc.get("materials", [])),
            textures=len(self.doc.get("textures", [])),
            images_bytes=sum(
                self.doc["bufferViews"][img["bufferView"]]["byteLength"]
                for img in self.doc.get("images", [])
                if "bufferView" in img
            ),
            extents=extents,
            has_normals=has_normals and prim_count > 0,
            has_uvs=has_uvs and prim_count > 0,
        )


@dataclass(frozen=True)
class GlbStats:
    triangles: int
    vertices: int
    primitives: int
    materials: int
    textures: int
    images_bytes: int
    extents: list[float]
    has_normals: bool
    has_uvs: bool


def make_box_glb(size: tuple[float, float, float] = (1.0, 1.0, 1.0), with_texture: bytes | None = None) -> bytes:
    """A valid textured-ready box. Used by the dev/test provider and as a fixture."""
    sx, sy, sz = (s / 2 for s in size)
    faces = [
        ((0, 0, 1), [(-sx, -sy, sz), (sx, -sy, sz), (sx, sy, sz), (-sx, sy, sz)]),
        ((0, 0, -1), [(sx, -sy, -sz), (-sx, -sy, -sz), (-sx, sy, -sz), (sx, sy, -sz)]),
        ((1, 0, 0), [(sx, -sy, sz), (sx, -sy, -sz), (sx, sy, -sz), (sx, sy, sz)]),
        ((-1, 0, 0), [(-sx, -sy, -sz), (-sx, -sy, sz), (-sx, sy, sz), (-sx, sy, -sz)]),
        ((0, 1, 0), [(-sx, sy, sz), (sx, sy, sz), (sx, sy, -sz), (-sx, sy, -sz)]),
        ((0, -1, 0), [(-sx, -sy, -sz), (sx, -sy, -sz), (sx, -sy, sz), (-sx, -sy, sz)]),
    ]
    pos, nrm, uv, idx = bytearray(), bytearray(), bytearray(), bytearray()
    for f, (n, quad) in enumerate(faces):
        for v, (u, w) in zip(quad, [(0, 1), (1, 1), (1, 0), (0, 0)], strict=True):
            pos += struct.pack("<3f", *v)
            nrm += struct.pack("<3f", *n)
            uv += struct.pack("<2f", u, w)
        b = f * 4
        idx += struct.pack("<6H", b, b + 1, b + 2, b, b + 2, b + 3)
    glb = Glb(doc={"asset": {"version": "2.0", "generator": "oneova3d"}, "buffers": [{"byteLength": 0}]})
    v_pos = glb.append_buffer_view(bytes(pos))
    v_nrm = glb.append_buffer_view(bytes(nrm))
    v_uv = glb.append_buffer_view(bytes(uv))
    v_idx = glb.append_buffer_view(bytes(idx))
    glb.doc["accessors"] = [
        {"bufferView": v_pos, "componentType": 5126, "count": 24, "type": "VEC3",
         "min": [-sx, -sy, -sz], "max": [sx, sy, sz]},
        {"bufferView": v_nrm, "componentType": 5126, "count": 24, "type": "VEC3"},
        {"bufferView": v_uv, "componentType": 5126, "count": 24, "type": "VEC2"},
        {"bufferView": v_idx, "componentType": 5123, "count": 36, "type": "SCALAR"},
    ]
    glb.doc["materials"] = [{"name": "body", "pbrMetallicRoughness": {
        "baseColorFactor": [0.8, 0.8, 0.8, 1], "metallicFactor": 0, "roughnessFactor": 0.6}}]
    glb.doc["meshes"] = [{"primitives": [{
        "attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 3, "material": 0}]}]
    glb.doc["nodes"] = [{"mesh": 0}]
    glb.doc["scenes"] = [{"nodes": [0]}]
    glb.doc["scene"] = 0
    if with_texture:
        tex = glb.add_texture(with_texture, "image/png")
        glb.doc["materials"][0]["pbrMetallicRoughness"]["baseColorTexture"] = {"index": tex}
    return glb.to_bytes()
