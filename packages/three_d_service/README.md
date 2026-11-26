# oneova3d — 3D Intelligence Service

FastAPI service + Pub/Sub workers that turn seller photos/video into optimized, validated
GLB/USDZ product models, with an editing and versioning API.

```bash
pip install -e ".[dev]"
pytest -q
OVA3D_STATIC_TOKENS='{"dev":"me:seller"}' uvicorn --factory oneova3d.main:app --reload
```

Docs: [`docs/3d-intelligence/`](../../docs/3d-intelligence/README.md).
