{{/*
Name of the chart's resources: fullnameOverride, or <release>-noodle, or
just the release name when it already contains "noodle". Expects the chart
root context.
*/}}
{{- define "noodle.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := .Values.nameOverride | default .Chart.Name -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Labels the Deployment selects its pods by: the chart's name, the release and
the component, "registry" (the test pod's is "test", so no selector
matches it). Never change them: selectors are immutable, so changing them
breaks upgrades. Expects a dict with "root" and "component".
*/}}
{{- define "noodle.selectorLabels" -}}
app.kubernetes.io/name: {{ .root.Values.nameOverride | default .root.Chart.Name | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/*
Labels of every resource the chart creates. Expects a dict with "root" and
"component" (registry or test).
*/}}
{{- define "noodle.labels" -}}
{{ include "noodle.selectorLabels" . }}
app.kubernetes.io/version: {{ .root.Values.image.tag | default .root.Chart.AppVersion | toString | trunc 63 | trimSuffix "-" | quote }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .root.Chart.Name .root.Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end -}}

{{/*
Image reference: [<registry>/]<repository>:<tag>[@<digest>]. The registry is
global.imageRegistry when set, so one value moves every image to a mirror,
and may carry a path (bento.corp.example/ghcr.io). The tag defaults to the
chart's appVersion. Expects a dict with "root" and "image" (the image's
values).
*/}}
{{- define "noodle.image" -}}
{{- $global := .root.Values.global | default (dict) -}}
{{- $registry := $global.imageRegistry | default .image.registry | default "" | trimSuffix "/" -}}
{{- $reference := .image.repository -}}
{{- if $registry -}}
{{- $reference = printf "%s/%s" $registry $reference -}}
{{- end -}}
{{- $tag := .image.tag | default .root.Chart.AppVersion | toString -}}
{{- if .image.digest -}}
{{- printf "%s:%s@%s" $reference $tag .image.digest -}}
{{- else -}}
{{- printf "%s:%s" $reference $tag -}}
{{- end -}}
{{- end -}}

{{/*
imagePullSecrets of a pod: global.imagePullSecrets and imagePullSecrets,
each entry a name or {name: ...}. Empty when there are none. Expects the
chart root context.
*/}}
{{- define "noodle.imagePullSecrets" -}}
{{- $global := .Values.global | default (dict) -}}
{{- $names := list -}}
{{- range concat ($global.imagePullSecrets | default (list)) (.Values.imagePullSecrets | default (list)) -}}
{{- $name := . -}}
{{- if kindIs "map" . -}}
{{- $name = .name -}}
{{- end -}}
{{- if not (has $name $names) -}}
{{- $names = append $names $name -}}
{{- end -}}
{{- end -}}
{{- with $names }}
imagePullSecrets:
  {{- range . }}
  - name: {{ . | quote }}
  {{- end }}
{{- end -}}
{{- end -}}

{{/*
Name of the Secret the credentials are read from: existingSecret, or the
chart's own. Expects the chart root context.
*/}}
{{- define "noodle.secretName" -}}
{{- .Values.existingSecret | default (include "noodle.fullname" .) -}}
{{- end -}}

{{/*
Name of the ConfigMap with the CA certificates to trust, empty when there
are none. Expects the chart root context.
*/}}
{{- define "noodle.caConfigMapName" -}}
{{- $ca := .Values.ca | default (dict) -}}
{{- if $ca.existingConfigMap -}}
{{- $ca.existingConfigMap -}}
{{- else if $ca.certificates -}}
{{- printf "%s-ca" (include "noodle.fullname" . | trunc 60 | trimSuffix "-") -}}
{{- end -}}
{{- end -}}

{{/*
A scalar setting as an environment variable value. Helm reads numbers in the
values as floats, which would print large ones as 2.147483648e+09, so whole
numbers are printed without exponent or decimals.
*/}}
{{- define "noodle.scalar" -}}
{{- if and (kindIs "float64" .) (eq . (floor .)) -}}
{{- printf "%.0f" . -}}
{{- else -}}
{{- toString . -}}
{{- end -}}
{{- end -}}

