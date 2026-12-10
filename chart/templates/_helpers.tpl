{{/*
Expand the name of the chart.
*/}}
{{- define "application.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Platformatic installation namespace
*/}}
{{- define "install.namespace" -}}
{{- coalesce .Values.platformaticNamespace .Release.Namespace "platformatic" }}
{{- end }}

{{/*
All namespaces - returns newline-separated list
*/}}
{{- define "install.allNamespaces" -}}
{{- $appNs := .Values.applicationNamespaces }}
{{- if $appNs }}
{{- range $appNs }}
{{ . }}
{{- end }}
{{- else }}
{{- $defaultNs := include "install.namespace" $ }}
{{ $defaultNs }}
{{- end }}
{{- end }}

{{/*
ImagePullSecret - DockerConfig
*/}}
{{- define "imagePullSecret.dockerConfig" -}}
{"auths":{"{{ .registry | default "docker.io" }}":{"auth":"{{- printf "%s:%s" .user .token | b64enc -}}"}}}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "application.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s" .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "application.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "application.labels" -}}
helm.sh/chart: {{ include "application.chart" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "application.selectorLabels" -}}
app.kubernetes.io/name: {{ include "application.name" . }}
app.kubernetes.io/instance: {{ .name }}
app.kubernetes.io/partition: platformatic
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "application.serviceAccountName" -}}
platformatic
{{- end }}

{{/* External port number */}}
{{- define "service.port" -}}
80
{{- end }}

{{/* External service type */}}
{{- define "service.type" -}}
NodePort
{{- end }}

{{/* ICC database connection names */}}
{{- define "service.icc.databases" -}}
activities cluster_manager cold_storage compliance control_plane cron notifications scaler trafficante traffic_inspector user_manager
{{- end }}

{{/* Database name appended to the base URL when no exact URL is configured */}}
{{- define "service.icc.databaseName" -}}
{{- $database := index . 0 -}}
{{- if eq $database "cold_storage" -}}
risk_cold_storage
{{- else if eq $database "traffic_inspector" -}}
trafficante
{{- else -}}
{{- $database -}}
{{- end -}}
{{- end }}

{{/* Resolve an exact database URL, falling back to the shared base URL */}}
{{- define "service.icc.databaseUrl" -}}
{{- $root := index . 0 -}}
{{- $database := index . 1 -}}
{{- $urls := $root.Values.services.icc.database_urls | default (dict) -}}
{{- $url := get $urls $database -}}
{{- if and (not $url) (eq $database "traffic_inspector") -}}
{{- $url = get $urls "trafficante" -}}
{{- end -}}
{{- if $url -}}
{{- $url -}}
{{- else -}}
{{- $message := printf "services.icc.database_urls.%s or services.icc.database_url is required" $database -}}
{{- $base := required $message $root.Values.services.icc.database_url -}}
{{- $name := include "service.icc.databaseName" (list $database) -}}
{{- printf "%s/%s" $base $name -}}
{{- end -}}
{{- end }}

{{/*
Validate the ICC single sign-on (OIDC) settings. When enabled, SSO is the only
login method: it cannot be enabled together with GitHub or Google. ICC checks
the same rules at startup; failing here stops a wrong setup before it is
installed. See README-ENTERPRISE.md.
*/}}
{{- define "service.icc.sso.validate" -}}
{{- $icc := .Values.services.icc -}}
{{- $methods := $icc.login_methods | default (dict) -}}
{{- $sso := $icc.sso | default (dict) -}}
{{- if dig "enable" false $sso -}}
{{- range $other := list "github" "google" -}}
{{- if dig $other "enable" false $methods -}}
{{- fail (printf "services.icc.sso cannot be enabled together with services.icc.login_methods.%s: SSO is the only login method" $other) -}}
{{- end -}}
{{- end -}}

