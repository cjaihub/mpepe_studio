"""Pure live-scan rules: stage plan, part ids, scan.json validation, defect boxes, projection maths,
and the products/{id} field mapping."""

from __future__ import annotations

import math

import pytest

from oneova3d.domain.errors import InvalidInput
from oneova3d.domain.glb import Glb, make_box_glb
from oneova3d.domain.models import (
    GPU_SCAN_STAGES,
    JOB_PLANS,
    STAGE_POOL,
    STAGE_WEIGHT,
    JobKind,
    PartKind,
    ScanSession,
    Stage,
    WorkerPool,
    model_doc_id,
    split_model_doc_id,
)
from oneova3d.domain.scan import (
    DefectBox,
    ScanRules,
    camera_ray,
    cast_ray,
    check_part_capacity,
    crop_rect,
    glb_triangles,
    look_at_camera,
    merge_defects,
    merge_scan_parts,
    parse_defect_boxes,
    part_id_for,
    project_point,
    sample_evenly,
    scan_part_entry,
    validate_manifest,
    vec3_str,
)

# ── stage plan ───────────────────────────────────────────────────────────────


def test_scan_plan_runs_scan_stages_before_shared_tail():
    plan = JOB_PLANS[JobKind.SCAN]
    assert [s.value for s in plan] == [
        "scan_ingest", "scan_masks", "scan_poses", "scan_splat", "scan_mesh", "scan_texture",
        "scan_defects", "scan_fill", "optimize", "validate", "export", "finalize"]
    assert all(s in STAGE_POOL and s in STAGE_WEIGHT for s in plan)
    assert STAGE_POOL[Stage.SCAN_INGEST] == WorkerPool.LIGHT and STAGE_POOL[Stage.SCAN_SPLAT] == WorkerPool.HEAVY
    assert Stage.SCAN_INGEST not in GPU_SCAN_STAGES and Stage.SCAN_SPLAT in GPU_SCAN_STAGES


# ── part ids ─────────────────────────────────────────────────────────────────


def test_model_doc_ids():
    assert model_doc_id("p1") == "p1" == model_doc_id("p1", "main")
    assert model_doc_id("p1", "interior") == "p1--interior"
    assert split_model_doc_id("p1--interior") == ("p1", "interior")
    assert split_model_doc_id("p1") == ("p1", "main")
    assert split_model_doc_id("my-product--detail_engine_bay") == ("my-product", "detail_engine_bay")


def test_part_id_for():
    assert part_id_for(PartKind.EXTERIOR, "anything", ["main"]) == "main"
    assert part_id_for(PartKind.INTERIOR, "", []) == "interior"
    assert part_id_for(PartKind.DETAIL, "Engine bay!", ["main"]) == "detail_engine_bay"
    assert part_id_for(PartKind.DETAIL, "Engine bay", ["detail_engine_bay"]) == "detail_engine_bay_2"
    assert part_id_for(PartKind.DETAIL, "", []) == "detail_1"
    assert part_id_for(PartKind.DETAIL, "  ", ["detail_1"]) == "detail_2"
    assert "--" not in part_id_for(PartKind.DETAIL, "a--b", [])


def test_part_capacity():
    six = ["main", "interior", "detail_1", "detail_2", "detail_3", "detail_4"]
    check_part_capacity("interior", six)  # re-scan of an existing part is fine
    with pytest.raises(InvalidInput):
        check_part_capacity("detail_5", six)


# ── scan.json ────────────────────────────────────────────────────────────────

SCAN = ScanSession(scan_id="s_0123456789abcdef0123", seller_id="u1", product_id="p1",
                   storage_prefix="shops/u1/products/p1/scans/s_0123456789abcdef0123/")
IDENTITY_POSE = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.1, 0.2, 0.3, 1]  # column-major, translation last


def manifest(n=80, **over):
    frames = [{"file": f"f_{i:04d}.jpg", "t": i * 0.5, "sharpness": 150.0, "exposure": 0.5,
               "intrinsics": [1500, 1500, 960, 720], "pose": IDENTITY_POSE,
               "coverage": {"azimuthDeg": i * 4.5, "elevationDeg": 10}} for i in range(n)]
    raw = {"version": 1, "scanId": SCAN.scan_id, "productId": "p1", "partId": "main", "partKind": "exterior",
           "mode": "object", "device": {"model": "Pixel 9", "os": "android 15", "hasDepth": False},
           "durationS": 58.2, "frames": frames, "coverage": {"azimuthBins": 24, "filled": 22}}
    raw.update(over)
    return raw


def blobs(n=80):
    return {f"f_{i:04d}.jpg": (900_000, "image/jpeg") for i in range(n)}


def test_manifest_ok():
    check = validate_manifest(manifest(), SCAN, blobs())
    assert len(check.frames) == 80 and check.has_poses and check.mode == "object"
    assert check.frames[0].key == SCAN.storage_prefix + "f_0000.jpg"
    assert check.coverage == pytest.approx(22 / 24) and not check.tips