{{/*
Flattens settings, written as in appsettings.json, into environment
variables the way .NET reads them: nested keys are joined with "__" and list
items get their index, so {Noodle: {Sync: {PollIntervalSeconds: 10}}}
becomes Noodle__Sync__PollIntervalSeconds=10. Null values are skipped.
Renders a YAML map of variable name to value. Expects a dict with "prefix"
("" at the top) and "value".
*/}}
{{- define "noodle.flatten" -}}
{{- $prefix := .prefix -}}
{{- if kindIs "map" .value -}}
{{- range $key, $value := .value -}}
{{- include "noodle.flatten" (dict "prefix" (ternary $key (printf "%s__%s" $prefix $key) (eq $prefix "")) "value" $value) -}}
{{- end -}}
{{- else if kindIs "slice" .value -}}
{{- range $index, $value := .value -}}
{{- include "noodle.flatten" (dict "prefix" (printf "%s__%d" $prefix $index) "value" $value) -}}
{{- end -}}
{{- else if not (kindIs "invalid" .value) -}}
{{ $prefix | quote }}: {{ include "noodle.scalar" .value | quote }}
{{ end -}}
{{- end -}}

{{/*
Environment variables the chart sets from its own keys, as a YAML map of
name to value. Credentials are not among them: they come from the Secret.
Expects the chart root context.
*/}}
{{- define "noodle.chartEnv" -}}
{{- $env := dict -}}
{{- with .Values.publicBaseUrl -}}
{{- $_ := set $env "Noodle__PublicBaseUrl" . -}}
{{- end -}}
{{- $storage := .Values.storage | default (dict) -}}
{{- range $name, $key := dict "Storage__ServiceUrl" "endpoint" "Storage__Bucket" "bucket" "Storage__Prefix" "prefix" "Storage__Region" "region" -}}
{{- with get $storage $key -}}
{{- $_ := set $env $name (toString .) -}}
{{- end -}}
{{- end -}}
{{- range $name, $key := dict "Storage__ForcePathStyle" "forcePathStyle" "Storage__ConditionalWrites" "conditionalWrites" "Storage__CreateBucket" "createBucket" "Storage__UseChunkEncoding" "useChunkEncoding" -}}
{{- if hasKey $storage $key -}}
{{- if not (kindIs "invalid" (get $storage $key)) -}}
{{- $_ := set $env $name (toString (get $storage $key)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if include "noodle.caConfigMapName" . -}}
{{- $_ := set $env "SSL_CERT_DIR" "/etc/ssl/certs:/etc/noodle/ca" -}}
{{- end -}}
{{- if (.Values.tls | default (dict)).enabled -}}
{{- $_ := set $env "ASPNETCORE_HTTPS_PORTS" "8443" -}}
{{- $_ := set $env "ASPNETCORE_Kestrel__Certificates__Default__Path" "/etc/noodle/tls/tls.crt" -}}
{{- $_ := set $env "ASPNETCORE_Kestrel__Certificates__Default__KeyPath" "/etc/noodle/tls/tls.key" -}}
{{- end -}}
{{- toYaml $env -}}
{{- end -}}

{{/*
env of the container: the variables from the chart's own keys, overridden by
settings (flattened), overridden by env. A name never appears twice, which
server-side apply would reject. Entries of env have a name and either a value
or a valueFrom. Expects the chart root context.
*/}}
{{- define "noodle.env" -}}
{{- $env := include "noodle.chartEnv" . | fromYaml -}}
{{- $settings := include "noodle.flatten" (dict "prefix" "" "value" (.Values.settings | default (dict))) | fromYaml -}}
{{- $env = merge $settings $env -}}
{{- $own := list -}}
{{- range .Values.env -}}
{{- $own = append $own (required "every env entry needs a name" .name) -}}
{{- end -}}
{{- range $name, $value := $env }}
{{- if not (has $name $own) }}
- name: {{ $name | quote }}
  value: {{ $value | quote }}
{{- end }}
{{- end }}
{{- range .Values.env }}
- name: {{ .name | quote }}
  {{- if not (kindIs "invalid" .value) }}
  value: {{ include "noodle.scalar" .value | quote }}
  {{- end }}
  {{- with .valueFrom }}
  valueFrom:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
The chart's probes as YAML: startupProbe, livenessProbe and readinessProbe,
each a handler with the timing of probes.<kind>. Empty when probes.enabled is
false. Expects a dict with "probes" (the probes values) and "handlers": per
kind (startup, liveness, readiness) the handler, e.g.
{httpGet: {path: /health, port: http}}.
*/}}
{{- define "noodle.probes" -}}
{{- $probes := .probes | default (dict) -}}
{{- if $probes.enabled -}}
{{- $out := dict -}}
{{- range $kind, $handler := .handlers -}}
{{- $timing := get $probes $kind | default (dict) | deepCopy -}}
{{- $_ := set $out (printf "%sProbe" $kind) (merge (deepCopy $handler) (omit $timing "httpGet" "tcpSocket" "exec" "grpc")) -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}
{{- end -}}

{{/*
Probes of a container: per kind the workload's own livenessProbe,
readinessProbe or startupProbe when it sets that key ({} drops it),
otherwise the chart's. Expects a dict with "values" (the workload's values)
and "probes" (the output of noodle.probes, as a dict).
*/}}
{{- define "noodle.containerProbes" -}}
{{- $ctx := . -}}
{{- range $key := list "startupProbe" "livenessProbe" "readinessProbe" }}
{{- with ternary (get $ctx.values $key) (get $ctx.probes $key) (hasKey $ctx.values $key) }}
{{ $key }}:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Scheduling and placement of a pod, from the keys of the same name. Expects
the values that hold them.
*/}}
{{- define "noodle.scheduling" -}}
{{- with .nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .topologySpreadConstraints }}
topologySpreadConstraints:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .priorityClassName }}
priorityClassName: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
Service of the chart. Expects a dict with "root", "name", "selector" (the
selector labels, as YAML), "labels" (as YAML), "service" (its values) and
"https" (true to add the https port).
*/}}
{{- define "noodle.service" -}}
{{- $service := .service | default (dict) -}}
{{- $type := $service.type | default "ClusterIP" -}}
{{- $nodePorts := $service.nodePorts | default (dict) -}}
apiVersion: v1
kind: Service
metadata:
  name: {{ .name }}
  labels:
    {{- .labels | nindent 4 }}
  {{- with $service.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  type: {{ $type }}
  {{- if eq $type "LoadBalancer" }}
  {{- with $service.loadBalancerIP }}
  loadBalancerIP: {{ . | quote }}
  {{- end }}
  {{- with $service.loadBalancerSourceRanges }}
  loadBalancerSourceRanges:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $service.loadBalancerClass }}
  loadBalancerClass: {{ . | quote }}
  {{- end }}
  {{- end }}
  {{- if and (ne $type "ClusterIP") $service.externalTrafficPolicy }}
  externalTrafficPolicy: {{ $service.externalTrafficPolicy }}
  {{- end }}
  ports:
    - name: http
      protocol: TCP
      port: {{ $service.port | default 80 }}
      targetPort: http
      {{- if and (ne $type "ClusterIP") $nodePorts.http }}
      nodePort: {{ $nodePorts.http }}
      {{- end }}
    {{- if .https }}
    - name: https
      protocol: TCP
      port: {{ $service.httpsPort | default 443 }}
      targetPort: https
      {{- if and (ne $type "ClusterIP") $nodePorts.https }}
      nodePort: {{ $nodePorts.https }}
      {{- end }}
    {{- end }}
  selector:
    {{- .selector | nindent 4 }}
{{- end -}}

