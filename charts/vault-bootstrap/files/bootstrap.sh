#!/usr/bin/env bash
# MedLink Vault bootstrap.
#
# MODE=bootstrap (Job, every sync of the vault-bootstrap app):
#   1. wait for Vault
#   2. initialise it (optional, local only) and store the keys in a Secret
#   3. unseal every Vault pod (optional)
#   4. enable KV v2 and the auth method, write one policy + one role per service:
#      - auth.method=kubernetes (prod): Kubernetes auth. Each pod logs in with its
#        own ServiceAccount token; Vault checks it with the EKS TokenReview API.
#        No credentials are stored anywhere.
#      - auth.method=approle (local): AppRole, and the Job writes the
#        <service>-vault-credentials Secrets (role_id / secret_id)
#   5. copy <service>-vault-seed Secrets into secret/<service> in Vault
# MODE=unseal (CronJob): only step 3, so Vault comes back after a pod restart.
#
# Everything is idempotent: running it again changes nothing that is in place.
set -euo pipefail

: "${VAULT_ADDR:?VAULT_ADDR is required}"
: "${CONFIG_FILE:=/config/config.json}"

log() { printf '%s [vault-bootstrap] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*"; exit 1; }

cfg() { jq -r "$1" "$CONFIG_FILE"; }

# ---------------------------------------------------------------------------
# Production path: read-only Vault access and targeted Kubernetes Secret sync.
# None of the legacy init/unseal/configuration functions below are called when
# production.enabled=true.
# ---------------------------------------------------------------------------

PROD_WORK_DIR=""
PROD_TOKEN_HEADER_FILE=""

production_cleanup() {
  # Best-effort revocation also covers a failure after login. The response is
  # discarded because it can contain authentication metadata.
  if [[ -n "$PROD_TOKEN_HEADER_FILE" && -s "$PROD_TOKEN_HEADER_FILE" && -s "${VAULT_CACERT:-}" ]]; then
    curl --silent --request POST --cacert "$VAULT_CACERT" \
      --config "$PROD_TOKEN_HEADER_FILE" --output /dev/null \
      "${VAULT_ADDR}/v1/auth/token/revoke-self" 2>/dev/null || true
  fi
  if [[ -n "$PROD_WORK_DIR" && -d "$PROD_WORK_DIR" ]]; then
    find "$PROD_WORK_DIR" -type f -delete
    rmdir "$PROD_WORK_DIR" 2>/dev/null || true
  fi
}

production_vault_request() {
  local method="$1" path="$2" output="$3" input="${4:-}"
  local -a args=(
    --silent --show-error --fail-with-body
    --request "$method"
    --cacert "$VAULT_CACERT"
    --header "Content-Type: application/json"
    --output "$output"
  )
  [[ -s "$PROD_TOKEN_HEADER_FILE" ]] && args+=(--config "$PROD_TOKEN_HEADER_FILE")
  [[ -n "$input" ]] && args+=(--data-binary "@${input}")
  curl "${args[@]}" "${VAULT_ADDR}/v1/${path}"
}

production_wait_for_vault() {
  local timeout deadline
  timeout="$(cfg '.waitTimeoutSeconds')"
  deadline=$(( $(date +%s) + timeout ))
  while true; do
    if curl --silent --show-error --fail \
      --cacert "$VAULT_CACERT" \
      --output "${PROD_WORK_DIR}/health.json" \
      "${VAULT_ADDR}/v1/sys/health?standbyok=true&perfstandbyok=true" 2>/dev/null &&
      jq -e '.initialized == true and .sealed == false' "${PROD_WORK_DIR}/health.json" >/dev/null; then
      log "Vault is reachable, initialized and unsealed"
      return
    fi
    (( $(date +%s) >= deadline )) && die "Vault is unavailable or sealed after ${timeout}s"
    log "waiting for Vault over verified HTTPS..."
    sleep 5
  done
}

production_login() {
  jq -n --rawfile jwt "$VAULT_TOKEN_FILE" --arg role "$VAULT_ROLE" \
    '{jwt: ($jwt | rtrimstr("\n")), role: $role}' >"${PROD_WORK_DIR}/login.json"
  production_vault_request POST auth/kubernetes/login \
    "${PROD_WORK_DIR}/login-response.json" "${PROD_WORK_DIR}/login.json" ||
    die "Vault Kubernetes login failed"

  local token
  token="$(jq -r '.auth.client_token // empty' "${PROD_WORK_DIR}/login-response.json")"
  [[ -n "$token" ]] || die "Vault login response did not contain a client token"
  printf 'header = "X-Vault-Token: %s"\n' "$token" >"$PROD_TOKEN_HEADER_FILE"
  rm -f "${PROD_WORK_DIR}/login.json" "${PROD_WORK_DIR}/login-response.json"
  log "authenticated to Vault with Kubernetes auth"
}

production_read_value_base64() {
  local logical_path="$1" key="$2" response_file="$3"
  production_vault_request GET "secret/data/${logical_path}" "$response_file" ||
    die "cannot read required Vault path secret/${logical_path}"
  jq -er --arg key "$key" \
    '.data.data[$key] | select(type == "string" and length > 0) | @base64' \
    "$response_file" || die "required key ${key} is missing or empty at secret/${logical_path}"
}

# Resolve and validate every Vault value into protected temporary manifests
# before making the first Kubernetes mutation. This avoids partially populated
# platform credentials when a later Vault key is missing.
production_prepare_secrets() {
  local count index item namespace name mappings target_key source_path source_key response_file data_file encoded_file next_data_file manifest
  count="$(cfg '.platformSecrets | length')"
  [[ "$count" -gt 0 ]] || die "platformSecrets must declare at least one Secret"
  jq -e '
    (.platformSecrets | all(.[]; .namespace == "platform")) and
    ([.platformSecrets[] | (.namespace + "/" + .name)] | length == (unique | length))
  ' "$CONFIG_FILE" >/dev/null ||
    die "platformSecrets must contain unique Secret names in the platform namespace"

  for (( index = 0; index < count; index++ )); do
    item="$(jq -c ".platformSecrets[$index]" "$CONFIG_FILE")"
    namespace="$(jq -er '.namespace | select(type == "string" and length > 0)' <<<"$item")" ||
      die "platformSecrets[$index].namespace is required"
    name="$(jq -er '.name | select(type == "string" and length > 0)' <<<"$item")" ||
      die "platformSecrets[$index].name is required"
    mappings="$(jq -ec '.data | select(type == "object" and length > 0)' <<<"$item")" ||
      die "platformSecrets[$index].data must not be empty"
    data_file="${PROD_WORK_DIR}/data-${index}.json"
    printf '{}' >"$data_file"

    while IFS= read -r target_key; do
      source_path="$(jq -er --arg key "$target_key" '.[$key].path | select(type == "string" and length > 0)' <<<"$mappings")" ||
        die "Vault path is missing for ${namespace}/${name} key ${target_key}"
      source_key="$(jq -er --arg key "$target_key" '.[$key].key | select(type == "string" and length > 0)' <<<"$mappings")" ||
        die "Vault key is missing for ${namespace}/${name} key ${target_key}"
      response_file="${PROD_WORK_DIR}/vault-${index}.json"
      encoded_file="${PROD_WORK_DIR}/encoded-${index}.txt"
      next_data_file="${PROD_WORK_DIR}/data-${index}.next.json"
      production_read_value_base64 "$source_path" "$source_key" "$response_file" >"$encoded_file"
      jq -c --arg key "$target_key" --rawfile encoded "$encoded_file" \
        '. + {($key): ($encoded | rtrimstr("\n"))}' "$data_file" >"$next_data_file"
      mv "$next_data_file" "$data_file"
      rm -f "$response_file" "$encoded_file"
    done < <(jq -r 'keys[]' <<<"$mappings")

    manifest="${PROD_WORK_DIR}/secret-${index}.json"
    jq -n --arg namespace "$namespace" --arg name "$name" --slurpfile data "$data_file" \
      '{apiVersion:"v1", kind:"Secret", metadata:{namespace:$namespace, name:$name,
        labels:{"app.kubernetes.io/managed-by":"vault-bootstrap", "app.kubernetes.io/part-of":"medlink"}},
        type:"Opaque", data:$data[0]}' >"$manifest"
  done
  log "validated every required Vault path and key"
}

