"""Deterministic structural quality checks (always run, no AI cost)."""

from __future__ import annotations

from ..domain.errors import InvalidInput
from ..domain.glb import Glb
from ..domain.models import QualityCheck, QualityReport


def structural_checks(data: bytes, *, max_triangles: int, max_bytes: int) -> tuple[list[QualityCheck], dict]:
    try:
        stats = Glb.parse(data).stats()
    except InvalidInput as e:
        return [QualityCheck(name="valid_glb", passed=False, message=str(e))], {}
    ext = [e for e in stats.extents if e > 0]
    aspect = (max(ext) / min(ext)) if len(ext) == 3 else float("inf")
    checks = [
        QualityCheck(name="valid_glb", passed=True),
        QualityCheck(name="has_geometry", passed=stats.triangles >= 12, value=stats.triangles, threshold=12,
                     message="Model has almost no geometry"),
        QualityCheck(name="triangle_budget", passed=stats.triangles <= max_triangles, value=stats.triangles,
                     threshold=max_triangles, message="Too many triangles for smooth mobile viewing"),
        QualityCheck(name="file_size", passed=len(data) <= max_bytes, value=len(data), threshold=max_bytes,
                     message="File too large for fast loading"),
        QualityCheck(name="non_degenerate_bounds", passed=len(ext) == 3, value=str(stats.extents),
                     message="Model is flat or empty in one dimension"),
        QualityCheck(name="sane_proportions", passed=aspect <= 200, value=round(aspect, 1), threshold=200,
                     message="Proportions look broken (stray geometry?)", blocking=False),
        QualityCheck(name="has_normals", passed=stats.has_normals, blocking=False,
                     message="Missing normals; lighting may look flat"),
        QualityCheck(name="has_materials", passed=stats.materials >= 1, message="No materials"),
        QualityCheck(name="textured", passed=stats.textures >= 1 and stats.has_uvs, blocking=False,
                     message="No texture; the model will look plain"),
    ]
    return checks, {"triangles": stats.triangles, "vertices": stats.vertices, "materials": stats.materials,
                    "textures": stats.textures, "extents": stats.extents}


def compose_report(checks: list[QualityCheck], ai_score: float | None, ai_verdict: str | None,
                   tips: list[str], threshold: float) -> QualityReport:
    blocking_ok = all(c.passed for c in checks if c.blocking)
    structural = sum(1 for c in checks if c.passed) / max(1, len(checks))
    score = structural if ai_score is None else 0.4 * structural + 0.6 * max(0.0, min(1.0, ai_score))
    if not blocking_ok:
        score = min(score, 0.3)
    tips = list(tips)
    tips += [c.message for c in checks if not c.passed and c.message and c.message not in tips]
    return QualityReport(score=round(score, 3), passed=blocking_ok and score >= threshold, checks=checks,
                         ai_verdict=ai_verdict, tips=tips[:8])