{{/*
Ingress of the chart, empty unless ingress.enabled. Expects a dict with
"name" (also the Service's), "labels" (as YAML) and "ingress" (its values).
*/}}
{{- define "noodle.ingress" -}}
{{- $ingress := .ingress | default (dict) -}}
{{- if $ingress.enabled -}}
{{- if not $ingress.hosts -}}
{{- fail "ingress.hosts needs at least one entry when the ingress is enabled" -}}
{{- end -}}
{{- $name := .name -}}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ .name }}
  labels:
    {{- .labels | nindent 4 }}
  {{- with $ingress.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  {{- with $ingress.className }}
  ingressClassName: {{ . }}
  {{- end }}
  {{- with $ingress.tls }}
  tls:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  rules:
    {{- range $ingress.hosts }}
    - http:
        paths:
          {{- range .paths | default (list (dict)) }}
          - path: {{ .path | default "/" }}
            pathType: {{ .pathType | default "Prefix" }}
            backend:
              service:
                name: {{ $name }}
                port:
                  name: http
          {{- end }}
      {{- with .host }}
      host: {{ . | quote }}
      {{- end }}
    {{- end }}
{{- end -}}
{{- end -}}

{{/*
PodDisruptionBudget of a workload, empty unless podDisruptionBudget is set.
Expects a dict with "name", "key" (its values path, for errors), "labels",
"selector" (both as YAML) and "pdb" (the podDisruptionBudget values).
*/}}
{{- define "noodle.pdb" -}}
{{- with .pdb -}}
{{- if and (hasKey . "minAvailable") (hasKey . "maxUnavailable") -}}
{{- fail (printf "%s: set minAvailable or maxUnavailable, not both" $.key) -}}
{{- end -}}
{{- if hasKey . "selector" -}}
{{- fail (printf "%s: selector is set by the chart" $.key) -}}
{{- end -}}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ $.name }}
  labels:
    {{- $.labels | nindent 4 }}
spec:
  {{- toYaml . | nindent 2 }}
  selector:
    matchLabels:
      {{- $.selector | nindent 6 }}
{{- end -}}
{{- end -}}
