#!/usr/bin/env bash
# Wait for nvidia.com/gpu to be allocatable, then install/upgrade the serving
# chart. Cluster-agnostic: namespace, release and values come from flags. Does
# NOT install or modify the NVIDIA device plugin (the consumer manages it).
#
# Usage: scripts/apply.sh [-n NAMESPACE] [-r RELEASE] [-f values.yaml]...
#                         [--chart REF] [--version V] [--dry-run]
#   --chart   chart path or OCI ref (default: ./chart in this repo)
# Env: KUBECONFIG / kube context as usual; GPU_WAIT_SECONDS (default 300)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="inference"
RELEASE="infernix"
CHART="${HERE}/../chart"
VERSION=()
VALUES=()
DRY=0
GPU_WAIT_SECONDS="${GPU_WAIT_SECONDS:-300}"

usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n) NAMESPACE="${2:?}"; shift 2 ;;
    -r) RELEASE="${2:?}"; shift 2 ;;
    -f) VALUES+=(-f "${2:?}"); shift 2 ;;
    --chart) CHART="${2:?}"; shift 2 ;;
    --version) VERSION=(--version "${2:?}"); shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

echo "==> waiting for nvidia.com/gpu allocatable (<= ${GPU_WAIT_SECONDS}s)"
deadline=$(( SECONDS + GPU_WAIT_SECONDS ))
until kubectl get nodes -o json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
ok=any(int(n.get("status",{}).get("allocatable",{}).get("nvidia.com/gpu","0"))>0 for n in d.get("items",[]))
sys.exit(0 if ok else 1)'; do
  if (( SECONDS >= deadline )); then
    echo "error: no node advertises nvidia.com/gpu after ${GPU_WAIT_SECONDS}s; install the device plugin first" >&2
    exit 1
  fi
  sleep 5
done
echo "==> GPU advertised"

args=(upgrade --install "${RELEASE}" "${CHART}" --namespace "${NAMESPACE}" --create-namespace)
[[ ${#VALUES[@]} -eq 0 ]] || args+=("${VALUES[@]}")
[[ ${#VERSION[@]} -eq 0 ]] || args+=("${VERSION[@]}")
[[ "${DRY}" -eq 0 ]] || args+=(--dry-run)
echo "==> helm ${args[*]}"
helm "${args[@]}"