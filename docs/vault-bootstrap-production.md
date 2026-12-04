# Production Vault bootstrap

The production Job is a one-shot materialisation step. It authenticates with
the projected JWT of `medlink/vault-bootstrap`, reads four exact KV v2 logical
paths, validates all required values, then creates or updates the four declared
platform Secrets.

It does not initialise or unseal Vault, mount engines, configure Kubernetes
authentication, create or edit application roles or policies, write Vault
data or generate credentials. Existing Secrets are updated only when their
declared data differs from Vault.

## Vault paths and keys

The following logical paths must be populated administratively before the Job
runs. With KV v2 mounted at `secret`, their API paths are
`/v1/secret/data/<logical-path>`.

| Logical path | Required keys |
|---|---|
| `secret/platform/medlink-db-credentials` | `POSTGRES_PASSWORD`, `KEYCLOAK_DB_NAME`, `KEYCLOAK_DB_USER`, `KEYCLOAK_DB_PASSWORD` |
| `secret/platform/keycloak-service-credentials` | `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD`, `MEDILINK_SPRING_CLIENT_SECRET`, `MEDILINK_ADMIN_EMAIL`, `MEDILINK_ADMIN_INITIAL_PASSWORD`, `GMAIL_APP_PASSWORD` |
| `secret/platform/minio-credentials` | `MINIO_ROOT_USER`, `MINIO_ROOT_PASSWORD` |
| `secret/platform/pgadmin-credentials` | `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD` |

Keycloak's `KC_DB_URL_DATABASE`, `KC_DB_USERNAME` and `KC_DB_PASSWORD` are
derived from the canonical `KEYCLOAK_DB_*` keys at the database path. This
prevents PostgreSQL and Keycloak credentials from diverging.

## One-time Vault administration on EC2

Run these commands in an administrative shell on the Vault EC2 instance. Do
not run them in Kubernetes and do not commit the administrative token.

```bash
export VAULT_ADDR=https://127.0.0.1:8200
export VAULT_CACERT=/etc/vault/tls/ca.crt

vault policy write vault-bootstrap - <<'EOF'
path "secret/data/platform/medlink-db-credentials" {
  capabilities = ["read"]
}
path "secret/data/platform/keycloak-service-credentials" {
  capabilities = ["read"]
}
path "secret/data/platform/minio-credentials" {
  capabilities = ["read"]
}
path "secret/data/platform/pgadmin-credentials" {
  capabilities = ["read"]
}
path "auth/token/revoke-self" {
  capabilities = ["update"]
}
EOF

vault write auth/kubernetes/role/vault-bootstrap \
  bound_service_account_names=vault-bootstrap \
  bound_service_account_namespaces=medlink \
  audience=vault \
  token_policies=vault-bootstrap \
  token_no_default_policy=true \
  token_ttl=15m \
  token_max_ttl=30m
```

Inspect without changing the existing Kubernetes auth configuration:

```bash
vault read auth/kubernetes/config
vault policy read vault-bootstrap
vault read auth/kubernetes/role/vault-bootstrap
vault kv metadata get secret/platform/medlink-db-credentials
vault kv metadata get secret/platform/keycloak-service-credentials
vault kv metadata get secret/platform/minio-credentials
vault kv metadata get secret/platform/pgadmin-credentials
```

Populate or migrate the four KV documents through the approved administrative
secret-entry process. Do not put credential values on a shared shell command
line or in shell history.

## SealedSecrets transition

The existing production SealedSecret files are deliberately retained and
still referenced in this change. A same-sync removal is unsafe because the
controller normally adds an owner reference to the generated Secret; pruning
the SealedSecret can therefore delete the credential Secret after the
bootstrap has already observed it.

Perform cleanup as a separate, controlled change:

1. Make each generated platform Secret independent using the controller's
   `sealedsecrets.bitnami.com/skip-set-owner-references: "true"` mechanism.
2. Confirm the live Secret no longer has a SealedSecret owner reference.
3. Confirm all required Vault paths and keys are present.
4. Remove the four platform SealedSecrets from the Argo CD include set.
5. Re-run the bootstrap and confirm it retains or recreates each Secret.
6. Remove the unused `vault-bootstrap-token` SealedSecret separately.

The `config-service-credentials` SealedSecret is outside this bootstrap's
scope and must remain until that component receives its own migration design.
Its verified key contract is `CONFIG_REPOS` and `GITHUB_WEBHOOK_SECRET`; no
Vault path for those keys is declared in this repository, so none is assumed.

## GitOps ordering limitation

Sync waves order resources only within one Argo CD Application sync. The root
application creates standalone Applications and ApplicationSets whose
automated reconciliation is independent. Waves on the parent objects improve
initial creation order but do not prove that a child workload is ready before
another child Application starts.

The bootstrap Job therefore waits for Vault and fails cleanly, while stateful
Applications retry until their existingSecret is available. If strict
cross-Application ordering becomes mandatory, use an explicitly orchestrated
sync or an approved ApplicationSet progressive-sync design; do not treat the
current wave numbers as a readiness guarantee.
