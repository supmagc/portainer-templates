# portainer-templates

Docker Compose stack definitions for a home-lab server (a TrueNAS SCALE box, hostname
`nas`), deployed through Portainer, plus version-controlled config files for that box and
a few other hosts on the network. This repo is the source of truth for *what runs* and
*how it's configured*; the actual container lifecycle (pull/up/down) is driven by
Portainer's own stack UI, not by running `docker compose` from here.

See also: [docs/CONTEXT.md](docs/CONTEXT.md) for the deeper "why" (architecture decisions,
the monitoring migration, known gotchas — split into per-topic files under `docs/`) and
[AGENTS.md](AGENTS.md) for conventions an AI assistant should follow when working in this
repo.

## Layout

```
compose/docker-compose-*.yml   One Portainer stack per file (see below).
hosts/<HOST>/...        Version-controlled config files, mirroring each host's real
                         filesystem 1:1. Deployed with scripts/deploy.ps1.
scripts/deploy.ps1       Interactive/scriptable scp deployer for hosts/.
scratchpad/               Git-ignored. Secrets, host-only files, and drafts — see
                         AGENTS.md for exactly what belongs here vs. hosts/.
logos/                    A couple of icon assets (Emby, Traefik) — not otherwise wired up.
```

## Stacks (`compose/docker-compose-*.yml`)

Each file is `name:`d and deployed as its own Portainer stack. Cross-stack service
access goes through each stack's `default` network, declared `external: true` in the
consumer. Values come from Portainer's per-stack environment UI, not a committed
`.env` — there is no `.env` file in this repo, and there shouldn't be one.

| File | Stack | Contains |
|---|---|---|
| `compose/docker-compose-networking.yml` | `networking` | Traefik (internal), Traefik-Edge (WAN-facing), step-ca (internal CA), whoami |
| `compose/docker-compose-monitoring.yml` | `monitoring` | Prometheus, Grafana, Loki, Promtail, cAdvisor, node-exporter, blackbox-exporter, snmp-exporter, smartctl-exporter, gpu-exporter, redis/mysqld/postgres exporters, one `exportarr` per *arr app, nextcloud/emby/sabnzbd/qbittorrent exporters |
| `compose/docker-compose-multimedia.yml` | `multimedia` | Emby, Jellyfin (trial), Sonarr, Radarr, Lidarr, Bazarr, Organizr, Seerr, Navidrome |
| `compose/docker-compose-downloads.yml` | `downloads` | SABnzbd, qBittorrent, Cleanuparr, Prowlarr, Spotweb, BitMagnet |
| `compose/docker-compose-extras.yml` | `extras` | stash, namer, whisparr |
| `compose/docker-compose-nextcloud.yml` | `nextcloud` | Nextcloud (+ cron/web/onlyoffice/rebuilder sidecars) and its dedicated MariaDB |
| `compose/docker-compose-utilities.yml` | `utilities` | MariaDB, PostgreSQL, Redis, RabbitMQ, Watchtower, phpMyAdmin, Dagu, chromedp, dupeguru, tdarr, Ollama (embeddings), mem0-mcp, SearXNG (web search) (see [docs/household-ai.md](docs/household-ai.md)) |
| `compose/docker-compose-syncthing.yml` | `syncthing` | Syncthing |
| `compose/docker-compose-household.yml` | `household` | Mealie (recipes), Vikunja (tasks), both on the shared `utilities` Postgres; Homarr, Homepage and Dashy dashboards; OpenWebUI (chat, see [docs/household-ai.md](docs/household-ai.md)). Data lives under `/mnt/fastpool/system/household/` as `nas_household` (970) |

### NAS users and groups

Each stack runs as its own `nas_*` role, set through `APP_USER`/`APP_GROUP` in the stack's
Portainer environment. Roles don't share group membership, so a process running as one
role can't `chown` to another without root.

| Name | UID:GID | Used by |
|---|---|---|
| `nas_multimedia` | 910:910 | `multimedia` stack, media library files |
| `nas_processes` | 920:920 | `utilities` stack, Dagu and other processes |
| `nas_extras` | 930:930 | `extras` stack |
| `nas_backup` | 940:940 | backups |
| `nas_nextcloud` | 950:950 | `nextcloud` stack |
| `nas_downloads` | 960:960 | `downloads` stack |
| `nas_household` | 970:970 | `household` stack, data under `/mnt/fastpool/system/household/` |

