# syntax=docker/dockerfile:1.7
# Two targets from one source tree:
#   api   — API service + light worker (small, fast cold start)
#   heavy — heavy worker: adds ffmpeg, glTF-Transform (Node) and Blender for USDZ export
FROM python:3.12-slim AS base
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
COPY pyproject.toml ./
COPY src ./src
RUN pip install ".[gcp]"
COPY config ./config
RUN useradd -u 10001 -m ova && chown -R ova /app

FROM base AS api
USER ova
ENV PORT=8080 OVA3D_ROLE=api
CMD ["sh", "-c", "exec uvicorn --factory oneova3d.main:app --host 0.0.0.0 --port ${PORT} --proxy-headers --no-server-header"]

FROM base AS heavy
ARG BLENDER_VERSION=4.2.3
ARG GLTF_TRANSFORM_VERSION=4.1.1
RUN apt-get update && apt-get install -y --no-install-recommends \
      ffmpeg nodejs npm xz-utils curl libxi6 libxxf86vm1 libxfixes3 libxrender1 libgl1 libsm6 \
    && npm install -g @gltf-transform/cli@${GLTF_TRANSFORM_VERSION} \
    && curl -fsSL "https://download.blender.org/release/Blender${BLENDER_VERSION%.*}/blender-${BLENDER_VERSION}-linux-x64.tar.xz" \
       | tar -xJ -C /opt && ln -s /opt/blender-${BLENDER_VERSION}-linux-x64/blender /usr/local/bin/blender \
    && apt-get purge -y curl xz-utils && apt-get autoremove -y && rm -rf /var/lib/apt/lists/* /root/.npm
COPY bin/ova3d-usdz /usr/local/bin/ova3d-usdz
USER ova
ENV PORT=8080 OVA3D_ROLE=worker
CMD ["sh", "-c", "exec uvicorn --factory oneova3d.main:app --host 0.0.0.0 --port ${PORT} --no-server-header"]
