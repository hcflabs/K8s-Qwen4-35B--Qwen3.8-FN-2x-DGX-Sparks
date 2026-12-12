#!/usr/bin/env bash
# Host-side artifact downloads. Run from your workstation; SSHes to each node and
# puts the pinned .infernix artifact + n-gram volume for one (family, variant)
# into <models-dir>/<name> on every given host (local disk; the chart mounts it at
# /models). Pins live in scripts/weights.tsv (repo@revision, size, sha256). All
# repos are public; HF_TOKEN is optional (rate limits) and never touches argv.
#
# Resumable: re-running continues partial downloads (hf download) and skips
# finished files. Multi-part artifacts (FN) download every part; serve.sh passes
# the primary file. FN abliterated pulls the shared stock n-gram from its own row.
#
# Usage: scripts/prepare-model.sh --models-dir DIR --family F [--variant V]
#                                 [--name NAME] [--verify-sha] [--dry-run]
#                                 user@host [user@host ...]
#   --models-dir DIR   weights root on each node (REQUIRED, e.g. /data/models)
#   --family F         qwen4-35b | qwen3.8-fn (REQUIRED)
#   --variant V        stock | abliterated (default stock)
#   --name NAME        directory under DIR (default <family>-<variant>); MUST match
#                      the chart instance's weights.hostPath basename
#   --verify-sha       also sha256 every file against weights.tsv (reads the bytes)
#   --dry-run          print what would run on each host and stop
# Env: HF_TOKEN (optional; sent over stdin, never on a command line).
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEIGHTS="${ROOT_DIR}/scripts/weights.tsv"

MODELS_DIR=""
FAMILY=""
VARIANT="stock"
NAME=""
VERIFY_SHA=0
DRY=0
HOSTS=()

usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --models-dir) MODELS_DIR="${2:?}"; shift 2 ;;
    --family) FAMILY="${2:?}"; shift 2 ;;
    --variant) VARIANT="${2:?}"; shift 2 ;;
    --name) NAME="${2:?}"; shift 2 ;;
    --verify-sha) VERIFY_SHA=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) HOSTS+=("$1"); shift ;;
  esac
done

[[ -n "${MODELS_DIR}" ]] || { echo "error: --models-dir is required" >&2; usage >&2; exit 2; }
[[ -n "${FAMILY}" ]] || { echo "error: --family is required" >&2; usage >&2; exit 2; }
[[ ${#HOSTS[@]} -ge 1 ]] || { echo "error: give at least one user@host" >&2; usage >&2; exit 2; }
[[ -f "${WEIGHTS}" ]] || { echo "error: missing ${WEIGHTS}" >&2; exit 2; }
NAME="${NAME:-${FAMILY}-${VARIANT}}"
[[ "${NAME}" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "error: --name is one directory name" >&2; exit 2; }

# Rows for this pair: repo  rev  filename  size  sha256  role
ROWS="$(awk -F'\t' -v f="${FAMILY}" -v v="${VARIANT}" '!/^#/ && NF>=8 && $1==f && $2==v {print $3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8}' "${WEIGHTS}")"
[[ -n "${ROWS}" ]] || { echo "error: no pins for ${FAMILY}/${VARIANT} in weights.tsv" >&2; exit 2; }
NEED="$(awk -F'\t' -v f="${FAMILY}" -v v="${VARIANT}" '!/^#/ && NF>=8 && $1==f && $2==v {s+=$6} END{print s+0}' "${WEIGHTS}")"
ROOT="${MODELS_DIR%/}/${NAME}"

echo "root:     ${ROOT}   (chart instance weights.hostPath)"
echo "pair:     ${FAMILY}/${VARIANT}"
echo "files:    $(printf '%s\n' "${ROWS}" | wc -l | tr -d ' ')   need: $(( NEED / 1073741824 )) GiB"
printf '%s\n' "${ROWS}" | awk -F'\t' '{printf "  %s @%s  %s (%d bytes, %s)\n", $1, substr($2,1,12), $3, $4, $6}'

remote_script() {
  cat <<REMOTE
set -euo pipefail
export HF_HUB_ENABLE_HF_TRANSFER=0
[ -n "\${HF_TOKEN:-}" ] || unset HF_TOKEN
H=\$(hostname)
VENV="\$HOME/.cache/infernix-venv"
if [ ! -x "\$VENV/bin/hf" ]; then
  mkdir -p "\$HOME/.cache"
  python3 -m venv "\$VENV"
  "\$VENV/bin/pip" -q install -U huggingface_hub
fi
HF="\$VENV/bin/hf"
sudo mkdir -p '${ROOT}'
sudo chown "\$(id -u):\$(id -g)" '${ROOT}'
free=\$(df -B1 --output=avail '${ROOT}' | tail -1)
have=\$(du -sb '${ROOT}' | cut -f1)
if [ \$(( free + have )) -lt ${NEED} ]; then
  echo "[\$H] only \$(( free / 1073741824 )) GiB free under ${ROOT}; $(( NEED / 1073741824 )) GiB needed" >&2; exit 1
fi
while IFS=\$(printf '\\t') read -r repo rev fname size sha role; do
  [ -n "\$repo" ] || continue
  echo "[\$H] \$role: \$fname @\${rev:0:12} (resumes)"
  "\$HF" download "\$repo" --revision "\$rev" --local-dir '${ROOT}' --include "\$fname" --max-workers 8 >/dev/null
  f='${ROOT}/'"\$fname"
  sz=\$(stat -L -c %s "\$f" 2>/dev/null || echo 0)
  [ "\$sz" = "\$size" ] || { echo "[\$H] \$f is \$sz bytes, expected \$size: remove it and re-run" >&2; exit 1; }
  if [ '${VERIFY_SHA}' = 1 ]; then
    echo "[\$H] sha256 \$fname"
    [ "\$(sha256sum "\$f" | cut -d' ' -f1)" = "\$sha" ] || { echo "[\$H] \$f sha256 mismatch" >&2; exit 1; }
  fi
done <<'WEIGHTS'
${ROWS}
WEIGHTS
echo "[\$H] done: \$(du -shL '${ROOT}' | cut -f1) in ${ROOT}"
REMOTE
}

if [[ "${DRY}" -eq 1 ]]; then
  for h in "${HOSTS[@]}"; do
    echo "--- would run on ${h} ---"
    remote_script
  done
  exit 0
fi

pids=()
for h in "${HOSTS[@]}"; do
  { printf '%s\n' "${HF_TOKEN:-}"; remote_script; } |
    ssh -o BatchMode=yes -o ConnectTimeout=10 "${h}" 'IFS= read -r HF_TOKEN; export HF_TOKEN; bash -s' 2>&1 |
    sed "s|^|${h}: |" &
  pids+=($!)
done
rc=0
for p in "${pids[@]}"; do wait "${p}" || rc=1; done
[[ "${rc}" -eq 0 ]] && echo "all hosts complete" || echo "one or more hosts failed (re-run to resume)" >&2
exit "${rc}"