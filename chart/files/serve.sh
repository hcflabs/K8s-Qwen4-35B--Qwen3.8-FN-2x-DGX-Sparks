#!/usr/bin/env bash
# ============================================================================
# serve.sh - Kubernetes entrypoint for solo Infernix serving on a DGX Spark.
# ============================================================================
# Reads INFERNIX_* env set by the chart, resolves the artifact + n-gram volume,
# carries the unified-memory guards (a Spark that exhausts memory freezes
# outright - no OOM kill, no journal), and execs infernix-serve with the rendered
# TOML config. No tensor parallelism, no fabric, no rank pairing.
#
#   - before launch: wait up to INFERNIX_MIN_AVAIL_WAIT_S for
#     INFERNIX_MIN_AVAIL_GIB available (MemAvailable), else exit (pod restarts);
#   - while it runs: kill the engine when MemAvailable stays under
#     INFERNIX_MEMGUARD_GIB for INFERNIX_MEMGUARD_HOLD_S, or falls under
#     INFERNIX_MEMGUARD_HARD_GIB twice in a row.
#
# INFERNIX_CHECK_ALL=1 prints the command and exits (no launch).
set -euo pipefail

MODEL="${INFERNIX_MODEL_FILE:?INFERNIX_MODEL_FILE must be set}"
NGRAM="${INFERNIX_NGRAM_FILE:?INFERNIX_NGRAM_FILE must be set}"
CONFIG="${INFERNIX_CONFIG_FILE:-/config/serve.toml}"
SERVED_NAME="${INFERNIX_SERVED_NAME:?INFERNIX_SERVED_NAME must be set}"
PORT="${INFERNIX_API_PORT:-8000}"
API_KEY="${INFERNIX_API_KEY:-}"
EXTRA_ARGS="${INFERNIX_EXTRA_ARGS:-}"
MIN_AVAIL_GIB="${INFERNIX_MIN_AVAIL_GIB:-0}"
MIN_AVAIL_WAIT_S="${INFERNIX_MIN_AVAIL_WAIT_S:-120}"
MEMGUARD_GIB="${INFERNIX_MEMGUARD_GIB:-0}"
MEMGUARD_HOLD_S="${INFERNIX_MEMGUARD_HOLD_S:-4}"
MEMGUARD_HARD_GIB="${INFERNIX_MEMGUARD_HARD_GIB:-1}"
DRY_RUN="${INFERNIX_CHECK_ALL:-}"
BINARY="${INFERNIX_BINARY:-infernix-serve}"
unset INFERNIX_API_KEY

log() { echo "[infernix] $(date -u +%T) $*"; }
die() { log "FATAL: $*"; exit 1; }

[[ -s "${MODEL}" ]] || die "no artifact at ${MODEL}: did prepare-model.sh run?"
[[ -s "${NGRAM}" ]] || die "no n-gram volume at ${NGRAM}: did prepare-model.sh run?"
[[ -s "${CONFIG}" ]] || die "no config at ${CONFIG}"
command -v "${BINARY}" >/dev/null 2>&1 || die "no infernix-serve on PATH (${BINARY})"

# MemAvailable in GiB (float).
mem_avail_gib() { awk '/^MemAvailable:/ {printf "%.3f", $2/1048576}' /proc/meminfo; }
# true when $1 < $2 (float compare via awk exit status).
lt() { awk "BEGIN{exit !($1 < $2)}"; }
gt0() { awk "BEGIN{exit !($1 > 0)}"; }

# ── start floor ──
if gt0 "${MIN_AVAIL_GIB}"; then
  waited=0
  while lt "$(mem_avail_gib)" "${MIN_AVAIL_GIB}"; do
    if (( waited >= MIN_AVAIL_WAIT_S )); then
      die "MemAvailable $(mem_avail_gib) GiB < floor ${MIN_AVAIL_GIB} GiB after ${waited}s"
    fi
    log "waiting for memory: $(mem_avail_gib) GiB avail < ${MIN_AVAIL_GIB} GiB (${waited}/${MIN_AVAIL_WAIT_S}s)"
    sleep 5; waited=$((waited + 5))
  done
  log "memory floor met: $(mem_avail_gib) GiB avail >= ${MIN_AVAIL_GIB} GiB"
fi

# ── the command ──
CMD=("${BINARY}" "${MODEL}" --ngram-volume "${NGRAM}" --config "${CONFIG}"
     --model-id "${SERVED_NAME}" --host 0.0.0.0 --port "${PORT}")
[[ -z "${API_KEY}" ]] || CMD+=(--api-key "${API_KEY}")
# shellcheck disable=SC2206 # intentional word-split of operator-supplied args
[[ -z "${EXTRA_ARGS}" ]] || CMD+=(${EXTRA_ARGS})

if [[ -n "${DRY_RUN}" ]]; then
  printf '%q ' "${CMD[@]}"; echo
  exit 0
fi

# ── runtime memory guard ──
guard() {
  local pid="$1" low=0 hard=0 a
  while kill -0 "${pid}" 2>/dev/null; do
    a="$(mem_avail_gib)"
    if gt0 "${MEMGUARD_HARD_GIB}" && lt "${a}" "${MEMGUARD_HARD_GIB}"; then
      hard=$((hard + 1))
      if (( hard >= 2 )); then
        log "memguard HARD: ${a} GiB < ${MEMGUARD_HARD_GIB} GiB twice; killing engine"
        kill -TERM "${pid}" 2>/dev/null || true; return
      fi
    else hard=0; fi
    if gt0 "${MEMGUARD_GIB}" && lt "${a}" "${MEMGUARD_GIB}"; then
      low=$((low + 1))
      if (( low * 2 >= MEMGUARD_HOLD_S )); then
        log "memguard: ${a} GiB < ${MEMGUARD_GIB} GiB for ${MEMGUARD_HOLD_S}s; killing engine"
        kill -TERM "${pid}" 2>/dev/null || true; return
      fi
    else low=0; fi
    sleep 2
  done
}

log "launch: ${CMD[*]}"
"${CMD[@]}" &
ENGINE_PID=$!
GUARD_PID=""
if gt0 "${MEMGUARD_GIB}" || gt0 "${MEMGUARD_HARD_GIB}"; then
  guard "${ENGINE_PID}" &
  GUARD_PID=$!
fi
STATUS=0
wait "${ENGINE_PID}" || STATUS=$?
[[ -z "${GUARD_PID}" ]] || kill "${GUARD_PID}" 2>/dev/null || true
exit "${STATUS}"