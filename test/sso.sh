#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CHART_DIR="$ROOT_DIR/chart"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

required_values=(
  --set-string services.icc.database_url=postgres://user:pass@db:5432
  --set-string services.icc.valkey.apps_url=redis://valkey:6379/0
  --set-string services.icc.valkey.icc_url=redis://valkey:6379/1
  --set-string services.icc.prometheus.url=http://prometheus:9090
)

oidc_values=(
  --set services.icc.sso.enable=true
  --set-string services.icc.sso.connection_id=acme-entra
  --set-string services.icc.sso.issuer=https://login.microsoftonline.com/tenant-1/v2.0
  --set-string services.icc.sso.client_id=client-1
  --set-string services.icc.sso.client_secret=secret-1
)

render() {
  helm template sso "$CHART_DIR" --kube-version 1.30.0 "${required_values[@]}" "$@"
}

# The value of an env var of the ICC container, or nothing.
env_value() {
  awk -v name="$1" '
    $1 == "-" && $2 == "name:" && $3 == name { found = 1; next }
    found && $1 == "value:" { sub(/^[^:]*: */, ""); gsub(/^["\047]|["\047]$/, ""); print; exit }
    found { exit }
  '
}

expect_env() {
  local manifest=$1 name=$2 expected=$3 actual
  actual=$(printf '%s\n' "$manifest" | env_value "$name")
  [[ "$actual" == "$expected" ]] || fail "$name is '$actual', expected '$expected'"
}

expect_failure() {
  local expected=$1 output
  shift
  if output=$(render "$@" 2>&1); then
    fail "rendered, expected an error matching: $expected"
  fi
  [[ "$output" == *"$expected"* ]] || fail "error is '$output', expected: $expected"
}

# Off by default: no SSO settings, no secret
manifest=$(render)
expect_env "$manifest" PLT_SSO_ENABLED false
[[ "$manifest" != *PLT_SSO_ISSUER* ]] || fail 'PLT_SSO_ISSUER rendered while SSO is off'
[[ "$manifest" != *"name: icc-sso"* ]] || fail 'icc-sso Secret rendered while SSO is off'

# Enabled: the variables ICC reads, SSO as the only login method
manifest=$(render "${oidc_values[@]}" \
  --set-string services.icc.sso.scopes='openid profile email offline_access' \
  --set-string services.icc.sso.super_admin_ids=oid-1 \
  --set-string services.icc.sso.correlation.login_claim=oid \
  --set services.icc.login_methods.demo.enable=true)
expect_env "$manifest" PLT_SSO_ENABLED true
expect_env "$manifest" PLT_SSO_CONNECTION_ID acme-entra
expect_env "$manifest" PLT_SSO_ISSUER https://login.microsoftonline.com/tenant-1/v2.0
expect_env "$manifest" PLT_SSO_OIDC_CLIENT_ID client-1
expect_env "$manifest" PLT_SSO_OIDC_SCOPES 'openid profile email offline_access'
expect_env "$manifest" PLT_SSO_REQUIRE_VERIFIED_EMAIL true
expect_env "$manifest" PLT_SSO_SUPER_ADMIN_IDS oid-1
expect_env "$manifest" PLT_SSO_CORRELATION_LOGIN_CLAIM oid
expect_env "$manifest" VITE_SUPPORTED_LOGINS sso
printf '%s\n' "$manifest" | grep -A4 'name: PLT_SSO_OIDC_CLIENT_SECRET' | grep -q 'name: icc-sso' || \
  fail 'PLT_SSO_OIDC_CLIENT_SECRET does not come from the icc-sso Secret'
printf '%s\n' "$manifest" | grep -q "client_secret: $(printf 'secret-1' | base64)" || \
  fail 'icc-sso Secret does not hold the client secret'

# Verification off
manifest=$(render "${oidc_values[@]}" --set services.icc.sso.require_verified_email=false)
expect_env "$manifest" PLT_SSO_REQUIRE_VERIFIED_EMAIL false

# Public client: no secret at all
manifest=$(render "${oidc_values[@]}" \
  --set-string services.icc.sso.client_secret= \
  --set-string services.icc.sso.token_auth_method=none)
