#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> Building Marker Docker image..."
docker build -t marker-local:latest "${SCRIPT_DIR}"

echo "==> Pulling OCR-D Docker image..."
docker pull ocrd/all:maximum

echo "==> Setup complete. You can now run: ./run.sh"