`nas_household` is deliberately separate from `nas_nextcloud`: the two stacks never share
files, so each owns only its own directory.

Alerting is **native Grafana alerting** (contact point + notification policy configured
in the Grafana UI, alert *rules* provisioned as YAML) — there is no Alertmanager or
Apprise service in this repo; don't reintroduce one without a reason.

## `hosts/` — deployed host config

Each top-level directory under `hosts/` is a hostname (matched against `~/.ssh/config`
`Host` entries — see `scripts/deploy.ps1`). Everything below `hosts/<HOST>/` mirrors that
host's real filesystem exactly: `hosts/nas/mnt/fastpool/system/processes/prometheus/config.yml`
deploys to `nas:/mnt/fastpool/system/processes/prometheus/config.yml`. No separate mapping
file — the path *is* the mapping.

Currently tracked:
- **`nas`** — Grafana provisioning (dashboards, datasources, alert rules), Prometheus
  and blackbox-exporter config, and a handful of host-side scripts (`cron-wrapper.sh`, `zpool-metrics.sh`,
  `snapshot-tasks-metrics.sh`, `cloudsync-tasks-metrics.sh`) that expose TrueNAS-native
  state (ZFS pools, SMART, cron jobs, periodic snapshot/cloud-sync tasks) as node-exporter
  textfile-collector metrics. Also Traefik-Edge's dynamic file-provider config
  (`processes/traefik-edge/dynamic/*.yml`) — one file per WAN-facing `*.bellecerise.be`
  subdomain, each routing to the target container's *published host port* on
  `192.168.1.110` (Traefik-Edge only shares the `networking` stack's `default` network, so
  it can't reach other stacks' containers directly) via a `<name>-public` router
  (`web-secure`, `tls.certResolver: dynu`) plus a `<name>-public-redirect` router (`web` →
  https), since this Traefik instance has no Docker provider/labels wired up. Also
  Dashy's `household/dashy/conf.yml` plus its sub-pages `media.yml` / `infra.yml`
  An `admin` login (password hash from the `DASHY_ADMIN_HASH` token) can edit and save
  config in the browser. Everyone else gets read-only guest access. The next deploy
  overwrites browser edits, so copy the NAS files back here first. The login is only
  checked in the browser, so anyone on the LAN who calls Dashy's save API directly can
  still overwrite the config. Its number tiles are
  `customapi` widgets querying Prometheus's HTTP API through Dashy's proxy, so they need
  no app API keys. The query in each URL must be percent-encoded (a raw `+` becomes a space).
  Widgets that do need a key (*arr calendar feeds, SABnzbd, weather) reference a `DASHY_*`
  env var by name; Dashy's proxy swaps the real value in server-side, so the household
  stack's Portainer env needs `SONARR_API_KEY`, `RADARR_API_KEY`, `LIDARR_API_KEY`,
  `SABNZBD_API_KEY` and `OPENWEATHER_API_KEY`. Anyone who can reach Dashy can use that proxy
  with those keys, so keep Dashy internal-only.
  Also Homepage's `household/homepage/` config (`settings.yaml`, `services.yaml`,
  `widgets.yaml`, `bookmarks.yaml`). It covers the same ground as Dashy, on
  Home / Media / Infra tabs. Its number tiles are `prometheusmetric` widgets querying
  `http://prometheus:9090` directly (plain PromQL, no encoding, at most 4 metrics per
  widget). The Sonarr/Radarr/Lidarr and SABnzbd widgets read `{{HOMEPAGE_VAR_*}}` from the container's env,
  which `deploy.ps1` leaves alone, so they reuse the same household Portainer env keys as
  Dashy, plus `JELLYFIN_API_KEY`, `SEERR_API_KEY`, `QBITTORRENT_USER`,
  `QBITTORRENT_PASSWORD` and `TRUENAS_API_KEY`. Host charts in both dashboards come from the
  household stack's `glances` container (host networking, API only on
  `${NETWORK_INTERFACE}:61208`, no auth). Homepage doesn't watch these files: after a deploy, hit the refresh icon in the
  bottom-right of the page.
