# Credits

## Engine

- **Infernix / NInfer** — Eugene Kamenev (`eugene-kamenev/Infernix-dgx-spark-gb10`),
  grown from Infernix (Wallawalla47) and NInfer (Neroued). From-scratch C++20/CUDA
  single-GPU engine retuned for DGX Spark GB10 (`sm_121a`).
- **KI-Gilde fork** — production fixes: tool-call decoder resilience,
  `reasoning_effort: off` for Qwen4, image-prefix caching without a client
  breakpoint.

## Models and artifacts

- **Qwen4-35B-A3B** — Qwen team. NVFP4 quantization: RadixArk. FastQ-RHT16
  Infernix conversion: `eugene-kamenev/Qwen4-35B-A3B-NVFP4-FastQ-RHT16-Infernix`.
- **Qwen3.8-Flash-Next** — Qwen team. NVIDIA FP4-Local checkpoint; FastQ-RHT16
  Infernix conversion:
  `eugene-kamenev/Qwen3.8-Flash-Next-NVIDIA-FP4-Local-Infernix-FastQ`.
- **Abliterated Qwen3.8-Flash-Next** — Huihui (abliteration), edp1096 (FP4-Local
  transfer), wallawalla47 (Infernix conversion):
  `wallawalla47/Huihui-Qwen3.8-Flash-Next-abliterated-FP4-Local-Infernix`.
- **Abliterated Qwen4-35B-A3B** — OpenUncensored / rororova (Spark-ready Fastest
  build): `rororova/DGX-Spark-Qwen4-35B-A3B-Uncensored-Fastest` (pin verified at
  task 3.1).

## Pattern

- The generic-repo / consumer-repo split and the helper-script conventions mirror
  `hcflabs/K8s-DeepSeek-v4.1-Flash-1017-2x-DGX-Sparks` (TensorFold dsv41).