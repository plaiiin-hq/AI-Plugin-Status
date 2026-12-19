# Setting up a Status board the right way

The order below matters. Decisions 1–3 are cheap now and expensive later.

## 0. The premise

**You declare what you have; Status works out what to check.** If you find yourself
hand-writing a probe for a Postgres or a Traefik, you have probably skipped step 2 — the
service-type catalog already knows how to check those.

## 1. Model the estate before writing any probe

Sketch `projects → apps → services → hosts` first, on paper if necessary.

- A **project** becomes a tab. Group by business concern, not by machine. "Trading Platform"
  is a project; `app-01` is not.
- An **app** is what a user would name if it broke. A **service** is a process of that app on
  a host.
- A **host** is a machine. Its own health (CPU, memory, disk, Docker) hangs off the host, not
  off any app.

The two trees are separate on purpose: probes live at `Agents / <host> / <probe>`, and
projects merely `ref` into that. Get the physical tree right and the tabs are cheap to
rearrange later.

## 2. Use service types — do not hand-write probes

Put a `type:` on a service and Status generates its probes:

```yaml
services:
  - name: Database
    type: postgres
    vars: { port: 5432 }
```

`postgres.yml` in the **service-type** catalog declares (this one genuinely does ship in the jar —
service types are not probes, and unlike the probe catalog they were never moved out):

```yaml
name: PostgreSQL
icon: database
category: datastore
params:
  - { key: port, label: Port, default: "5432" }
probes:
  - name: Connection
    type: TCP_CONNECT
    port: ${port}
```

`${port}` is substituted from `vars`. **22 built-in types ship:**

`postgres` · `traefik` · `keycloak` · `grafana` · `jenkins` · `spring-boot` · `github-actions`
· `dockerhub` · `statuspage` · `vercel-status` · and the third-party status pages
(`anthropic-status`, `bitbucket-status`, `cloudflare-status`, `confluence-status`,
`digitalocean-status`, `github-status`, `google-cloud-status`, `google-workspace-status`,
`jira-status`, `npm-status`, `openai-status`, `reddit-status`).

### 🚨 Check the type actually loaded

`ServiceTypeCatalog` logs a load failure and carries on, so **a type that fails to parse is
simply absent** — and a `type:` naming an absent type generates no probes, with no error. On
the board that looks exactly like a service you never configured.

Always confirm before trusting a type:

```bash
curl -s -H "X-API-Key: $STATUS_API_KEY" "$STATUS_URL/api/infrastructure/types" \
  | python3 -c "import json,sys; print(len(json.load(sys.stdin)), 'types loaded')"
```

That number should match the count of types your server ships. If a `type:` you set does
nothing, check this list first — before checking your config.

Deployments built before **2026-08-27** shipped 22 types of which **7 never loaded**
(`postgres`, `spring-boot`, `jenkins`, `grafana`, `github-actions`, `google-cloud-status`,
`google-workspace-status`) — including `postgres`, so the obvious first thing to try silently
did nothing. If your server reports 15, you are on such a build: upgrade, or write the probes
by hand until you do.

### 🚨 A type's `script:` names a catalog probe — which you now have to import

Several built-in types generate a probe with `script: <probe-id>`, and those probe ids do **not**
ship in the jar any more. Across the 22 types the ids used are:

`dockerhub` · `github-actions` · `google-workspace` · `grafana-alerts` · `jenkins` ·
`statuspage` · `traefik`

⚠️ **On a fresh board with no library configured, a `type:` that needs one of these generates a
probe with no script.** `statuspage` alone is what every third-party `*-status` type runs on, so
that is 12 of the 22 types. The symptom is `No script source for probe`, or — worse — a silent
degrade to a plain HTTP check that reports "HTTP 200" while checking nothing.

Confirm the ids a type needs are installed before trusting it:

```bash
curl -s -H "X-API-Key: $STATUS_API_KEY" "$STATUS_URL/api/capabilities" \
  | python3 -c "import json,sys; print(sorted(json.load(sys.stdin)['probeCatalog']))"
```

Anything missing is imported from a library — `GET /api/libraries`, then
`POST /api/libraries/{name}/probes/{id}/import`. See `references/libraries.md`. This is step
zero of a new board now, before the first `type:`.

Custom types live beside the built-ins in the config path, so a type you write once is reusable
across every service of that kind. **Write a type before you write the same probe twice.**

## 3. Join string and approval: how an agent gets onto the board

A new agent needs 2 things, in this order: the server's **join string**, then an admin's
**approval**. Registration is not open: an agent that only knows the server's address is refused.

| Step | Who | What |
|---|---|---|
| 1 | Admin | Copy the join string: **Settings → Agents → "Join an agent" → Copy**, or `joinString` from `GET /api/admin/join` (`STATUS_ADMIN` or `INFRA_ADMIN`) |
| 2 | On the watched machine | Start the agent with `AGENT_JOIN='<join string>'` and `AGENT_NAME=<host name>` |
| 3 | Agent | Checks it is talking to that server, then registers and waits. Its log says `Registration accepted, awaiting admin approval` |
| 4 | Admin | Approve: **Settings → Agents**, or `POST /api/agents/{name}/approve` |

