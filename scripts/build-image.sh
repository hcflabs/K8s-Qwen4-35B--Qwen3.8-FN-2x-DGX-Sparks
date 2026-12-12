#!/usr/bin/env bash
# Build the Infernix engine image on an arm64 host with Docker (usually a Spark),
# then push it to a registry and/or import it into k3s's containerd on the GPU
# nodes. Run from your workstation; the build host is reached over SSH.
#
# The build host clones upstream at ENGINE_REF (scripts/image.env), applies
# engine/patches/*.patch (the three KI-Gilde fixes), and builds engine/Dockerfile
# (CUDA 13.4, sm_121a). No GPU is needed to build, but a loaded Spark can freeze
# (unified memory), so a MIN_AVAIL_GIB guard refuses the build on a busy node.
#
# Usage: scripts/build-image.sh [options] user@build-host
#   --push              push to IMAGE_REPOSITORY as scripts/image-tag.sh's tag.
#                       Needs GHCR_TOKEN (write:packages) via stdin, GHCR_USER.
#   --import user@host  docker save | k3s ctr images import on that node (repeat)
#   --rebuild           docker build --no-cache
#   --dry-run           print the plan and stop
#   -h, --help
# Env: MIN_AVAIL_GIB (default 40) build-host memory floor; FORCE=1 skips the check.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/image.env
source "${ROOT}/scripts/image.env"

PUSH=0
REBUILD=0
DRY=0
IMPORTS=()
BUILD_HOST=""
MIN_AVAIL_GIB="${MIN_AVAIL_GIB:-40}"

usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --push) PUSH=1; shift ;;
    --import) IMPORTS+=("${2:?--import needs user@host}"); shift 2 ;;
    --rebuild) REBUILD=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) [[ -z "${BUILD_HOST}" ]] || { echo "one build host only" >&2; exit 2; }; BUILD_HOST="$1"; shift ;;
  esac
