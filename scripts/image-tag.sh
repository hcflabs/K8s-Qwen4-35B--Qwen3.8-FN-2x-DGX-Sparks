#!/usr/bin/env bash
# Print the engine image tag for this checkout: <TAG_BASE>-<hash>. The hash covers
# engine/patches/*.patch, engine/Dockerfile and the pins in scripts/image.env, in
# that order (mirrors the dsv41 sibling's image_hash convention).
#
# Usage: scripts/image-tag.sh [--hash]   (--hash prints the hash only)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/image.env
source "${ROOT}/scripts/image.env"
sha() { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi; }
hash="$(
  cd "${ROOT}"
  export LC_ALL=C
  cat engine/patches/*.patch 2>/dev/null || true
  cat engine/Dockerfile
  echo "${ENGINE_REPO} ${ENGINE_REF} ${CUDA_ARCH} ${BASE_IMAGE_DEVEL} ${BASE_IMAGE_RUNTIME}"
)"
hash="$(printf '%s\n' "${hash}" | sha | cut -c1-12)"
if [[ "${1:-}" == "--hash" ]]; then echo "${hash}"; else echo "${TAG_BASE}-${hash}"; fi