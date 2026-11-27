#!/usr/bin/env bash
# Call one MCP tool through agentgateway as a given user. Each tool has a
# canned set of arguments below, so you don't need to pass any JSON for the
# common case - only if you want to override it.
set -euo pipefail

usage() {
  cat <<EOF
Usage: $(basename "$0") <user> <tool> [json-args]

  ./cli-tests.sh alice list_accounts     # allowed - any role
  ./cli-tests.sh alice create_payment    # allowed - creates pay-1
  ./cli-tests.sh alice approve_payment   # denied  - payments_user can't approve
  ./cli-tests.sh bob   approve_payment   # allowed - payments_manager can

  ./cli-tests.sh bob approve_payment '{"payment_id":"pay-2"}'   # override the args

Users: alice (payments_user)  bob (payments_manager)  carol (payments_admin)
Tools: list_accounts  get_account  create_payment  approve_payment  cancel_payment
EOF
}

if [[ $# -lt 2 ]]; then
  usage
  exit 1
fi

# Defaults match mcp-authzen (Keycloak), where mcp-client has a fixed secret.
# For another IdP set IDP_URL, and MCP_CLIENT_SECRET or, for a private_key_jwt
# client (mcp-authzen-ferriskey), MCP_CLIENT_KEY: the key that signs its login.
IDP_URL="${IDP_URL:-${KEYCLOAK_URL:-http://localhost:7080}}"
GATEWAY_URL="${GATEWAY_URL:-http://localhost:3000}"
MCP_CLIENT_SECRET="${MCP_CLIENT_SECRET:-mcp-client-secret}"
MCP_CLIENT_KEY="${MCP_CLIENT_KEY:-}"

USER="$1"
TOOL="$2"
ARGS="${3:-}"
if [[ -z "$ARGS" ]]; then
  case "$TOOL" in
    list_accounts)   ARGS='{}' ;;
    get_account)     ARGS='{"account_id":"acct-checking"}' ;;
    create_payment)  ARGS='{"account_id":"acct-checking","amount":42,"recipient":"bob"}' ;;
    approve_payment) ARGS='{"payment_id":"pay-1"}' ;;
    cancel_payment)  ARGS='{"payment_id":"pay-1"}' ;;
    *)               ARGS='{}' ;;
  esac
fi

# private_key_jwt (RFC 7523): a short-lived JWT signed with the client's key
# replaces the secret.
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
client_assertion() {
  local now header payload
  now=$(date +%s)
  header=$(printf '{"alg":"RS256","typ":"JWT","kid":"mcp-client"}' | b64url)
  payload=$(printf '{"iss":"mcp-client","sub":"mcp-client","aud":"%s","iat":%d,"exp":%d,"jti":"%s"}' \
    "$1" "$now" $((now + 60)) "$(openssl rand -hex 16)" | b64url)
  printf '%s.%s.%s' "$header" "$payload" \
    "$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$MCP_CLIENT_KEY" | b64url)"
}

TOKEN_URL="$IDP_URL/realms/mcp/protocol/openid-connect/token"
if [[ -n "$MCP_CLIENT_KEY" ]]; then
  CLIENT_AUTH=(-d client_id=mcp-client
    -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer
    -d "client_assertion=$(client_assertion "$TOKEN_URL")")
else
  CLIENT_AUTH=(-u "mcp-client:$MCP_CLIENT_SECRET")
fi

TOKEN=$(curl -s "$TOKEN_URL" "${CLIENT_AUTH[@]}" \
  -d grant_type=password -d "username=$USER" -d "password=${USER}123" -d scope=openid \
  | jq -r .access_token)
[[ "$TOKEN" != null ]] || { echo "Error: could not get a token for $USER" >&2; exit 1; }

# MCP over streamable HTTP is session-based: initialize first and reuse the
# Mcp-Session-Id it returns for the actual tool call.
SESSION=$(curl -si "$GATEWAY_URL/mcp" \
  -H "authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"cli-tests","version":"1.0"}}}' \
  | grep -i '^mcp-session-id:' | tr -d '\r' | awk '{print $2}') || true
[[ -n "$SESSION" ]] || { echo "Error: no MCP session from agentgateway" >&2; exit 1; }

curl -s -o /dev/null "$GATEWAY_URL/mcp" \
  -H "authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' -H "mcp-session-id: $SESSION" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}'

echo "user=$USER tool=$TOOL args=$ARGS"
curl -s -w '\nHTTP %{http_code}\n' "$GATEWAY_URL/mcp" \
  -H "authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' -H "mcp-session-id: $SESSION" \
  -d "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$TOOL\",\"arguments\":$ARGS}}"
