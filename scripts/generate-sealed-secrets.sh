#!/usr/bin/env bash
# Seal MedLink's Kubernetes Secrets for one cluster.
# Sealed Secrets is supported only in local development.
if [[ "${1:-}" == "prod" ]]; then
  echo "Production credentials are managed by Vault." >&2
  exit 1
fi
#
#   ./scripts/generate-sealed-secrets.sh <local|prod> <env-file> <cert.pem> [seed-dir]
#
#   env-file  untracked file with the values (template: secrets/medlink.env.example)
#   cert.pem  public cert of that cluster's controller:
#             kubeseal --fetch-cert --controller-name sealed-secrets-controller \
#               --controller-namespace sealed-secrets > /secure/medlink-<env>-cert.pem
#   seed-dir  optional folder of <name>.env files. Each one becomes the
#             <name>-vault-seed Secret, which the vault-bootstrap Job copies to
#             secret/<name> in Vault (e.g. auth-service.env, application.env).
#
# Writes secrets/<env>/<name>.sealed.yaml. Commit only those files.
# Vault AppRole credentials are NOT sealed here: the vault-bootstrap Job creates them.
set -euo pipefail

gitops_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
environment="${1:-}"
env_file="${2:-}"
certificate="${3:-}"
seed_dir="${4:-}"
# Business namespace (Vault bootstrap token, Vault seeds). In prod the shared
# infrastructure runs in "platform", so its Secrets are sealed for that
# namespace (a SealedSecret only decrypts in the namespace it was sealed for).
namespace="medlink"
platform_namespace="medlink"
[[ "${1:-}" == "prod" ]] && platform_namespace="platform"

usage() {
  echo "Usage: $0 <local|prod> <env-file> <sealed-secrets-cert.pem> [seed-dir]" >&2
  exit 2
}

[[ "$environment" =~ ^(local|prod)$ ]] || usage
[[ -f "$env_file" ]] || { echo "Environment file not found: $env_file" >&2; exit 1; }
[[ -f "$certificate" ]] || { echo "Sealed Secrets certificate not found: $certificate" >&2; exit 1; }
[[ -z "$seed_dir" || -d "$seed_dir" ]] || { echo "Seed directory not found: $seed_dir" >&2; exit 1; }
for tool in kubectl kubeseal; do
  command -v "$tool" >/dev/null || { echo "$tool is required" >&2; exit 1; }
done

case "$(cd "$(dirname "$env_file")" && pwd)/" in
  "$gitops_root"/*) echo "Refusing to read secrets from inside the repository: $env_file" >&2; exit 1 ;;
esac

set -a
# shellcheck disable=SC1090
source "$env_file"
set +a

output_dir="$gitops_root/secrets/$environment"
mkdir -p "$output_dir"

# seal <name>  (manifest on stdin)
seal() {
  local name="$1" temp_file
  temp_file="$(mktemp "$output_dir/.${name}.XXXXXX")"
  if ! kubeseal \
    --controller-name sealed-secrets-controller \
    --controller-namespace sealed-secrets \
    --cert "$certificate" \
    --format yaml >"$temp_file"; then
    rm -f -- "$temp_file"
    return 1
  fi
  mv "$temp_file" "$output_dir/${name}.sealed.yaml"
  echo "Generated secrets/$environment/${name}.sealed.yaml"
}

# seal_secret <namespace> <secret-name> <key> <ENV_VAR> [<key> <ENV_VAR> ...]
seal_secret() {
  local ns="$1" name="$2"
  shift 2
  local -a args=()
  local key variable
  while (($#)); do
    key="$1" variable="$2"
    shift 2
    if [[ -z "${!variable:-}" ]]; then
      echo "Required environment variable is missing or empty: $variable (for $name)" >&2
      return 1
    fi
    args+=("--from-literal=${key}=${!variable}")
  done
  local manifest
  manifest="$(kubectl create secret generic "$name" --namespace "$ns" \
    --dry-run=client --output=yaml "${args[@]}")"
  seal "$name" <<<"$manifest"
}

seal_secret "$platform_namespace" config-service-credentials \
  CONFIG_REPOS CONFIG_REPOS \
  GITHUB_WEBHOOK_SECRET GITHUB_WEBHOOK_SECRET

# Keycloak: DB connection, bootstrap admin, and every ${...} placeholder
# used in charts/application/files/realm-*.json.
seal_secret "$platform_namespace" keycloak-service-credentials \
  KC_DB_URL_DATABASE KEYCLOAK_DB_NAME \
  KC_DB_USERNAME KEYCLOAK_DB_USER \
  KC_DB_PASSWORD KEYCLOAK_DB_PASSWORD \
  KC_BOOTSTRAP_ADMIN_USERNAME KEYCLOAK_ADMIN_USER \
  KC_BOOTSTRAP_ADMIN_PASSWORD KEYCLOAK_ADMIN_PASSWORD \
  MEDILINK_SPRING_CLIENT_SECRET MEDILINK_SPRING_CLIENT_SECRET \
  MEDILINK_ADMIN_EMAIL MEDILINK_ADMIN_EMAIL \
  MEDILINK_ADMIN_INITIAL_PASSWORD MEDILINK_ADMIN_INITIAL_PASSWORD \
  GMAIL_APP_PASSWORD GMAIL_APP_PASSWORD

seal_secret "$platform_namespace" medlink-db-credentials \
  POSTGRES_PASSWORD POSTGRES_ADMIN_PASSWORD \
  KEYCLOAK_DB_NAME KEYCLOAK_DB_NAME \
  KEYCLOAK_DB_USER KEYCLOAK_DB_USER \
  KEYCLOAK_DB_PASSWORD KEYCLOAK_DB_PASSWORD

seal_secret "$platform_namespace" minio-credentials \
  MINIO_ROOT_USER MINIO_ROOT_USER \
  MINIO_ROOT_PASSWORD MINIO_ROOT_PASSWORD

# Prod only: limited token the vault-bootstrap Job uses to configure Vault.
if [[ "$environment" == "prod" ]]; then
  seal_secret "$namespace" vault-bootstrap-token token VAULT_BOOTSTRAP_TOKEN
  # pgAdmin login (prod only, values/prod/applications/pgadmin.yaml).
  seal_secret "$platform_namespace" pgadmin-credentials \
    PGADMIN_DEFAULT_EMAIL PGADMIN_DEFAULT_EMAIL \
    PGADMIN_DEFAULT_PASSWORD PGADMIN_DEFAULT_PASSWORD
fi

# Optional Vault seeds: <seed-dir>/<name>.env -> Secret <name>-vault-seed.
if [[ -n "$seed_dir" ]]; then
  shopt -s nullglob
  for seed in "$seed_dir"/*.env; do
    name="$(basename "$seed" .env)-vault-seed"
    manifest="$(kubectl create secret generic "$name" --namespace "$namespace" \
      --dry-run=client --output=yaml --from-env-file="$seed")"
    seal "$name" <<<"$manifest"
  done
fi
