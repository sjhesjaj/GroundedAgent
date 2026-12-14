# GroundedAgent API image (FastAPI + uvicorn). Local demo / kind use only.
#
#   docker build -t groundedagent-api:dev .
#
# All runtime settings come from environment variables (see .env.example and
# k8s/configmap.yaml); nothing is baked in except safe defaults below.
FROM python:3.12-slim

ARG PIP_INDEX_URL=https://pypi.org/simple
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_INDEX_URL=${PIP_INDEX_URL}

WORKDIR /app

# Dependencies first so code changes reuse this layer.
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .

# Writable state lives under /data (mounted as a volume / PVC).
# LLM_DOTENV="" stops llm_provider from reading a ./.env file inside the image.
ENV AFTERSALES_DATA_DIR=/data \
    AFTERSALES_KB_EMBED_CACHE=/data/embed-cache \
    LLM_DOTENV=""
RUN mkdir -p /data
VOLUME ["/data"]

EXPOSE 8000
CMD ["uvicorn", "api:app", "--host", "0.0.0.0", "--port", "8000"]
