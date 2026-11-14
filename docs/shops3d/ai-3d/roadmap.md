# Roadmap

**Next (before GA)**
- Firestore and Storage emulator tests for the `firestore.py` and `gcp.py` adapters.
- GPU smoke tests and golden-set quality benchmarks per model image. Pick final TRELLIS/TripoSR commits.
- Fleet-wide provider toggles stored in Firestore (today the admin toggle is per instance).
- Nightly asset GC job for products with more than 500 versions.
- Admin dashboard panel on `oneova.web.app/admin`: provider health, spend, dead letters, quality outliers.

**Near term**
- AR placement in the app with real-world scale from `estimated_dimensions_cm`.
- Live commerce: the host pins a product and viewers open its 3D model in-stream (Live Streaming module calls `GET /models/{pid}`).
- Hotspots and annotations in the editor (material names, sizes).
- Background removal and auto-cropping assistant at capture time ("walk around" guided capture).
- Optional Draco or KTX2 output per device class; HDR environment presets per category.

**Later**
- Multi-variant models (colours and sizes share one mesh with material variants, `KHR_materials_variants`).
- Gaussian-splat previews for very detailed items, with mesh fallback.
- Train or fine-tune an in-house reconstruction model on consented, high-quality Oneova listings.
- Similar-product search over 3D shape embeddings (Search module integration).
- Regional GPU pools for latency and data residency (Africa-first placement as capacity allows).