production_sync_secrets() {
  local manifest namespace name current current_file desired_data resource_version update_file
  for manifest in "${PROD_WORK_DIR}"/secret-*.json; do
    namespace="$(jq -r '.metadata.namespace' "$manifest")"
    name="$(jq -r '.metadata.name' "$manifest")"
    current_file="${PROD_WORK_DIR}/current-${name}.json"

    if ! kubectl -n "$namespace" get secret "$name" -o json >"$current_file" 2>/dev/null; then
      kubectl create -f "$manifest" >/dev/null || die "failed to create Secret ${namespace}/${name}"
      log "created Secret ${namespace}/${name}"
      continue
    fi

    desired_data="$(jq -cS '.data' "$manifest")"
    current="$(jq -cS '.data // {}' "$current_file")"
    if [[ "$current" == "$desired_data" ]]; then
      log "Secret ${namespace}/${name} is up to date"
      continue
    fi

    resource_version="$(jq -r '.metadata.resourceVersion' "$current_file")"
    update_file="${PROD_WORK_DIR}/update-${name}.json"
    jq --slurpfile desired "$manifest" --arg rv "$resource_version" '
      .data = $desired[0].data |
      .metadata.resourceVersion = $rv |
      .metadata.labels = ((.metadata.labels // {}) + {
        "app.kubernetes.io/managed-by":"vault-bootstrap",
        "app.kubernetes.io/part-of":"medlink"
      }) |
      del(.metadata.managedFields)
    ' "$current_file" >"$update_file"
    kubectl replace -f "$update_file" >/dev/null || die "failed to update Secret ${namespace}/${name}"
    log "updated Secret ${namespace}/${name}"
  done
}

