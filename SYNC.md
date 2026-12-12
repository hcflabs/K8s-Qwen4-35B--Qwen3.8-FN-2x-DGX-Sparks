# Upstream sync

This repo is the generic implementation; it pins an upstream engine and model
artifacts. Exact revisions are locked at the noted tasks.

## Engine

- **Source:** upstream `eugene-kamenev/Infernix-dgx-spark-gb10` (single-GPU
  C++20/CUDA engine for GB10 `sm_121a`) + the three KI-Gilde production fixes as
  `engine/patches/*.patch`.
- **Pinned ref:** `main` @ `67173a20482fcac35374b61663d62b29f1fd7ddb` (2026-12-12),
  which includes `6d602c9d` (native Qwen4 tiktoken tokenizer) required by the
  FastQ-RHT16 artifact. Supports FastQ-RHT16 (Qwen4-35B) and FP4-Local
  (Qwen3.8-FN). Recorded in `scripts/image.env`.
- **Patches (KI-Gilde fixes, verified `git apply --check` clean on the pin):**
  0001 tool-call decoder errors fail the request not the engine; 0002
  `reasoning_effort: off`/`none` disables thinking; 0003 image prefixes cache
  without a client breakpoint. The fork HEAD itself was rejected: it diverged at
  `90a49a5a` (Dec 4) and lacks `6d602c9d` (Dec 8), so it cannot load the current
  artifact.
- **Base image:** `nvidia/cuda:13.4.2-devel-ubuntu26.04` (build) ->
  `nvidia/cuda:13.4.2-runtime-ubuntu26.04` (runtime), adapted from the fork's
  production Dockerfile; the runtime carries bash + awk for `serve.sh`.
- **Image:** upstream publishes none; this repo builds
  `ghcr.io/hcflabs/infernix-gb10:<pin-hash>` from `engine/Dockerfile`
  (`scripts/build-image.sh`). The tag is `scripts/image-tag.sh`'s hash of the
  pins + build context; CI checks chart `image.tag` matches.

## Model artifacts

Pinned per `(family, variant)` in `scripts/weights.env` (_TBD at task 3.1_):

| family | variant | source | quant |
| --- | --- | --- | --- |
| qwen4-35b | stock | `eugene-kamenev/Qwen4-35B-A3B-NVFP4-FastQ-RHT16-Infernix` | FastQ-RHT16 |
| qwen4-35b | abliterated | `rororova/DGX-Spark-Qwen4-35B-A3B-Uncensored-Fastest` (verify) | FastQ-RHT16 |
| qwen3.8-fn | stock | `eugene-kamenev/Qwen3.8-Flash-Next-NVIDIA-FP4-Local-Infernix-FastQ` | FP4-Local |
| qwen3.8-fn | abliterated | `wallawalla47/Huihui-Qwen3.8-Flash-Next-abliterated-FP4-Local-Infernix` | FP4-Local |

Abliterated FN shares the stock NVIDIA FP4-Local n-gram volume. Revisions, file
sizes, gating and n-gram pairing are verified at task 3.1.

## What is owned here vs upstream

| Path | Origin |
| --- | --- |
| `chart/`, `scripts/`, `engine/Dockerfile` | owned here (generic implementation) |
| engine source | KI-Gilde fork, fetched at the pinned ref by the image build |
| `.infernix` artifacts | published HF repos, fetched by `prepare-model.sh` at pinned revs |