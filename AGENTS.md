# Working in this repo as an AI agent

Conventions for Claude (or any other agent) picking this repo back up. This is about
*how* to work here — see [README.md](README.md) for what the repo contains and
[docs/CONTEXT.md](docs/CONTEXT.md) (and its per-topic files) for why it's shaped the way
it is.

## Environment

- Dev machine is **Windows**; PowerShell is the primary shell, the Bash tool (Git Bash /
  POSIX) is also available — pick whichever fits the command, don't assume Unix-only
  syntax works in PowerShell or vice versa.
- The actual target is a **TrueNAS SCALE box** (host `nas`) plus a couple of other
  network hosts (currently `openhabian`, a native Raspberry Pi). You cannot reach them
  directly — all host-side work happens via `scripts/deploy.ps1` (scp) plus asking the
  user to run/restart things, or via the Grafana MCP server for live read access to the
  running Prometheus/Grafana instance.
- A **Grafana MCP server** is configured (`.mcp.json`, git-ignored — it holds a real
  service-account token) and connected. Use it to query live Prometheus/Loki data,
  inspect dashboards, and check alert rules *before* writing PromQL or dashboard JSON —
  this caught real bugs (see docs/monitoring.md's `job`/`exported_job` collision) that would have
  been invisible from source alone.

## The core repo convention

`hosts/<HOST>/<absolute-destination-path>` mirrors each host's real filesystem exactly.
There is no separate mapping table — when adding a new tracked file, its path under
`hosts/<HOST>/` *is* its eventual path on that host, so just place it correctly the first
time. Deploy with `scripts/deploy.ps1` (interactive, or `-DeployHost`/`-DeployPath` for a
one-shot). The script only copies files; it never restarts or reloads a service —
say so explicitly when telling the user a change needs one.

## Secret handling — non-negotiable

- **Never commit secrets.** No tokens, passwords, API keys, or connection strings under
  `hosts/`. Template config files with a `{{TOKEN_NAME}}` placeholder (see `.token.example`
  for the list) instead of a real value or an ad-hoc `CHANGE_ME`. `scripts/deploy.ps1`
  fills placeholders in from the git-ignored `.tokens` file (root, `KEY=value` per line,
  copy `.token.example` to start one) before scp'ing, and **aborts the deploy** if a
  `{{...}}` survives substitution rather than ship a literal placeholder to a host — so a
  file can be redeployed freely without ever stomping the real value already on the host.
  Token names must be UPPER_SNAKE (matched case-sensitively); lowercase/camelCase
  `{{label}}` (Grafana legends, Go templates) is left alone, and so are Homepage's own
  `{{HOMEPAGE_VAR_*}}` / `{{HOMEPAGE_FILE_*}}` (filled from the container's env at runtime).
- **Never persist a secret the user pastes into chat**, into a file, memory, or anywhere
  else — flag it immediately instead (e.g. "that TrueNAS output includes a live B2 key —
  I won't write it anywhere"). This has come up for real: a pasted `midclt cloudsync.query`
  response contained a live Backblaze B2 credential; it was flagged and never touched by
  the parser scripts that consume that same command's output.
- Real secrets and local state live in **root-level git-ignored files**, not
  `scratchpad/` (that's for temporary files, plans, and drafts) — `.tokens` (deploy
  substitution values), `.mcp.json` (Grafana service-account token), and
  `.deploy-state.json` (local deploy-picker state).
- Before writing a script that touches TrueNAS's `midclt` output or any similar API that
  returns credentials mixed in with other data, read the *whole* response shape first and
  design the parser to explicitly avoid the credential-bearing fields (see
  `cloudsync-tasks-metrics.sh` for the pattern and its header comment).

## Verify before writing

Don't guess Docker image names/tags, exporter config schemas, or PromQL label names from
memory or pattern-matching — confirm them first, via web search for anything external
(image tags, an app's actual metrics/API surface) or a live Grafana MCP query
(`query_prometheus`, `list_prometheus_label_values`, `list_prometheus_metric_names`) for
anything about this specific running stack. Multiple earlier guesses in this project were
wrong and caught only this way — treat verification as the default step, not a fallback
for when something looks unusual.

## Comments in infra/config files

Keep inline comments in config/infra files (compose files, `prometheus/config.yml`,
`rules.yml`, dashboards, scripts) to a minimum. A comment there earns its place only by
being *actionable*: a value the user needs to adjust, an optional setting worth toggling,
a `VERIFY:` / `TODO:` for something unconfirmed, or a real footgun for whoever next edits
that line. Explanatory background — why a decision was made, how a mechanism works, what
was investigated — goes in `docs/`, not mixed into the configuration. If you're writing
more than a line or two of prose into a config file, move it to the relevant `docs/` file
and leave at most a one-line pointer. The user does not want permanent documentation
living alongside the config.

## Dashboard/table-panel pattern

When a table panel combines more than one Prometheus query into one row per entity, use
Grafana's `joinByField` transform with an explicit `byField` key — not `merge`, which
breaks silently on asymmetric label sets (see docs/monitoring.md for the specific bugs this
caused). Strip `__name__` (and any other label that isn't identical across every target,
e.g. `datid` on only one of them) with an `organize` step placed *before* `joinByField`, not
after — once the join runs, colliding field names from different targets already got
renamed to `__name__ 1`/`__name__ 2` etc., so an exclude naming plain `__name__` silently
matches nothing. See docs/monitoring.md for a worked example. Watch for any label literally
named `job` on a custom/textfile-collector metric — it collides with Prometheus's own
scrape-config meta-label and gets silently renamed to `exported_job`.

## Alert rules: list everything checked, filter in the threshold

Every Grafana alert rule must make its instance list show *all* entities it checks, each
with its current value, not only the ones that are firing. Put the firing condition in the
threshold expression (C), never in the PromQL query: use `up`, not `up == 0`. If a metric
only exists once something has gone wrong (e.g. Dagu's `status="failed"` series), zero-fill
it in the query so healthy entities still appear, as in `DaguDagRunFailed`:
`sum by (dag) (m{status="failed"}) or 0 * sum by (dag) (m)`. Filtering to scope the
population is fine (`and scheduled_job_enabled == 1`); filtering by the alert's own
threshold is not. Without this, a healthy system shows an empty list and it's impossible to
see what is monitored. Limit: an entity with no series at all can't be listed.

## Git

- Current branch is `master`. Branch before committing unless the user says otherwise;
  don't push unless asked.
- Commit messages / PR bodies: follow whatever the harness's own instructions say for
  attribution trailers — don't hand-roll a different convention.

## Scope discipline

This project has a habit of surfacing latent issues in adjacent code while fixing
something else (e.g. noticing other dashboards use the same `merge` pattern that was just
fixed elsewhere). The established pattern is: **only act on what's explicitly asked**;
mention a spotted-but-out-of-scope issue in passing if it's cheap to flag, but don't fix
it unprompted. If in doubt about scope, ask rather than expanding the change.