production_revoke_token() {
  [[ -s "$PROD_TOKEN_HEADER_FILE" ]] || return 0
  if production_vault_request POST auth/token/revoke-self "${PROD_WORK_DIR}/revoke.json"; then
    log "revoked the bootstrap Vault token"
  else
    log "WARNING: Vault token self-revocation failed; its short TTL remains the fallback"
  fi
  rm -f "$PROD_TOKEN_HEADER_FILE" "${PROD_WORK_DIR}/revoke.json"
}

production_bootstrap() {
  : "${VAULT_ROLE:?VAULT_ROLE is required in production}"
  : "${VAULT_TOKEN_FILE:?VAULT_TOKEN_FILE is required in production}"
  : "${VAULT_CACERT:?VAULT_CACERT is required in production}"
  [[ "$VAULT_ADDR" == https://* ]] || die "VAULT_ADDR must use HTTPS in production"
  [[ -s "$VAULT_CACERT" ]] || die "Vault CA file is missing or empty"
  [[ -s "$VAULT_TOKEN_FILE" ]] || die "projected Vault JWT is missing or empty"

  umask 077
  PROD_WORK_DIR="$(mktemp -d)"
  PROD_TOKEN_HEADER_FILE="${PROD_WORK_DIR}/vault-token.conf"
  trap production_cleanup EXIT

  production_wait_for_vault
  production_login
  production_prepare_secrets
  production_sync_secrets
  production_revoke_token
  log "production platform credential bootstrap completed"
}

# vault_api <method> <path> [json-body] -> prints the body, fails on HTTP >= 400
vault_api() {
  local method="$1" path="$2" body="${3:-}" addr="${VAULT_API_ADDR:-$VAULT_ADDR}"
  local -a args=(-sS -X "$method" -w '\n%{http_code}' -H "Content-Type: application/json")
  [[ -n "${VAULT_TOKEN:-}" ]] && args+=(-H "X-Vault-Token: ${VAULT_TOKEN}")
  [[ -n "$body" ]] && args+=(--data "$body")
  local out code
  out="$(curl "${args[@]}" "${addr}/v1/${path}")" || return 1
  code="${out##*$'\n'}"
  out="${out%$'\n'*}"
  if [[ "$code" -ge 400 ]]; then
    printf '%s\n' "$out" >&2
    return 1
  fi
  printf '%s' "$out"
}

secret_exists() { kubectl -n "$NAMESPACE" get secret "$1" >/dev/null 2>&1; }

secret_value() {
  { kubectl -n "$NAMESPACE" get secret "$1" -o json 2>/dev/null |
    jq -r --arg k "$2" '.data[$k] // empty | @base64d'; } || true
}

wait_for_vault() {
  local addr="$1" timeout deadline
  timeout="$(cfg '.waitTimeoutSeconds')"
  deadline=$(( $(date +%s) + timeout ))
  # uninitcode/sealedcode/standbycode=200 so any reachable Vault answers 200.
  until curl -sf -o /dev/null \
    "${addr}/v1/sys/health?uninitcode=200&sealedcode=200&standbycode=200&perfstandbyok=true"; do
    (( $(date +%s) > deadline )) && die "Vault at ${addr} not reachable after ${timeout}s"
    log "waiting for Vault at ${addr}..."
    sleep 5
  done
}

init_vault() {
  local initialised
  initialised="$(vault_api GET sys/init | jq -r '.initialized')"
  if [[ "$initialised" == "true" ]]; then
    log "Vault is already initialised"
    return
  fi

  if [[ "$(cfg '.init.enabled')" != "true" ]]; then
    die "Vault is not initialised and init.enabled=false. Run 'vault operator init' (see README), then re-sync."
  fi

  local init_secret
  init_secret="$(cfg '.init.secretName')"
  if secret_exists "$init_secret"; then
    die "Secret ${init_secret} exists but Vault is not initialised. Vault storage was probably wiped: delete the Secret manually if that is expected."
  fi

  log "initialising Vault"
  local body result
  body="$(jq -nc --argjson n "$(cfg '.init.keyShares')" --argjson t "$(cfg '.init.keyThreshold')" \
    '{secret_shares: $n, secret_threshold: $t}')"
  result="$(vault_api PUT sys/init "$body")"

  kubectl -n "$NAMESPACE" create secret generic "$init_secret" \
    --from-literal=root_token="$(jq -r '.root_token' <<<"$result")" \
    --from-literal=unseal_keys="$(jq -c '.keys_base64' <<<"$result")" \
    --dry-run=client -o yaml |
    kubectl label --local -f - app.kubernetes.io/managed-by=vault-bootstrap -o yaml |
    kubectl apply -f -
  log "Vault initialised, keys stored in Secret ${init_secret}"
}

unseal_all() {
  [[ "$(cfg '.unseal.enabled')" == "true" ]] || { log "unseal disabled, skipping"; return; }

  local init_secret keys
  init_secret="$(cfg '.init.secretName')"
  keys="$(secret_value "$init_secret" unseal_keys)"
  if [[ -z "$keys" ]]; then
    [[ "$MODE" == "unseal" ]] && { log "no unseal keys in ${init_secret} yet, nothing to do"; return; }
    die "no unseal keys in Secret ${init_secret}"
  fi

  local addr sealed
  while read -r addr; do
    [[ -z "$addr" ]] && continue
    if ! curl -sf -o /dev/null "${addr}/v1/sys/health?uninitcode=200&sealedcode=200&standbycode=200&perfstandbyok=true"; then
      log "pod ${addr} not reachable yet, skipping this round"
      continue
    fi
    sealed="$(VAULT_API_ADDR="$addr" VAULT_TOKEN='' vault_api GET sys/seal-status | jq -r '.sealed')" || sealed=unknown
    if [[ "$sealed" == "unknown" ]]; then
      log "could not read seal status of ${addr}, retrying next round"
      continue
    fi
    if [[ "$sealed" != "true" ]]; then
      log "${addr} is unsealed"
      continue
    fi
    log "unsealing ${addr}"
    local key
    while read -r key; do
      # A raft follower that has not joined yet rejects the key: retry next round.
      sealed="$(VAULT_API_ADDR="$addr" VAULT_TOKEN='' vault_api PUT sys/unseal \
        "$(jq -nc --arg k "$key" '{key: $k}')" | jq -r '.sealed')" || { sealed=true; break; }
      [[ "$sealed" == "false" ]] && break
    done < <(jq -r '.[]' <<<"$keys")
    [[ "$sealed" == "false" ]] || log "WARNING: ${addr} is still sealed"
  done < <(cfg '.unseal.addresses[]')
}

load_token() {
  local name key
  name="$(cfg '.token.secretName')"
  key="$(cfg '.token.secretKey')"
  VAULT_TOKEN="$(secret_value "$name" "$key")"
  [[ -n "$VAULT_TOKEN" ]] || die "no Vault token in Secret ${name} (key ${key})"
  export VAULT_TOKEN
}

wait_for_active() {
  local deadline
  deadline=$(( $(date +%s) + $(cfg '.waitTimeoutSeconds') ))
  until [[ "$(vault_api GET sys/seal-status 2>/dev/null | jq -r '.sealed')" == "false" ]]; do
    (( $(date +%s) > deadline )) && die "Vault is still sealed: unseal it (see README), then re-sync"
    log "waiting for Vault to be unsealed..."
    sleep 5
  done
}

enable_engines() {
  local mount
  mount="$(cfg '.kv.mount')"
  if vault_api GET sys/mounts | jq -e --arg m "${mount}/" '.data[$m] // .[$m]' >/dev/null; then
    log "KV engine already mounted at ${mount}/"
  else
    log "mounting KV v2 at ${mount}/"
    vault_api POST "sys/mounts/${mount}" '{"type":"kv","options":{"version":"2"}}' >/dev/null
  fi

  case "$(auth_method)" in
    approle) enable_auth approle ;;
    kubernetes) enable_auth "$(cfg '.auth.kubernetes.mount')" kubernetes ;;
  esac
}

