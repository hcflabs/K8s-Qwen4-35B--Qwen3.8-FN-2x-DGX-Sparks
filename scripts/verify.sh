#!/usr/bin/env bash
# Read-only artifact completeness check. SSHes to each node and checks that every
# pinned file for one (family, variant) exists under <models-dir>/<name> with the
# exact size (and sha256 with --verify-sha). Names any missing/incomplete file.
#
# Usage: scripts/verify.sh --models-dir DIR --family F [--variant V] [--name NAME]
#                          [--verify-sha] user@host [user@host ...]
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEIGHTS="${ROOT_DIR}/scripts/weights.tsv"

MODELS_DIR=""; FAMILY=""; VARIANT="stock"; NAME=""; VERIFY_SHA=0; HOSTS=()
usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --models-dir) MODELS_DIR="${2:?}"; shift 2 ;;
    --family) FAMILY="${2:?}"; shift 2 ;;
    --variant) VARIANT="${2:?}"; shift 2 ;;
    --name) NAME="${2:?}"; shift 2 ;;
    --verify-sha) VERIFY_SHA=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) HOSTS+=("$1"); shift ;;
  esac
done
[[ -n "${MODELS_DIR}" && -n "${FAMILY}" ]] || { echo "error: --models-dir and --family required" >&2; exit 2; }
[[ ${#HOSTS[@]} -ge 1 ]] || { echo "error: give at least one user@host" >&2; exit 2; }
NAME="${NAME:-${FAMILY}-${VARIANT}}"
ROWS="$(awk -F'\t' -v f="${FAMILY}" -v v="${VARIANT}" '!/^#/ && NF>=8 && $1==f && $2==v {print $3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8}' "${WEIGHTS}")"
[[ -n "${ROWS}" ]] || { echo "error: no pins for ${FAMILY}/${VARIANT}" >&2; exit 2; }
ROOT="${MODELS_DIR%/}/${NAME}"

remote_check() {
  cat <<REMOTE
set -euo pipefail
H=\$(hostname); bad=0
while IFS=\$(printf '\\t') read -r repo rev fname size sha role; do
  [ -n "\$repo" ] || continue
  f='${ROOT}/'"\$fname"
  if [ ! -f "\$f" ]; then echo "[\$H] MISSING \$fname"; bad=1; continue; fi
  sz=\$(stat -L -c %s "\$f" 2>/dev/null || echo 0)
  if [ "\$sz" != "\$size" ]; then echo "[\$H] INCOMPLETE \$fname (\$sz != \$size bytes)"; bad=1; continue; fi
  if [ '${VERIFY_SHA}' = 1 ]; then
    if [ "\$(sha256sum "\$f" | cut -d' ' -f1)" != "\$sha" ]; then echo "[\$H] SHA-MISMATCH \$fname"; bad=1; continue; fi
  fi
  echo "[\$H] OK \$fname (\$sz bytes)"
done <<'WEIGHTS'
${ROWS}
WEIGHTS
[ "\$bad" = 0 ] && echo "[\$H] ${FAMILY}/${VARIANT} complete in ${ROOT}" || { echo "[\$H] ${FAMILY}/${VARIANT} INCOMPLETE" >&2; exit 1; }
REMOTE
}

rc=0
for h in "${HOSTS[@]}"; do
  echo "--- ${h} ---"
  remote_check | ssh -o BatchMode=yes -o ConnectTimeout=10 "${h}" 'bash -s' 2>&1 | sed "s|^|${h}: |" || rc=1
done
exit "${rc}"