# K8s-Qwen4-35B--Qwen3.8-FN-2x-DGX-Sparks

Generic, cluster-agnostic Helm chart + helper scripts for serving **Qwen4-35B-A3B**
and **Qwen3.8-Flash-Next** on NVIDIA DGX Sparks (GB10, `sm_121a`, arm64) with the
[Infernix](https://github.com/eugene-kamenev/Infernix-dgx-spark-gb10) engine
(KI-Gilde fork). Each model runs **solo on one node** — no tensor parallelism, no
fabric, no rank pairing. One chart, an `instances` list, one Deployment + Service
per instance.

This repo is the **generic implementation**. A consumer repo
owns the cluster-specific install: the pinned `HelmChart` values, the ingress
(hostnames, Traefik, TLS), secrets and the localization wrappers around these
scripts. Nothing here hardcodes a cluster's hosts, addresses or credentials.

## Layout

| Path | Purpose |
| --- | --- |
| `chart/` | Helm chart: `instances[]` -> solo Deployment + Service + serve ConfigMap |
| `chart/files/serve.sh` | engine entrypoint: artifact resolution, memory guards, `infernix-serve` launch |
| `engine/Dockerfile` | arm64 `sm_121a` engine image build (upstream's is untested; this one is owned here) |
| `scripts/image.env`, `image-tag.sh`, `build-image.sh` | pinned engine image build on a Spark, push to GHCR, import to k3s |
| `scripts/weights.env`, `prepare-model.sh` | pinned `.infernix` artifact + n-gram downloads per `(family, variant)` |
| `scripts/verify.sh`, `smoke.sh`, `apply.sh` | artifact completeness, serving smoke, chart install |
| `SYNC.md` | upstream engine + artifact pins |
| `ENVS.md` | every chart value / env / engine flag mapped |
| `NOTICE`, `CREDITS.md` | licenses and artifact attributions |

## Models and variants

Each instance selects a `family` (`qwen4-35b` | `qwen3.8-fn`) and a `variant`
(`stock` | `abliterated`). Abliterated variants are **separate published
artifacts**, not derived overlays — `prepare-model.sh` downloads the pinned
artifact for the pair and `serve.sh` loads it. The n-gram volume is shared with
stock where compatible. See `scripts/weights.env` for the pins and `ENVS.md` for
the serving plan.

## Quick start (generic)

```bash
# 1. Build + publish the engine image on a Spark (arm64, CUDA 13, sm_121a)
scripts/build-image.sh --push --import user@node-1 user@node-2 user@build-host

# 2. Stage artifacts on the target nodes
HF_TOKEN=... scripts/prepare-model.sh --models-dir /models \
  --family qwen4-35b --variant stock user@node-1

# 3. Install the chart with your instances
scripts/apply.sh -n inference -f my-values.yaml
```

A consumer repo wraps steps 2–3 with inventory-derived hosts and secrets; see its
`scripts/<name>/` wrappers. The chart's ingress is left disabled by default —
cluster ingress (hostnames, Traefik, TLS) belongs to the consumer.

## Safety

A Spark that exhausts unified memory **freezes outright** (no OOM kill, no journal
entry). `serve.sh` carries a start-floor wait and a runtime memory guard; the host
watchdog/sysctl hardening is the consumer's responsibility. Never set a memory
limit on a serving pod. GPUs are exclusive: one instance per node, one GPU each.