done
[[ -n "${BUILD_HOST}" ]] || { echo "error: give the build host (user@host)" >&2; usage >&2; exit 2; }
[[ "${PUSH}" -eq 1 || ${#IMPORTS[@]} -gt 0 ]] || echo "note: neither --push nor --import: the image stays on ${BUILD_HOST} only" >&2

HASH="$("${ROOT}/scripts/image-tag.sh" --hash)"
TAG="${TAG_BASE}-${HASH}"
IMAGE="${IMAGE_REPOSITORY}:${TAG}"
GHCR_USER="${GHCR_USER:-$(echo "${IMAGE_REPOSITORY#ghcr.io/}" | cut -d/ -f1)}"
NPATCH="$(find "${ROOT}/engine/patches" -name '*.patch' | wc -l | tr -d ' ')"

echo "image:       ${IMAGE}"
echo "pins:        upstream ${ENGINE_REF:0:12}, CUDA arch ${CUDA_ARCH}, ${BASE_IMAGE_DEVEL}"
echo "patches:     ${NPATCH} KI-Gilde fixes"
echo "build host:  ${BUILD_HOST}"
echo "push:        $([[ "${PUSH}" -eq 1 ]] && echo yes || echo no)"
echo "import into: ${IMPORTS[*]:-none}"
[[ "${DRY}" -eq 0 ]] || exit 0
if [[ "${PUSH}" -eq 1 && -z "${GHCR_TOKEN:-}" ]]; then
  echo "error: --push needs GHCR_TOKEN (a token with write:packages)" >&2
  exit 2
fi

ssh_q() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$@"; }

if [[ "${FORCE:-0}" != 1 ]]; then
  avail="$(ssh_q "${BUILD_HOST}" "awk '/^MemAvailable:/ {printf \"%d\", \$2 / 1048576}' /proc/meminfo")"
  if (( avail < MIN_AVAIL_GIB )); then
    echo "error: ${BUILD_HOST} has ${avail} GiB available, ${MIN_AVAIL_GIB} GiB wanted for the build." >&2
    echo "       Stop the model it serves first (a build on a loaded Spark can freeze it), or FORCE=1." >&2
    exit 1
  fi
fi

CTX="\$HOME/.cache/infernix-image-build/${HASH}"
echo "==> copying Dockerfile + patches to ${BUILD_HOST}:${CTX}"
ssh_q "${BUILD_HOST}" "rm -rf ${CTX} && mkdir -p ${CTX}"
tar -C "${ROOT}" -cf - engine/Dockerfile engine/patches |
  ssh_q "${BUILD_HOST}" "tar -C ${CTX} -xf -"

nocache=""
[[ "${REBUILD}" -eq 0 ]] || nocache="--no-cache"
echo "==> fetching upstream ${ENGINE_REF:0:12}, applying ${NPATCH} patches, building ${IMAGE}"
ssh_q "${BUILD_HOST}" "set -e
  have=\$(docker image inspect -f '{{index .Config.Labels \"infernix.patches\"}}' '${IMAGE}' 2>/dev/null || true)
  if [ '${REBUILD}' = 0 ] && [ \"\$have\" = '${HASH}' ]; then echo 'already built'; exit 0; fi
  rm -rf ${CTX}/src && mkdir -p ${CTX}/src
  git init -q ${CTX}/src && cd ${CTX}/src
  git remote add origin '${ENGINE_REPO}'
  git fetch -q --depth 1 origin '${ENGINE_REF}' && git checkout -q --detach FETCH_HEAD
  test \"\$(git rev-parse HEAD)\" = '${ENGINE_REF}'
  for p in ${CTX}/engine/patches/*.patch; do
    [ -e \"\$p\" ] || continue
    git apply --check \"\$p\" && git apply \"\$p\" || { echo \"patch failed: \$p\" >&2; exit 1; }
  done
  cp ${CTX}/engine/Dockerfile ${CTX}/src/Dockerfile
  docker image inspect '${BASE_IMAGE_DEVEL}' >/dev/null 2>&1 || docker pull '${BASE_IMAGE_DEVEL}'
  docker build ${nocache} -t '${IMAGE}' -f ${CTX}/src/Dockerfile \
    --build-arg INFERNIX_CUDA_ARCH='${CUDA_ARCH}' \
    --label infernix.patches='${HASH}' \
    --label org.opencontainers.image.source=https://github.com/hcflabs/K8s-Qwen4-35B--Qwen3.8-FN-2x-DGX-Sparks \
    ${CTX}/src
  [ \"\$(docker image inspect -f '{{index .Config.Labels \"infernix.patches\"}}' '${IMAGE}')\" = '${HASH}' ]
  rm -rf ${CTX}"

if [[ "${PUSH}" -eq 1 ]]; then
  echo "==> pushing ${IMAGE}"
  printf '%s\n' "${GHCR_TOKEN}" | ssh_q "${BUILD_HOST}" "set -e
    d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT
    DOCKER_CONFIG=\$d docker login '${IMAGE_REPOSITORY%%/*}' -u '${GHCR_USER}' --password-stdin >/dev/null
    DOCKER_CONFIG=\$d docker push '${IMAGE}'
    docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' '${IMAGE}' | grep -m1 '^${IMAGE_REPOSITORY}@' | cut -d@ -f2"
fi

for h in "${IMPORTS[@]}"; do
  echo "==> importing ${IMAGE} into k3s containerd on ${h}"
  if [[ "${h}" == "${BUILD_HOST}" ]]; then
    ssh_q "${h}" "docker save '${IMAGE}' | sudo k3s ctr -n k8s.io images import -"
  else
    ssh_q "${BUILD_HOST}" "docker save '${IMAGE}'" | ssh_q "${h}" "sudo k3s ctr -n k8s.io images import -"
  fi
  ssh_q "${h}" "sudo k3s crictl images | grep -q '${TAG}'" || { echo "error: ${h} does not list ${TAG}" >&2; exit 1; }
done

echo "done: ${IMAGE}"
echo "chart: image.repository=${IMAGE_REPOSITORY} image.tag=${TAG} (imported images need pullPolicy IfNotPresent, the default)"