auth_method() {
  local method
  method="$(cfg '.auth.method // "approle"')"
  [[ "$method" =~ ^(approle|kubernetes)$ ]] || die "auth.method must be approle or kubernetes (got: ${method})"
  printf '%s' "$method"
}

# enable_auth <mount> [type]
enable_auth() {
  local mount="$1" type="${2:-$1}"
  if vault_api GET sys/auth | jq -e --arg m "${mount}/" '.data[$m] // .[$m]' >/dev/null; then
    log "${type} auth already enabled at auth/${mount}"
  else
    log "enabling ${type} auth at auth/${mount}"
    vault_api POST "sys/auth/${mount}" "$(jq -nc --arg t "$type" '{type: $t}')" >/dev/null
  fi
}

# Kubernetes auth: tell Vault how to reach the EKS API and which token to use
# for TokenReview calls. Re-written on every run: the EKS endpoint changes
# each time the cluster is re-created (cluster-down/up).
configure_kubernetes_auth() {
  local mount host cm key reviewer_secret ca_file reviewer_jwt deadline
  mount="$(cfg '.auth.kubernetes.mount')"
  host="$(cfg '.auth.kubernetes.host // ""')"
  if [[ -z "$host" ]]; then
    cm="$(cfg '.auth.kubernetes.hostConfigMap')"
    key="$(cfg '.auth.kubernetes.hostKey')"
    host="$(kubectl -n "$NAMESPACE" get configmap "$cm" -o json 2>/dev/null |
      jq -r --arg k "$key" '.data[$k] // empty')" || true
    [[ -n "$host" ]] || die "no EKS API endpoint: ConfigMap ${cm} (key ${key}) is missing. medlink-infra/scripts/cluster-up.sh creates it (see the plan)."
  fi

  ca_file=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt
  [[ -s "$ca_file" ]] || die "cluster CA not found at ${ca_file}"

  # The token controller fills the token a few seconds after the Secret is created.
  reviewer_secret="$(cfg '.auth.kubernetes.reviewerSecret')"
  deadline=$(( $(date +%s) + $(cfg '.waitTimeoutSeconds') ))
  until reviewer_jwt="$(secret_value "$reviewer_secret" token)" && [[ -n "$reviewer_jwt" ]]; do
    (( $(date +%s) > deadline )) && die "no token in Secret ${reviewer_secret} (argocd/prod/vault-auth.yaml)"
    log "waiting for the token in Secret ${reviewer_secret}..."
    sleep 5
  done

  vault_api POST "auth/${mount}/config" "$(jq -nc \
    --arg host "$host" \
    --rawfile ca "$ca_file" \
    --arg jwt "$reviewer_jwt" \
    '{kubernetes_host: $host, kubernetes_ca_cert: $ca, token_reviewer_jwt: $jwt}')" >/dev/null
  log "kubernetes auth: Vault validates pod tokens against ${host}"
}