{{- $connectionId := dig "connection_id" "" $sso | toString -}}
{{- if not $connectionId -}}
{{- fail "services.icc.sso.connection_id is required when SSO is enabled" -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9][a-z0-9_-]{0,63}$" $connectionId) -}}
{{- fail (printf "services.icc.sso.connection_id must match ^[a-z0-9][a-z0-9_-]{0,63}$: lower-case letters, digits, \"-\" and \"_\", at most 64 characters (got %q)" $connectionId) -}}
{{- end -}}

{{- $issuer := dig "issuer" "" $sso | toString -}}
{{- if not $issuer -}}
{{- fail "services.icc.sso.issuer is required when SSO is enabled" -}}
{{- end -}}
{{- if not (hasPrefix "https://" $issuer) -}}
{{- fail (printf "services.icc.sso.issuer must be an https URL (got %q)" $issuer) -}}
{{- end -}}
{{- if regexMatch "^https://login[.]microsoftonline[.]com/(common|organizations|consumers)(/|$)" (lower $issuer) -}}
{{- fail (printf "services.icc.sso.issuer %s accepts users of any Entra tenant: use https://login.microsoftonline.com/<tenant id>/v2.0" $issuer) -}}
{{- end -}}
{{- with dig "discovery_url" "" $sso | toString -}}
{{- if not (hasPrefix "https://" .) -}}
{{- fail (printf "services.icc.sso.discovery_url must be an https URL (got %q)" .) -}}
{{- end -}}
{{- end -}}

{{- if not (dig "client_id" "" $sso) -}}
{{- fail "services.icc.sso.client_id is required when SSO is enabled" -}}
{{- end -}}
{{- $tokenAuthMethod := dig "token_auth_method" "" $sso | toString -}}
{{- if $tokenAuthMethod -}}
{{- if not (has $tokenAuthMethod (list "client_secret_basic" "client_secret_post" "none")) -}}
{{- fail (printf "services.icc.sso.token_auth_method must be one of client_secret_basic, client_secret_post, none (got %q)" $tokenAuthMethod) -}}
{{- end -}}
{{- if and (ne $tokenAuthMethod "none") (not (dig "client_secret" "" $sso)) -}}
{{- fail (printf "services.icc.sso.client_secret is required when token_auth_method is %s" $tokenAuthMethod) -}}
{{- end -}}
{{- end -}}

{{- $requireVerifiedEmail := ne (dig "require_verified_email" true $sso | toString) "false" -}}
{{- $emailClaim := dig "email_claim" "email" $sso | toString -}}
{{- if and $requireVerifiedEmail (ne $emailClaim "email") -}}
{{- fail (printf "services.icc.sso.email_claim %s cannot be verified: use email, or set require_verified_email to false" $emailClaim) -}}
{{- end -}}
{{- if and (not $requireVerifiedEmail) (dig "super_admin_emails" "" $sso) -}}
{{- fail "services.icc.sso.super_admin_emails needs verified emails: name the first super-admin with super_admin_ids instead" -}}
{{- end -}}

{{- $membershipSource := dig "membership_source" "none" $sso | toString -}}
{{- if not (has $membershipSource (list "none" "claims")) -}}
{{- fail (printf "services.icc.sso.membership_source must be one of none, claims (got %q)" $membershipSource) -}}
{{- end -}}
{{- $groupsClaimMissing := dig "groups_claim_missing" "refuse" $sso | toString -}}
{{- if not (has $groupsClaimMissing (list "refuse" "empty")) -}}
{{- fail (printf "services.icc.sso.groups_claim_missing must be one of refuse, empty (got %q)" $groupsClaimMissing) -}}
{{- end -}}
{{- $provisioning := dig "provisioning" "invite-only" $sso | toString -}}
{{- if not (has $provisioning (list "invite-only" "mapped-groups")) -}}
{{- fail (printf "services.icc.sso.provisioning must be one of invite-only, mapped-groups (got %q)" $provisioning) -}}
{{- end -}}
{{- if and (eq $provisioning "mapped-groups") (ne $membershipSource "claims") -}}
{{- fail "services.icc.sso.provisioning mapped-groups needs membership_source claims" -}}
{{- end -}}
{{- end -}}
{{- end }}
