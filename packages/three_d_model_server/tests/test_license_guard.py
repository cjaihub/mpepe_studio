"""License guard: NVIDIA's nvdiffrast / nvdiffrec are research-only and must never be used.

Code that needs the `nvdiffrast.torch` API must call `oneova_raster.install()` first (our MIT
stand-in); a bare `import oneova_raster` does not register it. Static check, no GPU needed.
"""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [p for p in ROOT.rglob("*.py") if "oneova_raster" not in p.parts and "tests" not in p.parts]


def _functions(text: str) -> list[str]:
    # Top-level and nested `def` bodies, split on the next def at the same or lower indent.
    return re.split(r"\n(?=\s*def )", text)


def test_sources_found() -> None:
    assert any(p.name == "server.py" for p in SOURCES)


def test_no_direct_nvdiffrast_import() -> None:
    bad = [str(p.relative_to(ROOT)) for p in SOURCES
           if re.search(r"^\s*(import nvdiffrast|from nvdiffrast)", p.read_text(), re.M)]
    assert not bad, f"import nvdiffrast directly (use oneova_raster.install()): {bad}"


def test_oneova_raster_is_installed_where_imported() -> None:
    bad = []
    for p in SOURCES:
        for body in _functions(p.read_text()):
            if re.search(r"^\s*import oneova_raster\b", body, re.M) and "oneova_raster.install()" not in body:
                bad.append(str(p.relative_to(ROOT)))
    assert not bad, f"`import oneova_raster` without `oneova_raster.install()`: {sorted(set(bad))}"


def test_no_nvdiffrast_in_images() -> None:
    for name in ("Dockerfile", "requirements.txt", "requirements-scan.txt"):
        f = ROOT / name
        if f.exists():
            lines = [ln for ln in f.read_text().splitlines() if not ln.lstrip().startswith("#")]
            assert not any(re.search(r"nvdiffr(ast|ec)", ln) for ln in lines), f"{name} installs nvdiffrast/nvdiffrec"
