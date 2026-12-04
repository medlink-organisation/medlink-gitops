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

{{- define "vb.serviceAccountName" -}}
{{- default (include "vb.name" .) .Values.serviceAccount.name -}}
{{- end }}

{{/* Shared pod spec for the Job and the CronJob. Argument: dict "ctx" . "mode" "bootstrap|unseal" */}}
{{- define "vb.podSpec" -}}
{{- $ := .ctx -}}
serviceAccountName: {{ include "vb.serviceAccountName" $ }}
automountServiceAccountToken: {{ $.Values.serviceAccount.automountServiceAccountToken }}
restartPolicy: Never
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
      - name: VAULT_ADDR
        value: {{ $.Values.vault.addr | quote }}
      {{- if $.Values.production.enabled }}
      - name: VAULT_ROLE
        value: {{ required "vault.role is required in production" $.Values.vault.role | quote }}
      - name: VAULT_TOKEN_FILE
        value: {{ $.Values.vault.tokenFile | quote }}
      - name: VAULT_CACERT
        value: {{ $.Values.vault.caCert | quote }}
      {{- else }}
      - name: MODE
        value: {{ .mode | quote }}
      - name: NAMESPACE
        valueFrom:
          fieldRef:
            fieldPath: metadata.namespace
      - name: CONFIG_FILE
        value: /config/config.json
      - name: HOME
        value: /tmp
      {{- end }}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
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
      - name: tmp
        mountPath: /tmp
      {{- if $.Values.production.enabled }}
      - name: vault-token
        mountPath: /var/run/secrets/vault
        readOnly: true
      - name: vault-ca
        mountPath: /etc/vault/tls
        readOnly: true
      - name: kube-api-access
        mountPath: /var/run/secrets/kubernetes.io/serviceaccount
        readOnly: true
      {{- end }}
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
  - name: tmp
    emptyDir: {}
  {{- if $.Values.production.enabled }}
  - name: vault-token
    projected:
      sources:
        - serviceAccountToken:
            audience: vault
            expirationSeconds: {{ $.Values.vault.tokenExpirationSeconds }}
            path: token
  - name: vault-ca
    configMap:
      name: {{ $.Values.vault.caConfigMapName }}
  # kubectl needs an API-audience token; the Vault-audience JWT is not valid
  # against the Kubernetes API. Both tokens are short-lived and projected.
  - name: kube-api-access
    projected:
      sources:
        - serviceAccountToken:
            expirationSeconds: {{ $.Values.vault.tokenExpirationSeconds }}
            path: token
        - configMap:
            name: kube-root-ca.crt
            items:
              - key: ca.crt
                path: ca.crt
        - downwardAPI:
            items:
              - path: namespace
                fieldRef:
                  apiVersion: v1
                  fieldPath: metadata.namespace
  {{- end }}
{{- end }}
