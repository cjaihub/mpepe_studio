# Oneova self-hosted 3D model server (GPU). Build one image per model:
#   docker build --build-arg MODEL=trellis   -t .../ova3d-model-trellis .
#   docker build --build-arg MODEL=triposr   -t .../ova3d-model-triposr .
#   docker build --build-arg MODEL=meshtools -t .../ova3d-meshtools .
# Pin MODEL_REF to a reviewed commit of the upstream open-source repo.
# devel image: TRELLIS compiles CUDA extensions (spconv, nvdiffrast, kaolin) at build time.
FROM nvidia/cuda:12.4.1-cudnn-devel-ubuntu22.04

ARG MODEL=trellis
ARG TRELLIS_REF=main
ARG TRIPOSR_REF=main
ENV DEBIAN_FRONTEND=noninteractive PYTHONUNBUFFERED=1 OVA3D_MODEL=${MODEL} PIP_NO_CACHE_DIR=1

RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3.11-venv python3-pip git libegl1 libgl1 libgomp1 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && python3.11 -m venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH

COPY requirements.txt /app/requirements.txt
RUN pip install -r /app/requirements.txt

# Upstream model code + weights (MIT licensed). Weights are baked in so cold starts never
# reach outside Oneova's project at runtime.
RUN if [ "$MODEL" = "trellis" ]; then \
      git clone --recurse-submodules https://github.com/microsoft/TRELLIS /opt/trellis && cd /opt/trellis \
      && git checkout ${TRELLIS_REF} \
      && bash setup.sh --basic --xformers --spconv --kaolin --nvdiffrast --mipgaussian --diffoctreerast; \
    elif [ "$MODEL" = "triposr" ]; then \
      git clone https://github.com/VAST-AI-Research/TripoSR /opt/triposr && cd /opt/triposr && git checkout ${TRIPOSR_REF} \
      && pip install -r requirements.txt; \
    fi
ENV PYTHONPATH=/opt/trellis:/opt/triposr
COPY weights/ /models/

COPY server.py /app/server.py
WORKDIR /app
RUN useradd -u 10001 -m ova && chown -R ova /app
USER ova
ENV PORT=8080 AIP_HTTP_PORT=8080
CMD ["sh", "-c", "uvicorn server:app --host 0.0.0.0 --port ${AIP_HTTP_PORT:-$PORT} --workers 1"]