expect_env "$manifest" PLT_SSO_OIDC_TOKEN_AUTH_METHOD none
[[ "$manifest" != *PLT_SSO_OIDC_CLIENT_SECRET* ]] || fail 'client secret rendered for a public client'
[[ "$manifest" != *"name: icc-sso"* ]] || fail 'icc-sso Secret rendered for a public client'

# Invalid settings stop the install
expect_failure 'cannot be enabled together with services.icc.login_methods.github' \
  "${oidc_values[@]}" --set services.icc.login_methods.github.enable=true
expect_failure 'services.icc.sso.connection_id is required' \
  "${oidc_values[@]}" --set-string services.icc.sso.connection_id=
expect_failure 'services.icc.sso.connection_id must match' \
  "${oidc_values[@]}" --set-string services.icc.sso.connection_id=Acme
expect_failure 'services.icc.sso.issuer is required' \
  "${oidc_values[@]}" --set-string services.icc.sso.issuer=
expect_failure 'services.icc.sso.issuer must be an https URL' \
  "${oidc_values[@]}" --set-string services.icc.sso.issuer=http://keycloak:8080/realms/icc
expect_failure 'accepts users of any Entra tenant' \
  "${oidc_values[@]}" --set-string services.icc.sso.issuer=https://login.microsoftonline.com/common/v2.0
expect_failure 'services.icc.sso.discovery_url must be an https URL' \
  "${oidc_values[@]}" --set-string services.icc.sso.discovery_url=http://keycloak:8080/realms/icc/.well-known/openid-configuration
expect_failure 'services.icc.sso.client_id is required' \
  "${oidc_values[@]}" --set-string services.icc.sso.client_id=
expect_failure 'services.icc.sso.token_auth_method must be one of' \
  "${oidc_values[@]}" --set-string services.icc.sso.token_auth_method=private_key_jwt
expect_failure 'services.icc.sso.client_secret is required when token_auth_method is client_secret_post' \
  "${oidc_values[@]}" --set-string services.icc.sso.client_secret= \
  --set-string services.icc.sso.token_auth_method=client_secret_post
expect_failure 'services.icc.sso.email_claim upn cannot be verified' \
  "${oidc_values[@]}" --set-string services.icc.sso.email_claim=upn
expect_failure 'services.icc.sso.super_admin_emails needs verified emails' \
  "${oidc_values[@]}" --set services.icc.sso.require_verified_email=false \
  --set-string services.icc.sso.super_admin_emails=admin@example.com

# Groups: off by default, rendered when set
manifest=$(render "${oidc_values[@]}")
expect_env "$manifest" PLT_SSO_MEMBERSHIP_SOURCE none
expect_env "$manifest" PLT_SSO_PROVISIONING invite-only
[[ "$manifest" != *PLT_SSO_GROUPS_CLAIM* ]] || fail 'groups claim rendered without being set'

manifest=$(render "${oidc_values[@]}" \
  --set-string services.icc.sso.membership_source=claims \
  --set-string services.icc.sso.groups_claim=realm_access.roles \
  --set-string services.icc.sso.groups_claim_missing=empty \
  --set-string services.icc.sso.provisioning=mapped-groups)
expect_env "$manifest" PLT_SSO_MEMBERSHIP_SOURCE claims
expect_env "$manifest" PLT_SSO_GROUPS_CLAIM realm_access.roles
expect_env "$manifest" PLT_SSO_GROUPS_CLAIM_MISSING empty
expect_env "$manifest" PLT_SSO_PROVISIONING mapped-groups

expect_failure 'services.icc.sso.membership_source must be one of none, claims' \
  "${oidc_values[@]}" --set-string services.icc.sso.membership_source=scim
expect_failure 'services.icc.sso.groups_claim_missing must be one of refuse, empty' \
  "${oidc_values[@]}" --set-string services.icc.sso.groups_claim_missing=ignore
expect_failure 'services.icc.sso.provisioning must be one of invite-only, mapped-groups' \
  "${oidc_values[@]}" --set-string services.icc.sso.provisioning=everyone
expect_failure 'services.icc.sso.provisioning mapped-groups needs membership_source claims' \
  "${oidc_values[@]}" --set-string services.icc.sso.provisioning=mapped-groups

echo 'SSO tests passed'
