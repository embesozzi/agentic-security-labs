## MCP Tool Authorization with FerrisKey Cedar and OpenID AuthZEN

The same lab as [MCP Tool Authorization with OpenID AuthZEN](../mcp-authzen/README.md),
with [FerrisKey](https://ferriskey.rs/) as the OpenID Provider and the AuthZEN PDP.
Agent Gateway is still the AuthZEN Policy Enforcement Point (PEP) in front of the mock
payments MCP server: for every `tools/call` it validates the caller's session, asks
FerrisKey's AuthZEN evaluation endpoint for a decision, and only forwards the call if
it is granted.

FerrisKey decides with its **native Cedar** engine, so the policies are plain Cedar
files and no plugin is needed. The tools, users, roles and decisions are the same as in
the Keycloak lab; see it for an introduction to AuthZEN.

```mermaid
sequenceDiagram
    participant Client
    participant GW as Agent Gateway <br> AuthZEN PEP
    participant FK as FerrisKey <br> AuthZEN PDP
    participant MCP as Payments MCP server

    Client->>GW: tools/call + Bearer JWT (mcp-client)
    GW->>GW: jwtAuth validates the token
    GW->>FK: client_credentials as mcp_proxy<br/>(cached until it expires)
    FK-->>GW: token for mcp_proxy
    GW->>FK: POST /realms/mcp/authzen/access/v1/evaluation<br/><br/>Authorization: Bearer <mcp_proxy token>
    FK-->>GW: 200 {"decision": true|false}
    alt decision == true
        GW->>MCP: Forward tools/call
        MCP-->>GW: Result
        GW-->>Client: Result
    else decision == false
        GW-->>Client: 403 Forbidden
    end
```

**Note:** FerrisKey only answers AuthZEN requests from a service account holding the
`evaluate_authorization` permission, so the gateway calls it with a token of its own
(`mcp_proxy`), not with the user's token. Where the Keycloak lab uses a token exchange,
this lab uses the client credentials grant.

### AuthZEN Evaluation Request

The mapping follows FerrisKey's AuthZEN binding:

```json
  {
    "subject": {"type": "FerrisKey::User", "id": jwt.sub},
    "resource": {"type": "tool", "id": "payments/" + mcp.tool.name},
    "action": {"name": "call_tool"},
    "context": {"agent": jwt.azp}
  }
```

| Field | Keycloak lab | This lab |
|---|---|---|
| `subject` | `user`; Keycloak looks the user up | `FerrisKey::User`; FerrisKey looks the user up with its roles, so the request carries no claims the PDP has to trust |
| `resource` | The tool name, `approve_payment` | `<server>/<tool>`, `payments/approve_payment` |
| `action` | `tools/call` | `call_tool`, FerrisKey's built-in action for MCP tools |

### Setup

[`ferriskey/realm.yaml`](ferriskey/realm.yaml) describes the realm: the roles, the
clients, and the users with their passwords and roles. The `ferriskey-bootstrap`
container imports it with [`ferris-ctl`](https://docs.ferriskey.rs/en/cli/overview),
FerrisKey's CLI, and [`ferriskey/bootstrap-authzen.sh`](ferriskey/bootstrap-authzen.sh)
uses the Admin API for what the CLI has no command for:

| Step | How |
|---|---|
| Realm, roles, clients, users, passwords, the PEP role for `mcp_proxy` | `ferris-ctl realm import` of `realm.yaml` |
| `mcp-client` logs in with `private_key_jwt` | Admin API: registers the public key |
| `mcp_proxy` audience in `mcp-client`'s tokens | Admin API: client scope with an audience mapper |
| Cedar policies, and turning authorization on for the realm | Admin API |
| `mcp_proxy`'s credentials for agentgateway | Admin API: read the generated secret |

The access table is the same as in the Keycloak lab:

| Role               | list_accounts | get_account | create_payment | approve_payment | cancel_payment |
|--------------------|:-:|:-:|:-:|:-:|:-:|
| `payments_user`    | ✓ | ✓ | ✓ | ✗ | ✗ |
| `payments_manager` | ✓ | ✓ | ✓ | ✓ | ✓ |
| `payments_admin`   | ✓ | ✓ | ✓ | ✓ | ✓ |

Three users are configured: `alice` (`payments_user`), `bob` (`payments_manager`),
`carol` (`payments_admin`), with the passwords `alice123`, `bob123` and `carol123`.

### Cedar policies

[`ferriskey/policies/`](ferriskey/policies/) holds two policies. The one for the
approval tools reads:

```cedar
permit (
  principal,
  action == FerrisKey::Action::"call_tool",
  resource in FerrisKey::McpServer::"payments"
)
when {
  ["approve_payment", "cancel_payment"].contains(resource.tool) &&
  (principal in FerrisKey::Role::"{{payments_manager}}" ||
   principal in FerrisKey::Role::"{{payments_admin}}")
};
```

FerrisKey identifies a role in Cedar by its id, not its name, so the policies name the
roles as `{{payments_manager}}` and the bootstrap replaces each placeholder with the
role's id before creating the policy.

### Credentials

FerrisKey generates client secrets and has no way to set one, so the lab avoids them
where it can:

| Client | Authenticates with | Where it comes from |
|---|---|---|
| `mcp-client` (the tests, acting as the agent) | `private_key_jwt`: a short-lived JWT signed with its key | [`ferriskey/mcp-client.key`](ferriskey/mcp-client.key) and `.jwk`, a demo key pair kept in the repo |
| `mcp_proxy` (agentgateway, as the PEP) | Its client secret, in an HTTP Basic header | Generated by FerrisKey, read by the bootstrap and handed to agentgateway in the `ferriskey-secrets` Docker volume |

agentgateway can only sign JWTs for a token exchange, not for the client credentials
grant, so `mcp_proxy` still needs its secret.

The demo key, the FerrisKey admin (`admin` / `admin`) and the secrets encryption key
default to fixed values for this lab only. To change them, copy
[`.env.example`](.env.example) to `.env`.

### Running the example

From the repository root:

```bash
make up-ferriskey     # start FerrisKey, the bootstrap, agentgateway and payments-mcp
make test-ferriskey   # the use cases below
make down             # stop the lab
```

or, with Docker Compose from this folder:

```bash
docker compose up -d --build
```

The first start takes a few minutes, since it builds `ferris-ctl` (see
[Versions](#versions)). `make up-ferriskey` stops any other lab first, since the labs
share ports 3000 and 3001. `make down` also deletes the database and the secrets
volume, so the next start provisions the realm again.

The FerrisKey console is at <http://localhost:5555> (`admin` / `admin`); the `mcp` realm
holds the users, clients and Cedar policies.

### Use cases

[`cli-tests.sh`](../shared/cli-tests.sh) drives one MCP tool call end to end as a given
user. For FerrisKey, point it at FerrisKey's token endpoint and `mcp-client`'s key:

```bash
export IDP_URL=http://localhost:3333
export MCP_CLIENT_KEY=mcp-authzen-ferriskey/ferriskey/mcp-client.key

shared/cli-tests.sh alice list_accounts      # 200 - allowed
shared/cli-tests.sh alice create_payment     # 200 - allowed, creates pay-1
shared/cli-tests.sh alice approve_payment    # 403 - denied
shared/cli-tests.sh bob approve_payment      # 200 - allowed, approves pay-1
shared/cli-tests.sh carol cancel_payment     # 200 - allowed
```

The results are the same as in the Keycloak lab: the PEP doesn't know, or need to know,
which PDP decides or how.

### Versions

| Component | Version | Why |
|---|---|---|
| FerrisKey | `ghcr.io/ferriskey/ferriskey-api:sha-2f1d3b9` (2026-11-25) | `private_key_jwt` is not in a release yet (v0.10.2 predates it). Switch to the first release that has it. |
| `ferris-ctl` | Built from [`embesozzi/ferriskey-cli`](https://github.com/embesozzi/ferriskey-cli) | Fixes logging in with client credentials. The [Dockerfile](ferriskey/Dockerfile) keeps the official image commented, to restore once the fix is released. |

### References

- [FerrisKey](https://ferriskey.rs/) and its [CLI](https://docs.ferriskey.rs/en/cli/overview)
- [MCP Tool Authorization with OpenID AuthZEN](../mcp-authzen/README.md) - the Keycloak version of this lab
- [AuthZEN Authorization API 1.0](https://openid.net/specs/openid-authzen-authorization-api-1_0-ID1.html)
- [RFC 7523](https://www.rfc-editor.org/rfc/rfc7523) - JWT client authentication (`private_key_jwt`)
