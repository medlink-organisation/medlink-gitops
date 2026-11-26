{{/* Full name: fullnameOverride, otherwise <release>-<chart>. */}}
{{- define "service.fullname" -}}
{{- default (printf "%s-%s" .Release.Name .Chart.Name) .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{- define "service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "service.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "service.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{ include "service.selectorLabels" . }}
app.kubernetes.io/part-of: medlink
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.image.tag }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
{{- end }}

{{- define "service.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "service.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/* Image reference. Fails rendering while the tag is still a placeholder,
     so Argo CD shows a clear error instead of an ImagePullBackOff. */}}
{{- define "service.image" -}}
{{- $repo := required "image.repository is required" .Values.image.repository -}}
{{- $tag := required "image.tag is required" .Values.image.tag | toString -}}
{{- if eq $tag "SET_ME" -}}
{{- fail (printf "image.tag for %s is still SET_ME: publish an image and set the tag in its values file" (include "service.fullname" .)) -}}
{{- end -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end }}