policy_for() {
  # Spring Cloud Vault reads secret/<app>, secret/<app>/<profile>,
  # secret/application and secret/application/<profile>.
  local mount="$1" svc="$2" shared="$3"
  cat <<EOF
path "${mount}/data/${svc}" { capabilities = ["read"] }
path "${mount}/data/${svc}/*" { capabilities = ["read"] }
# The services import vault:///secret/data/<svc> with KV v2, so Spring reads
# the logical path data/<svc> (API: secret/data/data/<svc>), as with compose.
path "${mount}/data/data/${svc}" { capabilities = ["read"] }
path "${mount}/data/data/${svc}/*" { capabilities = ["read"] }
path "${mount}/metadata/${svc}" { capabilities = ["read", "list"] }
path "${mount}/metadata/${svc}/*" { capabilities = ["read", "list"] }
path "${mount}/data/${shared}" { capabilities = ["read"] }
path "${mount}/data/${shared}/*" { capabilities = ["read"] }
EOF
}

write_policy() {
  local svc="$1" mount shared
  mount="$(cfg '.kv.mount')"
  shared="$(cfg '.kv.sharedPath')"
  vault_api PUT "sys/policies/acl/${svc}" \
    "$(jq -nc --arg p "$(policy_for "$mount" "$svc" "$shared")" '{policy: $p}')" >/dev/null
}

