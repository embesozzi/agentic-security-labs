#!/bin/sh
# FerrisKey counterpart of keycloak/bootstrap-authzen.sh.
# ferris-ctl imports realm.yaml (roles, clients, users with their passwords and
# roles); the Admin API covers what ferris-ctl has no command for (mcp-client's
# private_key_jwt key, audience mapper, Cedar policies in policies/,
# authorization switch).
# mcp_proxy's generated secret is written, as the HTTP Basic credentials
# agentgateway uses, to /bootstrap/mcp_proxy.basic.
set -eu

SERVER=${FERRISKEY_URL:-http://api:3333}
REALM=mcp
DIR=/opt/ferriskey

log() { echo "[$(date '+%H:%M:%S')] $*"; }
api()    { curl -sS --fail-with-body -X "$1" "$SERVER/realms/$REALM$2" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' ${3:+-d "$3"}; }
master() { curl -sS --fail-with-body -X "$1" "$SERVER/realms/master$2" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' ${3:+-d "$3"}; }
client_uuid() { api GET /clients | jq -r --arg c "$1" '.data[] | select(.client_id == $c) | .id'; }

until curl -sf -o /dev/null "$SERVER/realms/master/.well-known/openid-configuration"; do sleep 2; done

log "Logging in as the admin"
TOKEN=$(curl -sf "$SERVER/realms/master/protocol/openid-connect/token" -d grant_type=password -d client_id=admin-cli \
  --data-urlencode "username=${FERRISKEY_USER:-admin}" --data-urlencode "password=${FERRISKEY_PASSWORD:-admin}" \
  | jq -r .access_token)

# ferris-ctl runs as `automation`, a service account in master holding
# master-realm (manage_realm), and logs in with client credentials. A fresh
# FerrisKey only has the admin user, so the admin creates that client once.
if ! AUTOMATION=$(master GET /clients | jq -re '.data[] | select(.client_id == "automation") | .id'); then
  log "Creating the automation client for ferris-ctl"
  AUTOMATION=$(master POST /clients '{"client_id":"automation","name":"automation","client_type":"confidential",
    "service_account_enabled":true,"enabled":true}' | jq -r .id)
  SA=$(master GET "/users?limit=100" | jq -r '.data[] | select(.username == "service-account-automation") | .id')
  master POST "/users/$SA/roles/$(master GET /roles | jq -r '.data[] | select(.name == "master-realm") | .id')" > /dev/null
fi
AUTOMATION_SECRET=$(master GET "/clients/$AUTOMATION/client-secret" | jq -r .client_secret)

# ferris-ctl reads its login from the environment (FERRISKEY_URL is set by compose)
export FERRISKEY_CLIENT_ID=automation FERRISKEY_CLIENT_SECRET="$AUTOMATION_SECRET" FERRISKEY_REALM=master

# The API calls below run as automation too: FerrisKey grants a new realm's
# admin role to the identity that creates it.
TOKEN=$(curl -sf "$SERVER/realms/master/protocol/openid-connect/token" -u "automation:$AUTOMATION_SECRET" \
  -d grant_type=client_credentials | jq -r .access_token)

if api GET "" > /dev/null 2>&1; then
  log "Realm '$REALM' already exists, skipping provisioning"
else
  log "Importing realm, roles, users and clients"
  # The import summary ends with the client secrets; keep them out of the logs.
  ferris-ctl realm import --from config --file "$DIR/realm.yaml" | sed '/client secrets:/,$d'

  # The realm's admin role went to automation, its creator; give it to the
  # master admin too, so the realm stays manageable from the console.
  ferris-ctl user assign-role "${FERRISKEY_USER:-admin}" "$REALM-realm" --client "$REALM-realm" --realm master

  # mcp-client authenticates with a JWT signed by its own key (private_key_jwt),
  # so the tests need no generated secret. mcp-client.jwk/.key are a demo key
  # pair kept in the repo: never reuse them outside this lab.
  log "Registering the mcp-client public key (private_key_jwt)"
  api PATCH "/clients/$(client_uuid mcp-client)" "$(jq -c \
    '{token_endpoint_auth_method:"private_key_jwt", jwks:{keys:[.]}}' "$DIR/mcp-client.jwk")" > /dev/null

  log "Adding audience mapper (mcp_proxy) to mcp-client"
  SCOPE=$(api POST /client-scopes '{"name":"mcp-proxy-audience","protocol":"openid-connect"}' | jq -r '.data.id // .id')
  api POST "/client-scopes/$SCOPE/protocol-mappers" '{"name":"mcp-proxy-audience","mapper_type":"oidc-audience-mapper",
    "config":{"included.client.audience":"mcp_proxy","id.token.claim":"false","access.token.claim":"true"}}' > /dev/null
  api PUT "/clients/$(client_uuid mcp-client)/default-client-scopes/$SCOPE" > /dev/null

  # A Role entity is keyed by the role's id: fill the {{role}} placeholders.
  log "Creating Cedar policies and enabling authorization"
  ROLES=$(api GET /roles | jq -r '.data[] | select(.client_id == null) | "s/{{\(.name)}}/\(.id)/g"')
  for policy in "$DIR"/policies/*.cedar; do
    api POST /authz/policies "$(sed "$ROLES" "$policy" | jq -Rs --arg n "$(basename "$policy" .cedar)" \
      '{name:$n, enabled:true, body:{type:"static", source:.}}')" > /dev/null
  done
  api PUT /authz/state '{"enabled":true}' > /dev/null
fi

# HTTP Basic credentials agentgateway uses for its client_credentials call.
# `ferris-ctl client secret` logs in as the client it is asked about, so the
# secret is read through the API.
log "Writing the mcp_proxy credentials to /bootstrap/mcp_proxy.basic"
umask 077
MCP_PROXY_SECRET=$(api GET "/clients/$(client_uuid mcp_proxy)/client-secret" | jq -r .client_secret)
printf '%s' "mcp_proxy:$MCP_PROXY_SECRET" | base64 | tr -d '\n' > /bootstrap/mcp_proxy.basic
# agentgateway runs as a non-root user (uid 65532): make it the file's owner.
chown 65532 /bootstrap/mcp_proxy.basic
log "Bootstrap complete"
