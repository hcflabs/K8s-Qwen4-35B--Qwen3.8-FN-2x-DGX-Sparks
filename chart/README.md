# infernix-qwen-sparks chart

Solo Infernix serving of Qwen4-35B-A3B / Qwen3.8-Flash-Next on DGX Sparks. One
chart, an `instances` list; each instance renders one Deployment + Service +
serve ConfigMap on its designated node. Cluster-agnostic — the consumer owns
ingress, secrets and the image tag. See `../ENVS.md` for every value.

## Example values (generic placeholders)

```yaml
image:
  tag: "<pin-hash from scripts/image-tag.sh>"
auth:
  existingSecret: infernix-api-key      # the consumer's API-key Secret
  existingSecretKey: token
instances:
  - name: fast
    family: qwen4-35b
    variant: stock                      # or abliterated
    nodeSelector:
      kubernetes.io/hostname: node-1
    weights:
      hostPath: /models/Qwen4-35B-A3B-Infernix
    serving:                            # overrides servingDefaults
      maxContext: 262144
      kvCapacity: 524288
      maxConcurrency: 8
    memory:                             # derive from infernix-serve --plan
      minAvailGiB: 60
      guardGiB: "3"
  - name: deep
    family: qwen3.8-fn
    variant: stock
    nodeSelector:
      kubernetes.io/hostname: node-2
    weights:
      hostPath: /models/Qwen3.8-Flash-Next-Infernix
    memory:
      minAvailGiB: 20
      guardGiB: "3"
```

## Render / install

```bash
helm lint . -f values.yaml
helm template llm . -f values.yaml      # inspect the rendered instances
helm install llm . -n inference -f values.yaml
# or via scripts/apply.sh (waits for nvidia.com/gpu allocatable first)
```

## Notes

- `memory.minAvailGiB` / `guardGiB` are **required per instance** and must come
  from the engine's `--plan` for that family/variant/plan. `0` disables the guard
  and is unsafe on a Spark (unified-memory exhaustion freezes the node).
- No memory limit on the serving pod (a limit kills the engine during weight load).
- `ingress.hosts` is empty by default; cluster ingress belongs to the consumer.
- Abliterated variants are separate pinned artifacts (`../scripts/weights.env`),
  not derived overlays; the n-gram volume is shared with stock where compatible.