# Kubernetes auth role: only the ServiceAccount <sa> in namespace <ns> can log
# in as <svc>, and it only gets the <svc> policy.
configure_kubernetes_role() {
  local svc="$1" sa="$2" ns="$3" mount
  mount="$(cfg '.auth.kubernetes.mount')"
  vault_api POST "auth/${mount}/role/${svc}" "$(jq -nc \
    --arg sa "$sa" \
    --arg ns "$ns" \
    --arg p "$svc" \
    --arg ttl "$(cfg '.auth.kubernetes.tokenTtl')" \
    --arg max "$(cfg '.auth.kubernetes.tokenMaxTtl')" \
    '{bound_service_account_names: [$sa], bound_service_account_namespaces: [$ns],
      token_policies: [$p], token_ttl: $ttl, token_max_ttl: $max}')" >/dev/null
  log "${svc}: kubernetes role bound to ServiceAccount ${ns}/${sa}"
}

configure_approle() {
  local svc="$1" secret_name="$2" role_key="$3" secret_key="$4"

  vault_api POST "auth/approle/role/${svc}" "$(jq -nc \
    --arg p "$svc" \
    --arg ttl "$(cfg '.approle.tokenTtl')" \
    --arg max "$(cfg '.approle.tokenMaxTtl')" \
    '{token_policies: [$p], token_ttl: $ttl, token_max_ttl: $max, secret_id_ttl: "0", secret_id_num_uses: 0}')" >/dev/null

  local role_id
  role_id="$(vault_api GET "auth/approle/role/${svc}/role-id" | jq -r '.data.role_id')"

  # Keep the existing secret_id if it still logs in, so each sync does not
  # create a new one. Regenerate it when Vault was reset.
  local current_role current_secret
  current_role="$(secret_value "$secret_name" "$role_key")"
  current_secret="$(secret_value "$secret_name" "$secret_key")"
  if [[ "$current_role" == "$role_id" && -n "$current_secret" ]] &&
    VAULT_TOKEN='' vault_api POST auth/approle/login \
      "$(jq -nc --arg r "$role_id" --arg s "$current_secret" '{role_id: $r, secret_id: $s}')" >/dev/null 2>&1; then
    log "${svc}: credentials in ${secret_name} are valid"
    return
  fi

  local secret_id
  secret_id="$(vault_api POST "auth/approle/role/${svc}/secret-id" '{}' | jq -r '.data.secret_id')"
  kubectl -n "$NAMESPACE" create secret generic "$secret_name" \
    --from-literal="${role_key}=${role_id}" \
    --from-literal="${secret_key}=${secret_id}" \
    --dry-run=client -o yaml |
    kubectl label --local -f - app.kubernetes.io/managed-by=vault-bootstrap app.kubernetes.io/part-of=medlink -o yaml |
    kubectl apply -f -
  log "${svc}: wrote ${secret_name}"
}