def test_manifest_drops_blurry_and_dark_frames():
    raw = manifest(90)
    for f in raw["frames"][:10]:
        f["sharpness"] = 20.0  # < 35 % of the median (150)
    raw["frames"][10]["exposure"] = 0.99
    raw["frames"][11]["pose"] = [1, 2, 3]  # malformed pose is ignored, not fatal
    check = validate_manifest(raw, SCAN, blobs(90))
    assert check.dropped == {"missing": 0, "blurry": 10, "exposure": 1}
    assert len(check.frames) == 79
    assert check.frames[0].file == "f_0011.jpg" and check.frames[0].pose is None


@pytest.mark.parametrize("mutate,msg", [
    (lambda r, b: r.update(scanId="s_other"), "don't match"),
    (lambda r, b: r.update(version=2), "unsupported"),
    (lambda r, b: r.update(durationS=2), "between"),
    (lambda r, b: r.update(mode="drone"), "mode"),
    (lambda r, b: r["frames"].append(dict(r["frames"][0])), "unique"),
    (lambda r, b: r["frames"][0].update(file="../x.jpg"), "unique"),
    (lambda r, b: [b.pop(f"f_{i:04d}.jpg") for i in range(30)], "frames arrived"),
    (lambda r, b: b.update({"f_0000.jpg": (900, "image/png")}), "JPEG or WebP"),
    (lambda r, b: b.update({"f_0000.jpg": (11 * 2**20, "image/jpeg")}), "JPEG or WebP"),
    (lambda r, b: [f.update(sharpness=1.0 if i % 2 else 200.0) for i, f in enumerate(r["frames"])], "blurry"),
])
def test_manifest_rejections(mutate, msg):
    raw, b = manifest(), blobs()
    mutate(raw, b)
    with pytest.raises(InvalidInput, match=msg):
        validate_manifest(raw, SCAN, b, ScanRules())


def test_manifest_coverage_tip():
    check = validate_manifest(manifest(coverage={"azimuthBins": 24, "filled": 9}), SCAN, blobs())
    assert any("wasn't filmed" in t for t in check.tips)


def test_sample_evenly():
    assert sample_evenly(list(range(100)), 4) == [12, 37, 62, 87]
    assert sample_evenly([1, 2], 5) == [1, 2]
    assert sample_evenly([], 3) == []


# ── defect boxes ─────────────────────────────────────────────────────────────


def test_parse_defect_boxes_shapes_and_filters():
    answer = {
        "frames": [{"frame": 0, "defects": [
            {"kind": "Scratch", "label": "Scratch on left side", "box": [0.1, 0.2, 0.3, 0.4], "confidence": 0.9}]}],
        "defects": [
            {"frame": 2, "kind": "dent", "label": "Dent", "box_2d": [500, 100, 700, 300], "confidence": 0.8},
            {"frame": 1, "kind": "scratch", "label": "scratch on LEFT side", "box": [0.1, 0.2, 0.3, 0.4],
             "confidence": 0.7},  # same defect seen again → dropped
            {"frame": 1, "kind": "stain", "label": "Faint", "box": [0.1, 0.1, 0.2, 0.2], "confidence": 0.2},
            {"frame": 9, "kind": "stain", "label": "Out of range", "box": [0.1, 0.1, 0.2, 0.2]},
            {"frame": 1, "kind": "rust", "label": "", "box": [100, 100, 300, 300], "confidence": 0.6},
            {"frame": 1, "kind": "crack", "label": "Tiny", "box": [0.5, 0.5, 0.501, 0.501]},
            {"frame": True, "kind": "crack", "label": "bool frame", "box": [0.1, 0.1, 0.2, 0.2]},
        ]}
    boxes = parse_defect_boxes(answer, 3)
    assert [(b.kind, b.frame) for b in boxes] == [("scratch", 0), ("dent", 2), ("other", 1)]
    assert boxes[0].box == (0.1, 0.2, 0.3, 0.4) and boxes[0].center == pytest.approx((0.2, 0.3))
    assert boxes[1].box == pytest.approx((0.1, 0.5, 0.3, 0.7))  # Gemini [ymin, xmin, ymax, xmax] / 1000
    assert boxes[2].box == pytest.approx((0.1, 0.1, 0.3, 0.3)) and boxes[2].label == "Other"
    assert parse_defect_boxes(None, 3) == [] and parse_defect_boxes({"defects": "x"}, 3) == []


def test_crop_rect_pads_and_clamps():
    assert crop_rect((0.45, 0.45, 0.55, 0.55), 2000, 1000) == (830, 415, 1170, 585)  # 200×100 px box, +35 % each side
    left, top, right, bottom = crop_rect((0.0, 0.0, 0.02, 0.02), 1000, 1000)
    assert (left, top) == (0, 0) and right - left >= 160 and bottom - top >= 160


# ── camera rays & projection (synthetic camera) ─────────────────────────────


