{{- define "doop.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "doop.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := include "doop.name" . -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "doop.selectorLabels" -}}
app.kubernetes.io/name: {{ include "doop.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "doop.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "doop.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "doop.claimName" -}}
{{- default (printf "%s-data" (include "doop.fullname" . | trunc 58 | trimSuffix "-")) .Values.persistence.existingClaim -}}
{{- end -}}

{{- define "doop.image" -}}
{{- $tag := default .Chart.AppVersion .Values.image.tag -}}
{{- printf "%s:%s" .Values.image.repository $tag -}}
{{- with .Values.image.digest }}@{{ . }}{{ end -}}
{{- end -}}

{{- define "doop.validate" -}}
{{- $origin := urlParse .Values.doop.publicURL -}}
{{- if and .Values.ingress.enabled (eq (get $origin "hostname") "localhost") -}}
  {{- fail "ingress.enabled requires a public hostname in doop.publicURL" -}}
{{- end -}}
{{- if and .Values.ingress.enabled .Values.ingress.tlsSecretName (ne (get $origin "scheme") "https") -}}
  {{- fail "ingress.tlsSecretName requires an https doop.publicURL" -}}
{{- end -}}
{{- if and (not .Values.persistence.enabled) (eq .Values.storage.type "local") -}}
  {{- fail "enable persistence for local asset storage" -}}
{{- end -}}
{{- if and (not .Values.persistence.enabled) .Values.persistence.existingClaim -}}
  {{- fail "persistence.existingClaim requires persistence.enabled" -}}
{{- end -}}
{{- if and (eq .Values.database.mode "external") (not (or .Values.database.existingSecret .Values.doop.existingSecret)) -}}
  {{- fail "external PostgreSQL requires database.existingSecret or doop.existingSecret" -}}
{{- end -}}
{{- if ne .Values.storage.type "local" -}}
  {{- $_ := required "storage.s3.bucket is required for S3 storage" .Values.storage.s3.bucket -}}
{{- end -}}
{{- if and (eq .Values.storage.type "bundled") (not (regexMatch "^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$" .Values.storage.s3.bucket)) -}}
  {{- fail "bundled RustFS requires a 3 to 63 character bucket name with lowercase letters, digits and hyphens" -}}
{{- end -}}
{{- if and (eq .Values.storage.type "s3") .Values.storage.s3.endpoint .Values.storage.s3.serviceName -}}
  {{- fail "set either storage.s3.endpoint or storage.s3.serviceName" -}}
{{- end -}}
{{- $reserved := list "NODE_ENV" "PORT" "HOST" "HOME" "DOOP_DATABASE_PASSWORD" "BETTER_AUTH_URL" "BETTER_AUTH_SECRET" "DATABASE_URL" "BUCKET" "REGION" "ENDPOINT" "ACCESS_KEY_ID" "SECRET_ACCESS_KEY" -}}
{{- if not .Values.doop.existingSecret -}}
  {{- $reserved = append $reserved "SECRETS_ENCRYPTION_KEYS" -}}
{{- end -}}
{{- if (.Values.actors | default dict).enabled -}}
  {{- if include "doop.bundleActors" . -}}
    {{- if and .Values.doop.existingSecret (eq .Values.database.mode "external") (ne .Values.storage.type "bundled") (not (or .Values.credentials.existingSecret .Values.actors.existingSecret)) -}}
      {{- fail "set actors.existingSecret or credentials.existingSecret when using external credentials" -}}
    {{- end -}}
    {{- if eq (include "doop.name" .) "doop-actors" -}}
      {{- fail "nameOverride conflicts with bundled actor selectors" -}}
    {{- end -}}
    {{- if .Values.actors.controlPlaneURL -}}
      {{- fail "actors.controlPlaneURL is only for external runtimes" -}}
    {{- end -}}
    {{- $url := default .Values.doop.publicURL .Values.actors.publicURL -}}
    {{- $public := urlParse $url -}}
    {{- if has $public.hostname (list "localhost" "127.0.0.1" "::1") -}}
      {{- fail "bundled actors require a public URL reachable by Doop and browsers" -}}
    {{- end -}}
    {{- if and (eq $origin.scheme "https") (ne $public.scheme "https") -}}
      {{- fail "actors.publicURL must use HTTPS with an HTTPS app" -}}
    {{- end -}}
    {{- if and .Values.ingress.enabled .Values.actors.ingress.enabled -}}
      {{- if eq $public.hostname $origin.hostname -}}
        {{- if or (ne $url .Values.doop.publicURL) .Values.actors.ingress.tlsSecretName -}}
          {{- fail "shared actor Ingress uses doop.publicURL and ingress.tlsSecretName" -}}
        {{- end -}}
      {{- else if ne $public.scheme "https" -}}
        {{- fail "a separate actors Ingress host requires HTTPS" -}}
      {{- end -}}
    {{- end -}}
  {{- else -}}
    {{- $_ := required "actors.controlPlaneURL is required" .Values.actors.controlPlaneURL -}}
    {{- $_ := required "actors.projectID is required" .Values.actors.projectID -}}
    {{- $_ := required "actors.existingSecret is required" .Values.actors.existingSecret -}}
  {{- end -}}
  {{- /* An image digest takes precedence over a custom tag. */ -}}
  {{- $tag := default .Chart.AppVersion .Values.image.tag -}}
  {{- $oldRelease := and (regexMatch "^v?[0-9]+[.][0-9]+[.][0-9]+$" $tag) (semverCompare "<0.20.0" $tag) -}}
  {{- if or $oldRelease (eq .Values.image.digest "sha256:885026f8275f08bb0dde841621367919975311caa29e0bd8d5d936b426b6d662") -}}
    {{- fail "actors.enabled requires an actor-capable Doop image. Override image.tag and image.digest together" -}}
  {{- end -}}
  {{- $reserved = concat $reserved (list "DURABLE_ACTORS_CONTROL_PLANE_URL" "DURABLE_ACTORS_PROJECT_ID" "DURABLE_ACTORS_API_KEY" "DURABLE_ACTORS_SECRET" "DURABLE_ACTORS_INVOKE_API_KEY" "CANVAS_ACTORS_SIGNUP_CAP") -}}
{{- end -}}
{{- $names := dict -}}
{{- range .Values.doop.extraEnv -}}
  {{- if or (has .name $reserved) (hasKey $names .name) -}}
    {{- fail (printf "doop.extraEnv contains a chart-managed or duplicate variable: %s" .name) -}}
  {{- end -}}
  {{- $_ := set $names .name true -}}
{{- end -}}
{{- end -}}

{{- define "doop.postgresName" -}}
{{- printf "%s-postgres" (include "doop.fullname" . | trunc 54 | trimSuffix "-") -}}
{{- end -}}

{{- define "doop.rustfsName" -}}
{{- printf "%s-rustfs" (include "doop.fullname" . | trunc 56 | trimSuffix "-") -}}
{{- end -}}

{{- define "doop.bundleActors" -}}
{{- with .Values.actors -}}
  {{- if and .enabled (eq .mode "bundled") -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{- define "doop.actorsName" -}}
{{- printf "%s-actors" (include "doop.fullname" . | trunc 56 | trimSuffix "-") -}}
{{- end -}}

{{- define "doop.actorsURL" -}}
{{- if include "doop.bundleActors" . -}}
  {{- printf "http://%s:7100" (include "doop.actorsName" .) -}}
{{- else -}}
  {{- .Values.actors.controlPlaneURL -}}
{{- end -}}
{{- end -}}

{{- define "doop.runtimeSecret" -}}
{{- default (printf "%s-runtime" (include "doop.fullname" . | trunc 55 | trimSuffix "-")) .Values.credentials.existingSecret -}}
{{- end -}}

{{- define "doop.s3Service" -}}
{{- if eq .Values.storage.type "bundled" -}}
{{- include "doop.rustfsName" . -}}
{{- else if eq .Values.storage.type "s3" -}}
{{- .Values.storage.s3.serviceName -}}
{{- end -}}
{{- end -}}

{{- define "doop.backendImage" -}}
{{- printf "%s:%s" .repository .tag -}}
{{- with .digest }}@{{ . }}{{ end -}}
{{- end -}}

{{- define "doop.restrictedContainer" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}

{{- define "doop.backendClaimName" -}}
{{- default (printf "%s-data" (.name | trunc 58 | trimSuffix "-")) .persistence.existingClaim -}}
{{- end -}}

{{- define "doop.backendClaim" -}}
{{- if not .persistence.existingClaim }}
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: {{ include "doop.backendClaimName" . }}
  labels:
    {{- include "doop.labels" .root | nindent 4 }}
  {{- if .persistence.retain }}
  annotations:
    helm.sh/resource-policy: keep
  {{- end }}
spec:
  accessModes: [ReadWriteOnce]
  {{- if eq .persistence.storageClass "-" }}
  storageClassName: ""
  {{- else if .persistence.storageClass }}
  storageClassName: {{ .persistence.storageClass | quote }}
  {{- end }}
  resources:
    requests:
      storage: {{ .persistence.size | quote }}
{{- end }}
{{- end -}}

{{- define "doop.backendLabels" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end -}}

{{- define "doop.hasPersistentData" -}}
{{- $claims := list -}}
{{- if include "doop.bundleActors" . -}}
  {{- $claims = append $claims (include "doop.backendClaimName" (dict "name" (include "doop.actorsName" .) "persistence" .Values.actors.persistence)) -}}
{{- end -}}
{{- if eq .Values.database.mode "bundled" -}}
  {{- $claims = append $claims (include "doop.backendClaimName" (dict "name" (include "doop.postgresName" .) "persistence" .Values.postgresql.persistence)) -}}
{{- end -}}
{{- if eq .Values.storage.type "bundled" -}}
  {{- $claims = append $claims (include "doop.backendClaimName" (dict "name" (include "doop.rustfsName" .) "persistence" .Values.rustfs.persistence)) -}}
{{- end -}}
{{- if .Values.persistence.enabled -}}
  {{- $claims = append $claims (include "doop.claimName" .) -}}
{{- end -}}
{{- if or
  (and (include "doop.bundleActors" .) .Values.actors.persistence.existingClaim)
  (and (eq .Values.database.mode "bundled") .Values.postgresql.persistence.existingClaim)
  (and (eq .Values.storage.type "bundled") .Values.rustfs.persistence.existingClaim)
  (and .Values.persistence.enabled .Values.persistence.existingClaim)
-}}
  true
{{- else -}}
  {{- range $claim := $claims -}}
    {{- if lookup "v1" "PersistentVolumeClaim" $.Release.Namespace $claim -}}
      true
      {{- break -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{- define "doop.bundledPostgresMajor" -}}
18
{{- end -}}
