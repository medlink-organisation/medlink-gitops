{{- define "vb.name" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{- define "vb.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/name: {{ include "vb.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: medlink
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/* Shared pod spec for the Job and the CronJob. Argument: dict "ctx" . "mode" "bootstrap|unseal" */}}
{{- define "vb.podSpec" -}}
{{- $ := .ctx -}}
serviceAccountName: {{ include "vb.name" $ }}
restartPolicy: OnFailure
securityContext:
  runAsNonRoot: true
  runAsUser: 65534
  runAsGroup: 65534
  seccompProfile:
    type: RuntimeDefault
containers:
  - name: vault-bootstrap
    image: "{{ $.Values.image.repository }}:{{ $.Values.image.tag }}"
    imagePullPolicy: {{ $.Values.image.pullPolicy }}
    command: ["bash", "/scripts/bootstrap.sh"]
    env:
      - name: MODE
        value: {{ .mode | quote }}
      - name: VAULT_ADDR
        value: {{ $.Values.vault.addr | quote }}
      - name: NAMESPACE
        valueFrom:
          fieldRef:
            fieldPath: metadata.namespace
      - name: CONFIG_FILE
        value: /config/config.json
      - name: HOME
        value: /tmp
    securityContext:
      allowPrivilegeEscalation: false
      capabilities:
        drop: ["ALL"]
    {{- with $.Values.resources }}
    resources:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    volumeMounts:
      - name: scripts
        mountPath: /scripts
        readOnly: true
      - name: config
        mountPath: /config
        readOnly: true
volumes:
  - name: scripts
    configMap:
      name: {{ include "vb.name" $ }}
      items:
        - key: bootstrap.sh
          path: bootstrap.sh
      defaultMode: 0555
  - name: config
    configMap:
      name: {{ include "vb.name" $ }}
      items:
        - key: config.json
          path: config.json
{{- end }}