seed_path() {
  # Copy every key of a Kubernetes Secret into <mount>/<path>, only when it differs.
  local seed_secret="$1" path="$2" mount wanted current
  mount="$(cfg '.kv.mount')"
  secret_exists "$seed_secret" || return 0
  wanted="$(kubectl -n "$NAMESPACE" get secret "$seed_secret" -o json | jq -cS '.data // {} | map_values(@base64d)')"
  current="$(vault_api GET "${mount}/data/${path}" 2>/dev/null | jq -cS '.data.data // {}' || echo '{}')"
  if [[ "$wanted" == "$current" ]]; then
    log "seed ${seed_secret} -> ${mount}/${path}: up to date"
    return
  fi
  vault_api POST "${mount}/data/${path}" "$(jq -nc --argjson d "$wanted" '{data: $d}')" >/dev/null
  log "seed ${seed_secret} -> ${mount}/${path}: written"
}

bootstrap() {
  wait_for_vault "$VAULT_ADDR"
  init_vault
  unseal_all
  wait_for_active
  load_token
  enable_engines

  local method count i svc
  method="$(auth_method)"
  [[ "$method" == "kubernetes" ]] && configure_kubernetes_auth

  count="$(cfg '.services | length')"
  for (( i = 0; i < count; i++ )); do
    svc="$(cfg ".services[$i].name")"
    write_policy "$svc"
    if [[ "$method" == "kubernetes" ]]; then
      configure_kubernetes_role "$svc" \
        "$(cfg ".services[$i].serviceAccount // .services[$i].name")" \
        "$(cfg ".services[$i].namespace // \"$NAMESPACE\"")"
    else
      configure_approle "$svc" \
        "$(cfg ".services[$i].secretName")" \
        "$(cfg ".services[$i].roleIdKey")" \
        "$(cfg ".services[$i].secretIdKey")"
    fi
    seed_path "${svc}-vault-seed" "$svc"
  done
  seed_path "$(cfg '.kv.sharedPath')-vault-seed" "$(cfg '.kv.sharedPath')"
  log "done"
}

if [[ "$(cfg '.production.enabled // false')" == "true" ]]; then
  production_bootstrap
else
  : "${MODE:=bootstrap}"
  : "${NAMESPACE:?NAMESPACE is required outside production}"
  case "$MODE" in
    bootstrap) bootstrap ;;
    unseal) unseal_all ;;
    *) die "unknown MODE: $MODE" ;;
  esac
fi
