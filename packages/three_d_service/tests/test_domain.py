from __future__ import annotations

import base64
import hashlib
import hmac

import pytest

from oneova3d.application.quality import compose_report, structural_checks
from oneova3d.config import Settings
from oneova3d.domain.errors import InvalidInput
from oneova3d.domain.glb import Glb, make_box_glb
from oneova3d.domain.models import MaterialEdit, Rgba
from oneova3d.infrastructure.media import sniff
from oneova3d.infrastructure.security import CloudCdnSigner


def test_glb_roundtrip_and_stats():
    data = make_box_glb((2, 1, 0.5))
    glb = Glb.parse(data)
    stats = glb.stats()
    assert stats.triangles == 12 and stats.vertices == 24
    assert stats.extents == [2, 1, 0.5]
    assert Glb.parse(glb.to_bytes()).stats() == stats


def test_glb_rejects_garbage_and_truncation():
    with pytest.raises(InvalidInput):
        Glb.parse(b"not a glb at all, nope")
    data = make_box_glb()
    with pytest.raises(InvalidInput):
        Glb.parse(data[:-10])


def test_material_edit_and_texture_embedding():
    glb = Glb.parse(make_box_glb())
    glb.apply_material_edits(
        [MaterialEdit(index=0, base_color=Rgba(r=0, g=1, b=0), metallic=0.5, base_color_texture_key="t")],
        {"t": (b"\x89PNG\r\n\x1a\nfake", "image/png")},
    )
    out = Glb.parse(glb.to_bytes())
    pbr = out.doc["materials"][0]["pbrMetallicRoughness"]
    assert pbr["baseColorFactor"] == [0, 1, 0, 1] and pbr["metallicFactor"] == 0.5
    assert out.stats().textures == 1
    with pytest.raises(InvalidInput):
        glb.apply_material_edits([MaterialEdit(index=3)], {})


def test_structural_quality():
    checks, stats = structural_checks(make_box_glb(), max_triangles=1000, max_bytes=10**6)
    report = compose_report(checks, 0.9, "ok", [], 0.7)
    assert report.passed and stats["triangles"] == 12
    checks, _ = structural_checks(make_box_glb(), max_triangles=5, max_bytes=10**6)
    assert not compose_report(checks, 0.95, None, [], 0.7).passed
    checks, _ = structural_checks(make_box_glb((1, 1, 0)), max_triangles=1000, max_bytes=10**6)
    assert not compose_report(checks, None, None, [], 0.5).passed


def test_sniff():
    assert sniff(b"\xff\xd8\xff\xe0....") == "image/jpeg"
    assert sniff(b"\x00\x00\x00\x18ftypmp42") == "video/mp4"
    assert sniff(b"<html>") is None


def test_cdn_signature_matches_cloud_cdn_algorithm():
    key = base64.urlsafe_b64encode(b"0123456789abcdef").decode()
    url = CloudCdnSigner("https://cdn.example.com", "k1", key).sign("a/b.glb", 60)
    unsigned, sig = url.rsplit("&Signature=", 1)
    expected = base64.urlsafe_b64encode(hmac.new(b"0123456789abcdef", unsigned.encode(), hashlib.sha1).digest())
    assert sig == expected.decode() and "KeyName=k1" in unsigned


def test_production_refuses_insecure_backends():
    with pytest.raises(ValueError, match="Insecure configuration"):
        Settings(env="production")