def test_camera_ray_through_principal_point_looks_at_target():
    cam = look_at_camera((0.0, 0.0, 2.0), (0.0, 0.0, 0.0))
    origin, d = camera_ray(cam, 0.5, 0.5)
    assert origin == pytest.approx((0, 0, 2)) and d == pytest.approx((0, 0, -1))
    # OpenCV: image x grows to the right (+X world here), image y grows downwards (-Y world)
    _, right = camera_ray(cam, 0.75, 0.5)
    _, down = camera_ray(cam, 0.5, 0.75)
    assert right[0] > 0 and abs(right[1]) < 1e-9
    assert down[1] < 0 and abs(down[0]) < 1e-9


def test_project_point_inverts_camera_ray():
    cam = look_at_camera((0.7, 0.3, 1.1), (0.05, -0.02, 0.0), width=1600, height=1200, fov_y_deg=55)
    for x, y in [(0.5, 0.5), (0.2, 0.8), (0.91, 0.13)]:
        o, d = camera_ray(cam, x, y)
        p = (o[0] + 1.7 * d[0], o[1] + 1.7 * d[1], o[2] + 1.7 * d[2])
        assert project_point(cam, p) == pytest.approx((x, y))
    assert project_point(cam, (1.4, 0.6, 2.2)) is None  # behind the camera


def test_defect_box_centre_projects_onto_box_surface():
    tris = glb_triangles(Glb.parse(make_box_glb((0.3, 0.2, 0.1))))
    assert len(tris) == 12
    # Camera in front of the box (+Z face at z = 0.05), slightly above, looking at the centre.
    cam = look_at_camera((0.0, 0.1, 0.8), (0.0, 0.0, 0.0))
    box = DefectBox(frame=0, kind="scratch", label="Scratch", box=(0.45, 0.45, 0.55, 0.55), confidence=0.9)
    hit = cast_ray(*camera_ray(cam, *box.center), tris)
    assert hit is not None
    pos, normal = hit
    assert pos[2] == pytest.approx(0.05) and abs(pos[0]) < 1e-6 and -0.1 <= pos[1] <= 0.1
    assert normal == pytest.approx((0, 0, 1))
    assert project_point(cam, pos) == pytest.approx(box.center)
    # A point on the background misses the item → no pin
    assert cast_ray(*camera_ray(cam, 0.02, 0.02), tris) is None


def test_side_camera_hits_side_face():
    tris = glb_triangles(Glb.parse(make_box_glb((0.3, 0.2, 0.1))))
    a = math.radians(90)
    cam = look_at_camera((0.8 * math.sin(a), 0.0, 0.8 * math.cos(a)), (0.0, 0.0, 0.0))
    pos, normal = cast_ray(*camera_ray(cam, 0.5, 0.5), tris)
    assert pos[0] == pytest.approx(0.15) and normal == pytest.approx((1, 0, 0))


def test_vec3_str():
    assert vec3_str((0.123456, -0.0, 2.0)) == "0.1235 0 2"


# ── products/{id} mapping ───────────────────────────────────────────────────


def test_scan_part_entry_and_merge_order():
    main = scan_part_entry(part_id="main", kind="exterior", label="", glb_url="g", usdz_url=None,
                           splat_url="s", poster_url=None, not_filmed_ratio=0.0712)
    assert main == {"id": "main", "kind": "exterior", "label": "Outside", "glbUrl": "g", "splatUrl": "s",
                    "notFilmedRatio": 0.071}
    inside = scan_part_entry(part_id="interior", kind="interior", label="", glb_url="g2", usdz_url="u",
                             splat_url=None, poster_url="p", not_filmed_ratio=None)
    assert inside["label"] == "Inside" and "notFilmedRatio" not in inside
    parts = merge_scan_parts([], inside)
    parts = merge_scan_parts(parts, main)
    assert [p["id"] for p in parts] == ["main", "interior"]
    newer = dict(main, glbUrl="g3")
    assert merge_scan_parts(parts, newer)[0]["glbUrl"] == "g3"
    full = [{"id": f"p{i}"} for i in range(6)]
    with pytest.raises(InvalidInput):
        merge_scan_parts(full, {"id": "p7"})


def test_merge_defects_replaces_only_this_parts_unconfirmed_ai_finds():
    existing = [
        {"id": "d_seller", "source": "seller", "partId": "main", "confirmed": True},
        {"id": "d_ai_ok", "source": "ai", "partId": "main", "confirmed": True},
        {"id": "d_ai_old", "source": "ai", "partId": "main", "confirmed": False},
        {"id": "d_ai_inside", "source": "ai", "partId": "interior", "confirmed": False},
    ]
    new = [{"id": f"d_new{i}", "source": "ai", "partId": "main", "confirmed": False} for i in range(40)]
    merged = merge_defects(existing, new, "main")
    ids = [d["id"] for d in merged]
    assert ids[:3] == ["d_seller", "d_ai_ok", "d_ai_inside"] and "d_ai_old" not in ids
    assert len(merged) == 30
