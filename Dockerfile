FROM python:3.11-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    libgl1 \
    libglib2.0-0 \
    libsm6 \
    libxext6 \
    libxrender-dev \
    libgomp1 \
    wget \
    && rm -rf /var/lib/apt/lists/*

RUN mkdir -p /opt/llama \
    && wget -qO- https://github.com/ggml-org/llama.cpp/releases/download/b10221/llama-b10221-bin-ubuntu-x64.tar.gz \
    | tar xz -C /opt/llama --strip-components=1 \
    && ln -s /opt/llama/llama-server /usr/local/bin/llama-server

ENV LD_LIBRARY_PATH=/opt/llama:${LD_LIBRARY_PATH}

RUN pip install --no-cache-dir marker-pdf edge-tts

WORKDIR /data

ENTRYPOINT ["marker_single"]