The join string is one line, `https://status.example.com#<server ID>.<secret>`: the server's
address, its ID (the fingerprint of the server's own key) and a secret. It holds the secret, so
treat it like a password.

| What the agent log says | What it means | What to do |
|---|---|---|
| `WRONG SERVER: <address> did not prove it is server <ID>. Nothing was sent, not even the join secret.` | The agent asked the server to sign a random challenge, and the answer did not come from the key the join string names. The address leads to another server, or the server was set up again without its `server-identity.properties`. The agent sends nothing and tries again | Copy the join string again from the server you mean |
| `Cannot reach <address> to verify it: …` | No answer at all. This says nothing about which server it is | Fix the address or the network |
| `The server refused this agent (join_refused): the join secret is wrong or was changed.` | Right server, wrong secret. **Nothing is stored: no entry appears under Settings → Agents** | Copy a fresh join string. An admin may have used **Change secret** |
| `The server refused this agent (join_refused): this server only accepts new agents that have its join string.` | The agent was started with `AGENT_SERVER_URL` only | Set `AGENT_JOIN` |
| `join_rate_limited` | Too many join attempts from this address in an hour (30 by default, wrong secrets count) | Wait an hour, or ask the admin |
| `join_too_many_pending` | Too many unconfirmed agents wait from this address (10 by default) | An admin approves or rejects them first |

- An agent nobody approves is removed after 24 hours (`STATUS_PENDING_AGENT_MAX_AGE_HOURS`, 0 keeps it).
- **Change secret** (`POST /api/admin/join/rotate`) gives a new string. Agents already joined keep working; only new ones need it.
- `GET /api/admin/join` also answers `baseUrlConfigured`. `false` means `STATUS_PUBLIC_URL` is not set and the string carries the address the admin reached the server at, which agents may not be able to reach.
- The server keeps its key and the join secret in `/status/data/server-identity.properties`. Keep that file in the backups: without it every agent needs a new join string.
- An agent approved before join strings existed keeps working with `AGENT_SERVER_URL` alone, without the server check. Give it `AGENT_JOIN` and restart it to pin it to its server.
- `STATUS_AUTO_APPROVE_AGENTS` is `false` in the release bundle, so step 4 is always a person. It only works together with the join secret: with `STATUS_JOIN_SECRET_REQUIRED=false` (the old open registration) it is ignored.

A wrong server and a wrong secret both end with **no agent in the list and nothing on the
board**. The agent's own log (`docker logs status-agent`) is where the reason is.

## 4. Agent or no agent?

| Situation | Use |
|---|---|
| Nothing installed on the box | `target:` — leaves the agent null, so the **server** runs the check |
| Agent installed on the box | `host:`/`port:` decomposed form, or an explicit `agent:` |

🚨 The decomposed `host:`/`port:` form binds the probe to **an agent named after the host**. On
a host with no agent, that agent does not exist and the probe never runs — no result, no
error. On an agentless host, always `target:`.

An agent is required for anything that must run *on* the machine: real SSL expiry, Docker
container state, disk/CPU/memory, log tailing. A server-side JS probe silently degrades to a
plain HTTP check (see trap 4).

Installing an agent needs shell access **on that host**, the `agent/` folder from your
Status distribution and the join string from step 3. You do not need shell on the Status server itself — everything else in
this guide is API or admin UI.

## 5. Turn on `agentProbes` once

```yaml
agentProbes:
  enabled: true
  probes: [system-cpu, system-memory, system-disk, system-location]
  params:
    system-disk: { warn: 85, error: 95 }
```

Every approved agent now runs these with no per-host configuration. This is the cheapest
uniform coverage you will ever get; do it before adding hosts, not after.

## 6. Name probes as if you cannot rename them

The probe **name is the scheduler's reload key**:

- Change a probe's config but keep its name → the change **silently does nothing**.
- Change the name → it re-registers fresh, but its history starts over and it lingers on the
  board as a ghost until you delete it.

Nothing warns you at naming time. Name for what the check *does* ("Web Reachable"), never for
what you wish it did ("SSL Certificate") — see trap 4.

## 7. A sensible first set for a small estate

Per host, via `agentProbes`: `system-cpu`, `system-memory`, `system-disk`,
`docker-services` (if it runs containers).

Per public endpoint: `http-endpoint` — it records `responseMs`, so it doubles as your latency
probe. Give every public URL one.

Per certificate: `ssl-certificate` — **needs an agent** to genuinely check expiry.

Per datastore: the matching service type (`postgres`, …) rather than a hand-rolled TCP probe.

Third parties you actually depend on: add them under `dependencies:` with a `consumers:` list,
so an upstream outage visibly attaches to the apps it degrades rather than looking like your
fault.

## 8. Set thresholds once, centrally

```yaml
thresholds:
  - match: { probe: system-memory }
    warn: 80
    error: 90
  - match: { probe: system-disk }
    field: usedPercent
    warn: 85
    error: 95
```

Better than per-probe params because it applies estate-wide and lives in one place.

## 9. Verify before you believe it

**Dry-run the config before applying it** — writes nothing, and reports unverified refs and
phantom agents up front:

```bash
curl -s -X POST -H "X-API-Key: $STATUS_API_KEY" -H 'Content-Type: application/json' \
     -d @infra.json "$STATUS_URL/api/infrastructure/config?dryRun=true"
```

Every step above can fail silently. After the save:

```bash
set -a && . ~/.plaiiin/status-server/env && set +a   # STATUS_URL + STATUS_API_KEY
K="X-API-Key: $STATUS_API_KEY"
curl -s -H "$K" "$STATUS_URL/api/tree"                    # do the refs resolve?
curl -s -H "$K" "$STATUS_URL/api/probes/history/list"     # 🚨 no history = NEVER RAN
curl -s -H "$K" "$STATUS_URL/api/status"                  # anything not OK?
```

The history check is the one people skip, and it is the only way to see a probe that was
configured, looks present in the tree, and has never executed once.

## The rule that governs all of it

**Never ship a red that cannot go green.** A permanently-failing probe — one needing shell on
a read-only agent, or checking something you will not fix — trains everyone to ignore red,
which destroys the only thing a status board is for.