- **`openwrt`** — the router (`192.168.0.1` / `192.168.1.1`). Its only tracked file is
  the custom Prometheus Lua collector `usr/lib/lua/prometheus-collectors/openwrt_services.lua`
  (procd service state, dnsmasq and unbound counters — see
  [docs/network.md](docs/network.md#dns--dnsmasq-in-front-of-a-recursive-unbound)). Copy it
  by hand with `scp -O`: dropbear has no SFTP server, so `scripts/deploy.ps1`'s plain
  `scp` (SFTP by default since OpenSSH 9) fails against this host. Router config itself
  stays router-local and is covered by the nightly `openwrt-backup` DAG.
- **`openhabian`** — a native (non-Docker) Raspberry Pi install (`192.168.1.154`) running
  openHAB. Tracked files are `node_exporter`/`promtail` systemd units, Promtail's scrape
  config, and the Caddy `Caddyfile` (reverse-proxies openHAB plus `grafana.` / `influx.`
  subdomains — see [docs/network.md](docs/network.md) for the step-ca/acme.sh cert setup).
  Promtail tails the openHAB core / `events.log` / HabApp logs plus the systemd journal
  and **dual-ships** them to the central Loki *and* a second Loki running locally on the
  Pi (feeds the bundled Grafana's log views) — see
  [docs/openhabian-monitoring.md](docs/openhabian-monitoring.md) → "openHABian log shipping".
  Also tracked: `sdmirror-guard.sh` + `sd{rawcopy,rsync}.service.d/guard.conf`
  `ExecStartPre` drop-ins that refuse to run openHABian's SD-mirroring jobs unless
  the target is really the SanDisk card reader (guards against a `/dev/sda`↔`/dev/sdb`
  USB re-enumeration writing over the SSD), `99-usb-drives.rules` for stable
  `/dev/sdbackup*` + `/dev/ssd*` names, and `oh-deploy-apply` (see below).
  **Amanda backup** is hand-managed here (`etc/amanda/openhab-dir/*` plus the
  `amdump-openhab-dir` / `amandaBackupDB` units) because it runs dual-storage that
  openHABian's template can't express — **do not run `openhabian-config` → Backup →
  Amanda**, it regenerates `amanda.conf` and drops the `nas` storage. See
  [docs/backups.md](docs/backups.md) for the layout and bring-up state. Plus
  `habapp.service`, HabApp `logging.yml`, and the
  Caddy cert-renewal script `acme-renew.sh` + its `acme-renew.{service,timer}`
  (migrated off root's crontab) and logrotate rule.

Deploy with:
```powershell
.\scripts\deploy.ps1                                    # interactive: pick host, then file
.\scripts\deploy.ps1 -DeployHost nas -DeployPath mnt/fastpool/system/processes/prometheus/config.yml
```
It only copies files — restarting/reloading the affected service on the target host is a
manual follow-up step (the script says so on exit, and doesn't guess which service).

**Root-owned paths on non-root hosts:** `nas` is connected to as `root`, so `scp` writes
its real paths directly. `openhabian` is connected to as the unprivileged `openhabian`
user, so `deploy.ps1` detects that (via `ssh -G`), `scp`s the files into
`~/.oh-deploy-stage/<path>`, then runs `sudo /usr/local/sbin/oh-deploy-apply` over
`ssh -t` — one sudo-password prompt per run — which moves them into place as `root:root`
and runs `systemctl daemon-reload` / `udevadm` reload if those trees changed. That helper
is itself tracked at `hosts/openhabian/usr/local/sbin/oh-deploy-apply`; bootstrap it once
by hand (header comment in the script) before `deploy.ps1` can manage it and everything
else.

## What NOT to commit

No tokens, passwords, API keys, or connection secrets anywhere in this repo. Files under
manual/UI-only control (e.g. Grafana's alert *contact point*, which holds a real Pushover
token) are never provisioned as files at all — they're configured by hand in the Grafana
UI and stay that way. See [AGENTS.md](AGENTS.md) for the full secret-handling convention
and where working files with real credentials actually live (`scratchpad/`, git-ignored).
