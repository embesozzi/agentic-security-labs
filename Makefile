# Start a lab, then run its use cases. Labs share ports 3000 (agentgateway) and
# 3001 (payments-mcp), so starting one stops the others first.
#
#   make up               # Keycloak default policies
#   make up-cedar         # Cedar policies (Keycloak Cedar provider)
#   make up-ferriskey     # FerrisKey, native Cedar policies
#   make test             # the use cases, against Keycloak (either option)
#   make test-ferriskey   # the use cases, against FerrisKey
#   make logs             # follow the Keycloak lab's logs
#   make logs-ferriskey   # follow the FerrisKey lab's logs
#   make down             # stop every lab

KEYCLOAK       = docker compose -f mcp-authzen/docker-compose.yaml
KEYCLOAK_CEDAR = $(KEYCLOAK) -f mcp-authzen/docker-compose.cedar.yaml
FERRISKEY      = docker compose -f mcp-authzen-ferriskey/docker-compose.yaml
CLI = shared/cli-tests.sh

.PHONY: help up up-cedar up-ferriskey test test-ferriskey logs logs-ferriskey down

help:
	@sed -n '/^$$/q; s/^# \{0,1\}//p' $(firstword $(MAKEFILE_LIST))

up: down
	$(KEYCLOAK) up -d --build --wait agentic-agentgateway payments-mcp

up-cedar: down
	$(KEYCLOAK_CEDAR) up -d --build --wait agentic-agentgateway payments-mcp

up-ferriskey: down
	$(FERRISKEY) up -d --build --wait agentic-agentgateway payments-mcp

# FerrisKey: the token endpoint is on 3333, and mcp-client signs its login with
# its key (private_key_jwt) instead of a secret. Keycloak uses the defaults.
test-ferriskey: export IDP_URL = http://localhost:3333
test-ferriskey: export MCP_CLIENT_KEY = mcp-authzen-ferriskey/ferriskey/mcp-client.key

test test-ferriskey:
	@set -e; \
	echo "== alice (payments_user): list and create allowed, approve denied"; \
	$(CLI) alice list_accounts; $(CLI) alice create_payment; $(CLI) alice approve_payment; \
	echo "== bob (payments_manager): approve allowed"; \
	$(CLI) bob approve_payment; \
	echo "== carol (payments_admin): cancel allowed"; \
	$(CLI) carol cancel_payment

logs:
	$(KEYCLOAK_CEDAR) logs -f

logs-ferriskey:
	$(FERRISKEY) logs -f

down:
	$(KEYCLOAK_CEDAR) down -v --remove-orphans
	$(FERRISKEY) down -v --remove-orphans
