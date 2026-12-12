# ENVS.md — chart values, env and engine flags

Every chart value, the env it sets on the serving pod, and the `infernix-serve`
flag or `INFERNIX_*` variable it reaches. The serving plan is rendered as a TOML
config (`serve.toml`, keys are dashed long-option names) mounted at
`/config/serve.toml`; `serve.sh` passes `--config` plus the artifact, n-gram,
model-id, host, port and api-key on the command line.

## Image and scheduling

| Value | Reaches | Notes |
| --- | --- | --- |
| `image.repository` / `image.tag` / `image.digest` | container image | tag = `scripts/image-tag.sh` pin-hash; CI checks it matches |
| `image.pullPolicy`, `imagePullSecrets` | pod spec | |
| `runtimeClassName` | `runtimeClassName: nvidia` | GPU pods need the nvidia runtime |
| `instances[].nodeSelector` | pod `nodeSelector` | pins the instance to its node |
| `instances[].weights.hostPath` | `hostPath` volume mounted at `/models` | filled by `prepare-model.sh` |
| `resources` | pod resources | request memory, **no memory limit**, `nvidia.com/gpu: 1` |
| `shm.sizeLimit` | `/dev/shm` emptyDir (Memory) | |
| `probes.startup/liveness/readiness` | httpGet `/health` | `/health` is unauthenticated |
| `podAnnotations` | pod annotations | |

## Model selection

| Value | Env | Flag |
| --- | --- | --- |
| `instances[].family` + `variant` → `models.<family>.<variant>.artifact` | `INFERNIX_MODEL_FILE` (`/models/<artifact>`) | first positional arg |
| `models.<family>.<variant>.ngram` | `INFERNIX_NGRAM_FILE` (`/models/<ngram>`) | `--ngram-volume` |
| `models.<family>.servedName` (or `instances[].servedName`) | `INFERNIX_SERVED_NAME` | `--model-id` |
| `service.port` | `INFERNIX_API_PORT` | `--port` (host is `0.0.0.0`) |

## Serving plan (`servingDefaults` <- `instances[].serving`)

Rendered into `serve.toml`. The chart key is camelCase; the TOML key is the
engine's dashed option name.

| Chart key | TOML / flag | Chart key | TOML / flag |
| --- | --- | --- | --- |
| `maxContext` | `max-context` | `ngramCacheMib` | `ngram-cache-mib` |
| `kvCapacity` | `kv-capacity` | `ngramResidency` | `ngram-residency` |
| `kvDtype` | `kv-dtype` | `ngramDraftTokens` | `ngram-draft-tokens` |
| `maxConcurrency` | `max-concurrency` | `ngramMinMatch` | `ngram-min-match` |
| `maxPendingRequests` | `max-pending-requests` | `spec` | `spec` |
| `pendingTimeoutMs` | `pending-timeout-ms` | `draftTokens` | `draft-tokens` |
| `prefillChunk` | `prefill-chunk` | `lmHeadDraft` | `lm-head-draft` |
| `defaultMaxTokens` | `default-max-tokens` | `expertA4Activations` | `expert-a4-activations` |
| `hostContextMib` | `host-context-mib` | `vision` | `vision` |
| `temperature` | `temperature` | `preserveThinking` | `preserve-thinking` |
| `topP` | `top-p` | `restoreToolReasoning` | `restore-tool-reasoning` |
| `topK` | `top-k` | `reasoningEffort` | `reasoning-effort` |
| `minP` | `min-p` | `reasoningLoop` | `reasoning-loop` |
| `prefixCacheFile` | `prefix-cache-file` | `tolerantToolCalls` | `tolerant-tool-calls` |
| `prefixCacheSaveMins` | `prefix-cache-save-mins` | | |

`instances[].extraArgs` → `INFERNIX_EXTRA_ARGS`, appended to the command line
(command-line options override the config file).

## Engine env (`engineEnvDefaults` <- `instances[].engineEnv`)

Not config options — set as pod env directly.

| Env | Meaning |
| --- | --- |
| `INFERNIX_EXPERTS_ON_GPU` | routed experts on GPU (1) vs pinned host RAM (0) |
| `INFERNIX_DRAFT_EXPERT_PRUNE` | draft expert pruning fraction |
| `INFERNIX_TMP_NGRAM_PARALLEL_GATHER` | parallel n-gram gather (1) |
| `INFERNIX_TMP_DECODE_SHARE` | decode share beside a long prefill (0..1) |

`instances[].extraEnv` (list of `{name, value}`) adds arbitrary pod env.

## Memory guards (`instances[].memory`, enforced by serve.sh)

A Spark that exhausts unified memory freezes outright. These are wrapper guards
around the engine, not engine flags. Derive the floors from `infernix-serve
--plan` for the instance's family/variant/plan; `0` disables a guard (unsafe).

| Value | Env | Behavior |
| --- | --- | --- |
| `minAvailGiB` | `INFERNIX_MIN_AVAIL_GIB` | refuse to start below this MemAvailable |
| `minAvailWaitS` | `INFERNIX_MIN_AVAIL_WAIT_S` | how long to wait for the floor |
| `guardGiB` | `INFERNIX_MEMGUARD_GIB` | kill engine if MemAvailable stays below |
| `guardHoldS` | `INFERNIX_MEMGUARD_HOLD_S` | how long below guardGiB before kill |
| `guardHardGiB` | `INFERNIX_MEMGUARD_HARD_GIB` | kill if below this twice in a row |

`INFERNIX_CHECK_ALL=1` prints the launch command and exits (no launch).
`INFERNIX_BINARY` overrides the `infernix-serve` path (default: on PATH).

## Auth

| Value | Env | Flag |
| --- | --- | --- |
| `auth.existingSecret` + `auth.existingSecretKey` | `INFERNIX_API_KEY` (secretKeyRef) | `--api-key` |
| `auth.apiKey` (only if no existingSecret) | creates a Secret with key `existingSecretKey` | |

Infernix is **single-key**: one bearer / `x-api-key` value, exact match. `/health`
and CORS preflight stay open. Multi-credential/guest access is a cluster ingress
concern owned by the consumer, not this chart.

## Ingress (optional, consumer-owned)

`ingress.hosts` is empty by default — the chart renders no ingress. Cluster
ingress (hostnames, Traefik class, wildcard TLS) belongs to the consumer's own
manifest. If used, each `ingress.hosts[]` entry is `{host, instance}` routing to
that instance's Service.