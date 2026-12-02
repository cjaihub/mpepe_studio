# Oneova self-hosted 3D model server (GPU). Two targets:
#   classic  docker build --target classic --build-arg MODEL=triposr   -t .../ova3d-model-triposr .
#            docker build --target classic --build-arg MODEL=meshtools -t .../ova3d-meshtools .
#   scan     docker build --target scan -t .../ova3d-scan .            (live scan: masks, poses, splat, mesh)
#            add --build-arg WITH_TRELLIS2=1 to include TRELLIS.2 gap fill / image_to_3d model=trellis2
#            (still off at runtime until OVA3D_TRELLIS_ENABLED=1).
#
# Licence rules (docs/shops3d/live-scan/contract.md): nvdiffrast / nvdiffrec are NEVER installed.
# TRELLIS(.2) rasterization goes through oneova_raster (workstream E, MIT), which provides the
# `nvdiffrast.torch` API. TRELLIS v1 is no longer built here: its GLB export also needs
# diff_gaussian_rasterization (Inria, non-commercial).
# Every ref below is pinned; review upstream changes before bumping.
ARG CUDA_IMAGE=nvidia/cuda:12.4.1-cudnn-devel-ubuntu22.04

FROM ${CUDA_IMAGE} AS base
ENV DEBIAN_FRONTEND=noninteractive PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3.11-venv python3.11-dev python3-pip git libegl1 libgl1 libgomp1 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && python3.11 -m venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH

# ── classic: TripoSR image_to_3d, mesh tools ─────────────────────────────────
FROM base AS classic
ARG MODEL=triposr
ARG TRIPOSR_REF=main
ENV OVA3D_MODEL=${MODEL}
COPY requirements.txt /app/requirements.txt
RUN pip install -r /app/requirements.txt
RUN if [ "$MODEL" = "triposr" ]; then \
      git clone https://github.com/VAST-AI-Research/TripoSR /opt/triposr && cd /opt/triposr \
      && git checkout ${TRIPOSR_REF} && pip install -r requirements.txt; \
    fi
ENV PYTHONPATH=/opt/triposr
COPY weights/ /models/
COPY server.py /app/server.py
COPY scan/ /app/scan/
WORKDIR /app
RUN useradd -u 10001 -m ova && chown -R ova /app
USER ova
ENV PORT=8080 AIP_HTTP_PORT=8080
CMD ["sh", "-c", "uvicorn server:app --host 0.0.0.0 --port ${AIP_HTTP_PORT:-$PORT} --workers 1"]

# ── scan: BiRefNet, COLMAP (global mapper = GLOMAP), MapAnything-apache, gsplat, Open3D ──
FROM base AS scan
# COLMAP release that ships `colmap global_mapper` (GLOMAP merged into COLMAP, BSD-3).
ARG COLMAP_REF=4.0.1
ARG MAPANYTHING_REF=main
ARG SPZ_REF=main
ARG WITH_TRELLIS2=0
ARG TRELLIS2_REF=main
ENV OVA3D_MODEL=scan OVA3D_TRELLIS_ENABLED=0 HF_HOME=/models/hf TORCH_CUDA_ARCH_LIST="8.0;8.9"

RUN apt-get update && apt-get install -y --no-install-recommends \
      cmake ninja-build build-essential libboost-program-options-dev libboost-graph-dev libboost-system-dev \
      libeigen3-dev libflann-dev libfreeimage-dev libmetis-dev libgoogle-glog-dev libgtest-dev libgmock-dev \
      libsqlite3-dev libglew-dev qtbase5-dev libqt5opengl5-dev libcgal-dev libceres-dev libsuitesparse-dev \
      libcurl4-openssl-dev libssl-dev \
    && rm -rf /var/lib/apt/lists/*
RUN git clone https://github.com/colmap/colmap /opt/colmap-src && cd /opt/colmap-src && git checkout ${COLMAP_REF} \
    && cmake -S . -B build -GNinja -DCMAKE_CUDA_ARCHITECTURES="80;89" -DGUI_ENABLED=OFF \
    && ninja -C build install && rm -rf /opt/colmap-src \
    && colmap help | grep -q global_mapper

RUN pip install torch==2.6.0 torchvision==0.21.0 --index-url https://download.pytorch.org/whl/cu124
COPY requirements-scan.txt /app/requirements-scan.txt
RUN pip install -r /app/requirements-scan.txt
# MapAnything code (Apache-2.0). Only the facebook/map-anything-apache checkpoint is ever loaded.
RUN pip install "git+https://github.com/facebookresearch/map-anything@${MAPANYTHING_REF}"
# spz Python binding (MIT, nanobind) — built from source; no PyPI release was confirmed.
RUN git clone https://github.com/nianticlabs/spz /opt/spz && cd /opt/spz && git checkout ${SPZ_REF} \
    && pip install . && rm -rf /opt/spz
# Oneova's nvdiffrast-API rasterizer (workstream E, MIT): `import oneova_raster` installs the shim.
COPY oneova_raster/ /opt/oneova_raster/
RUN pip install /opt/oneova_raster
# Optional TRELLIS.2 (MIT) for gap fill — without nvdiffrast / nvdiffrec (replaced by oneova_raster).
RUN if [ "$WITH_TRELLIS2" = "1" ]; then \
      git clone --recurse-submodules https://github.com/microsoft/TRELLIS.2 /opt/trellis2 && cd /opt/trellis2 \
      && git checkout ${TRELLIS2_REF} && bash setup.sh --basic --flash-attn --cumesh --o-voxel --flexgemm; \
    fi
ENV PYTHONPATH=/opt/trellis2
# gsplat JIT-compiles its CUDA kernels on first use; do it at build time so cold starts stay short.
RUN python -c "import gsplat, gsplat.cuda._backend" || true
# Bake weights so a cold start never leaves Oneova's project.
RUN python -c "from huggingface_hub import snapshot_download as s; s('ZhengPeng7/BiRefNet'); s('facebook/map-anything-apache')" \
    && if [ "$WITH_TRELLIS2" = "1" ]; then python -c "from huggingface_hub import snapshot_download as s; s('microsoft/TRELLIS.2-4B')"; fi

COPY server.py /app/server.py
COPY scan/ /app/scan/
WORKDIR /app
RUN useradd -u 10001 -m ova && chown -R ova /app /models
USER ova
ENV PORT=8080 AIP_HTTP_PORT=8080 HF_HUB_OFFLINE=1
CMD ["sh", "-c", "uvicorn server:app --host 0.0.0.0 --port ${AIP_HTTP_PORT:-$PORT} --workers 1"]
