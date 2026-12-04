# Sealed secrets

`secrets/<env>/` holds only `*.sealed.yaml` files produced by
`scripts/generate-sealed-secrets.sh`. Argo CD (`medlink-sealed-secrets` app)
applies them, and the Sealed Secrets controller decrypts them in the cluster.

- Ciphertext only works on the cluster whose certificate sealed it. Never copy
  files between `local` and `prod`.
- No plaintext lives here. The input file (`medlink.env.example` is the
  template) stays outside the repository.
- Vault AppRole credentials (`*-vault-credentials`) are **not** sealed: the
  `vault-bootstrap` Job writes them directly in the cluster.

| Secret | Used by |
|---|---|
| `config-service-credentials` | config-service (`CONFIG_REPOS`, `GITHUB_WEBHOOK_SECRET`) |
| `keycloak-service-credentials` | Keycloak (DB, bootstrap admin, realm placeholders) |
| `medlink-db-credentials` | PostgreSQL (superuser + Keycloak DB init) |
| `minio-credentials` | MinIO |
| `vault-bootstrap-token` | Legacy prod bootstrap token; no longer consumed, pending a separate safe cleanup |
| `<name>-vault-seed` | optional, copied by vault-bootstrap to `secret/<name>` in Vault |

The production bootstrap now reads platform credentials directly from Vault
with Kubernetes authentication. The four platform SealedSecrets remain
referenced temporarily. Before removing them, first make their generated
Secrets independent of their SealedSecret owner references, verify the live
Secrets, then remove the four files from the Argo CD include set in a later
sync. Deleting a SealedSecret that still owns its Secret can delete the Secret.
