{{/* Chart name */}}
{{- define "infernix.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Fully qualified app name (release + chart), truncated to 63 chars */}}
{{- define "infernix.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "infernix.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "infernix.selectorLabels" -}}
app.kubernetes.io/name: {{ include "infernix.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "infernix.labels" -}}
helm.sh/chart: {{ include "infernix.chart" . }}
{{ include "infernix.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Per-instance name: <fullname>-<instance.name>. Call with (dict "root" $ "inst" $inst) */}}
{{- define "infernix.instanceName" -}}
{{- printf "%s-%s" (include "infernix.fullname" .root) .inst.name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "infernix.instanceSelectorLabels" -}}
{{ include "infernix.selectorLabels" .root }}
app.kubernetes.io/component: {{ .inst.name }}
{{- end -}}

{{- define "infernix.instanceLabels" -}}
{{ include "infernix.labels" .root }}
app.kubernetes.io/component: {{ .inst.name }}
{{- end -}}

{{- define "infernix.authSecretName" -}}
{{- if .Values.auth.existingSecret -}}
{{- .Values.auth.existingSecret -}}
{{- else -}}
{{- include "infernix.fullname" . -}}-auth
{{- end -}}
{{- end -}}

{{/* Merged serving plan (servingDefaults <- instance.serving), as YAML. */}}
{{- define "infernix.serving" -}}
{{- mergeOverwrite (deepCopy .root.Values.servingDefaults) (.inst.serving | default dict) | toYaml -}}
{{- end -}}

{{/* Resolved artifact/n-gram/servedName for an instance, as YAML. */}}
{{- define "infernix.model" -}}
{{- $fam := index .root.Values.models .inst.family -}}
{{- $var := index $fam .inst.variant -}}
{{- dict "artifact" $var.artifact "ngram" $var.ngram "servedName" (.inst.servedName | default $fam.servedName) | toYaml -}}
{{- end -}}

{{/* Render the serving plan as the engine's TOML config (dashed option keys). */}}
{{- define "infernix.configToml" -}}
{{- $s := include "infernix.serving" . | fromYaml -}}
{{- $lines := list -}}
{{- range $k, $v := $s -}}
{{- $opt := regexReplaceAll "([A-Z])" $k "-${1}" | lower -}}
{{- $val := "" -}}
{{- if kindIs "bool" $v -}}
{{- $val = printf "%t" $v -}}
{{- else if kindIs "string" $v -}}
{{- $val = printf "%q" $v -}}
{{- else -}}
{{- $f := float64 $v -}}
{{- if eq $f (round $f 0) -}}
{{- $val = printf "%.0f" $f -}}
{{- else -}}
{{- $val = printf "%v" $f -}}
{{- end -}}
{{- end -}}
{{- $lines = append $lines (printf "%s = %s" $opt $val) -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end -}}

{{/* Pod spec for one solo instance. Call with (dict "root" $ "inst" $inst). */}}
{{- define "infernix.podSpec" -}}
{{- $root := .root -}}
{{- $inst := .inst -}}
{{- $model := include "infernix.model" . | fromYaml -}}
{{- $env := mergeOverwrite (deepCopy $root.Values.engineEnvDefaults) ($inst.engineEnv | default dict) -}}
{{- $mem := $inst.memory | default dict -}}
{{- with $root.Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
runtimeClassName: {{ $root.Values.runtimeClassName }}
nodeSelector:
  {{- toYaml $inst.nodeSelector | nindent 2 }}
tolerations:
  - key: nvidia.com/gpu
    operator: Exists
    effect: NoSchedule
containers:
  - name: infernix
    image: "{{ $root.Values.image.repository }}:{{ $root.Values.image.tag }}{{- with $root.Values.image.digest }}@{{ . }}{{- end }}"
    imagePullPolicy: {{ $root.Values.image.pullPolicy }}
    command: ["/bin/bash", "/config/serve.sh"]
    env:
      - name: INFERNIX_MODEL_FILE
        value: "/models/{{ $model.artifact }}"
      - name: INFERNIX_NGRAM_FILE
        value: "/models/{{ $model.ngram }}"
      - name: INFERNIX_SERVED_NAME
        value: {{ $model.servedName | quote }}
      - name: INFERNIX_API_PORT
        value: {{ $root.Values.service.port | quote }}
      - name: INFERNIX_CONFIG_FILE
        value: /config/serve.toml
      - name: INFERNIX_EXTRA_ARGS
        value: {{ $inst.extraArgs | default "" | quote }}
      - name: INFERNIX_API_KEY
        valueFrom:
          secretKeyRef:
            name: {{ include "infernix.authSecretName" $root }}
            key: {{ $root.Values.auth.existingSecretKey }}
      - name: INFERNIX_MIN_AVAIL_GIB
        value: {{ $mem.minAvailGiB | default 0 | quote }}
      - name: INFERNIX_MIN_AVAIL_WAIT_S
        value: {{ $mem.minAvailWaitS | default 120 | quote }}
      - name: INFERNIX_MEMGUARD_GIB
        value: {{ $mem.guardGiB | default "0" | quote }}
      - name: INFERNIX_MEMGUARD_HOLD_S
        value: {{ $mem.guardHoldS | default "4" | quote }}
      - name: INFERNIX_MEMGUARD_HARD_GIB
        value: {{ $mem.guardHardGiB | default "1" | quote }}
      {{- range $k, $v := $env }}
      - name: {{ $k }}
        value: {{ $v | quote }}
      {{- end }}
      {{- with $inst.extraEnv }}
      {{- toYaml . | nindent 6 }}
      {{- end }}
    ports:
      - name: http
        containerPort: {{ $root.Values.service.port }}
    volumeMounts:
      - name: models
        mountPath: /models
      - name: config
        mountPath: /config
        readOnly: true
      - name: cache
        mountPath: /cache
      - name: dshm
        mountPath: /dev/shm
    resources:
      {{- toYaml $root.Values.resources | nindent 6 }}
    startupProbe:
      httpGet:
        path: /health
        port: http
      {{- toYaml $root.Values.probes.startup | nindent 6 }}
    livenessProbe:
      httpGet:
        path: /health
        port: http
      {{- toYaml $root.Values.probes.liveness | nindent 6 }}
    readinessProbe:
      httpGet:
        path: /health
        port: http
      {{- toYaml $root.Values.probes.readiness | nindent 6 }}
volumes:
  - name: models
    hostPath:
      path: {{ $inst.weights.hostPath }}
      type: Directory
  - name: config
    configMap:
      name: {{ include "infernix.instanceName" . }}-serve
  - name: cache
    emptyDir: {}
  - name: dshm
    emptyDir:
      medium: Memory
      sizeLimit: {{ $root.Values.shm.sizeLimit }}
{{- end -}}