# Network

The OpenWrt router's zone/firewall layout, the SNMP bring-up chain, and the openHABian
reverse proxy plus its step-ca / acme.sh certificate. Read this before touching firewall
rules, the SNMP jobs, or the Pi's Caddy config.

## VLANs and fixed addresses

The OpenWrt router terminates one interface per VLAN; its address on each is `.1`.

| VLAN | Zone | Subnet | Router IP | Holds |
|---|---|---|---|---|
| 0 | `admin` | 192.168.0.0/24 | 192.168.0.1 | switch, APs, admin desktop |
| 1 | `lan` | 192.168.1.0/24 | 192.168.1.1 | NAS, openHABian Pi, openHAB field-bus devices |
| 2 | `guest` | 192.168.2.0/24 | 192.168.2.1 | isolated — no `lan`→`guest` forward |
| 3 | `work` | 192.168.3.0/24 | 192.168.3.1 | isolated — no `lan`→`work` forward |
| — | `iot` | — | — | zone defined but no interface attached (forwarding rules are no-ops) |
| — | `vpn` | — | — | WireGuard |
| — | `wan` | — | — | PPPoE uplink |

> The VLAN numbers above are the user's labels. Earlier notes recorded `admin` as 802.1Q
> **VLAN 99** — confirm the real tag vs. the label before relying on either. Confirmed
> 2026-09-15: `guest`/`work`'s real tags are **20**/**30** (from the SQM config's
> `br-lan.20`/`br-lan.30` interfaces), not the `2`/`3` shorthand used above — same gap.

Fixed device addresses:

| Device | IP | VLAN | Notes |
|---|---|---|---|
| OpenWrt router | 192.168.0.1 / .1.1 / .2.1 / .3.1 | admin / lan / guest / work | one IP per VLAN interface |
| NAS (`nas`) — main | 192.168.1.101 | lan | TrueNAS SCALE host |
| NAS — docker | 192.168.1.110 | lan | container / Traefik (internal) services |
| NAS — nfs | 192.168.1.111 | lan | NFS exports |
| NAS — edge | 192.168.1.112 | lan | Traefik-Edge (WAN-facing) |
| JetStream switch | 192.168.0.2 | admin | TP-Link T1600G-28PS (SNMP: `if_mib`) |
| EAP1 | 192.168.0.3 | admin | TP-Link EAP AP (SNMP: `if_mib`) |
| EAP2 | 192.168.0.4 | admin | TP-Link EAP AP (SNMP: `if_mib`) |
| EAP3 | 192.168.0.5 | admin | TP-Link EAP AP (SNMP: `if_mib`) |
| openHABian Pi | 192.168.1.154 | lan | openHAB host (also `openhabian.bellecerise.local`) |
| Wago Modbus | 192.168.1.150 | lan | openHAB field bus — Modbus/TCP |
| Entec DMX | 192.168.1.151 | lan | openHAB field bus — DMX lighting gateway |
| OneWire | 192.168.1.153 | lan | openHAB field bus — 1-Wire gateway |

All of these are the `blackbox-icmp` target list — see
[endpoint-probes.md](endpoint-probes.md#icmp-reachability-probes-network-hosts).

## Network/firewall topology (OpenWrt router)

Zones (subnets and per-VLAN router IPs are in the table above): `wan`, `lan` (NAS lives
here), `guest`, `work`, `admin`, `iot`, `vpn`. **`admin` is not purely
network-gear** — it also carries the user's administration desktop, which is why some
`lan`→`admin` forwards exist for desktop-specific apps (Phone Link, LocalSend) alongside
the switch/AP-oriented ones (like the SNMP rule below). When a rule in `admin` looks odd
for "just switches/APs," consider the desktop before assuming it's dead weight.

Open items from the last firewall review (not yet acted on): an `iot` zone with no
interface actually attached to it (its forwarding rules are currently no-ops); Emby/Seerr
WAN DNAT rules that may be redundant now that Traefik-Edge fronts 80/443 with real TLS;
and four guest/work DNS rules that are disabled and point at resolvers whose reachability
hasn't been confirmed.

Resolved since that review: the `Allow-NTP-from-LAN` rule's `src 'wan'` (was a copy/paste
bug exposing router NTP to the internet) has been corrected to `lan`.

**Monitoring ICMP allows:** the `blackbox-icmp` job (see
[endpoint-probes.md](endpoint-probes.md#icmp-reachability-probes-network-hosts)) pings infra hosts
from the NAS on `lan`. The `lan`→`admin` **ICMP** allow needed for the `admin` VLAN
targets (router `192.168.0.1`, switch, APs) has been added — the SNMP rule only permitted
UDP/161. The `guest` / `work` router IPs (`192.168.2.1` / `192.168.3.1`) still have no
`lan`→`*` forward; decide per target whether it's worth a rule or should be dropped from
the job.

## DNS — dnsmasq in front of a recursive unbound

**Why (2026-12-12):** Cloudflare stops answering 1.1.1.1 for Belgian IPs on
**2027-01-02**. Google and Cisco (OpenDNS) are under the same Brussels order to block
sites in their public resolvers. Before this change the router forwarded everything to
those three over DoH (`https-dns-proxy` on 127.0.0.1:5053-5055). The goal is
self-reliant, unfiltered resolution: unbound walks the DNS tree from the root servers
itself, so no public resolver is involved. ISP DNS blocks don't apply either, because
they only exist in the ISP's own resolvers. Checked on 2026-12-12: the router reaches
the roots over IPv4 and IPv6, with no port-53 interception.

**Layout:**

```
lan / admin clients → dnsmasq :53 (DHCP, local names, address= overrides, acme forward, adblock)
   strict-order     → 1. unbound 127.0.0.1#1053 (full recursion + DNSSEC)
                    → 2. https-dns-proxy 127.0.0.1#5053 → Quad9 "Unsecured" (dns10.quad9.net)
                    → 3. https-dns-proxy 127.0.0.1#5054 → DNS4EU "Unfiltered" (court-ordered blocks apply)
```

- **adblock is unchanged.** It keeps its dnsmasq backend and blocks before anything is
  forwarded, whichever upstream answers.
- **unbound listens on loopback only.** Clients can't query it directly and skip adblock.
- **dnsmasq answers about 79% of lookups itself** (its cache, local names, adblock). Of the
  rest, unbound answers about 20% from its own cache, so roughly 18% of household lookups
  need a full recursive lookup (measured over 6 hours on 2026-12-13).
- **`strict-order` is mandatory.** Without it, dnsmasq sends queries to whichever upstream
  answered fastest, re-checking every 50 queries or 20 seconds (`FORWARD_TEST` /
  `FORWARD_TIME` in dnsmasq's `config.h`). A public resolver with a warm cache would win
  most of those checks while unbound is healthy.
- **How strict-order fails over** (dnsmasq 2.93 `forward.c`, confirmed with a throwaway
  dnsmasq on port 5399):
  - **unbound down:** dnsmasq only moves to the next server when the *device* retries, and
    it never remembers that unbound is down. While unbound is out, every lookup dnsmasq
    can't answer itself waits one retry (about 5 s with drill). `fast-dns-retry` doesn't
    help: it resends to the same server.
  - **unbound answers SERVFAIL** (DNSSEC-broken or dead domains): dnsmasq immediately tries
    Quad9, then DNS4EU, so those names leak to the fallbacks. When the last one also
    answers SERVFAIL, **the device gets no answer at all** and times out (15 s with drill)
    instead of failing fast. Accepted on 2026-12-13. It's also why there's no blackbox
    DNSSEC probe through dnsmasq: the collector checks DNSSEC on unbound directly.
- **https-dns-proxy must never edit dnsmasq.** `dnsmasq_config_update` must be `'-'`. `'0'`
  means "dnsmasq instance 0", not off (`is_alnum` in its init script). An unset option
  defaults to `'*'` (all instances). Either way, every start of https-dns-proxy (boot,
  every WAN up event) would add its ports to dnsmasq's server list. Its `stop` also
  restores any `doh_backup_server` list from `/etc/config/dhcp`; those `doh_*` options
  were deleted on 2026-12-13.
- **The DoH URLs** come from the package's own `/usr/share/https-dns-proxy/providers.json`.
  Mullvad was dropped: it announced its public DNS would close on 2026-11-02 (and sponsors
  Quad9 instead).
- **dnsdist was tried and removed (2026-12-13).** It fails over properly (health checks,
  an ordered list, SERVFAIL passed straight back to the device). It was removed because of
  its cost: 78 MB RSS and about 4.1 MB of flash for `dnsdist-full` with its libraries
  (ipk sizes are compressed, so they understate this), and no LuCI page.
- **`guest` / `work` are unchanged.** They still hand out 8.8.8.8 and so get the Belgian
  blocklist.

**Trade-off:** queries now leave the router unencrypted, so the ISP can read the ones
that miss the cache. Before, they were encrypted to one provider. Query minimisation
limits what each DNS server learns, and DNSSEC lets unbound reject forged answers for
domains that sign their records.

**Status:** unbound 1.26.2 was installed and tested side by side on 2026-12-12: DNSSEC,
IPv6, private-IP answers, latency (25–111 ms uncached, 0 ms cached). dnsmasq was switched
to `server=127.0.0.1#1053` only, with `cachesize 1000`, on **2026-12-12 at 18:08**. The
before/after lookup checks were identical. On 2026-12-13 dnsdist was in front of unbound
for a few hours. The strict-order chain above, with the two https-dns-proxy instances,
replaces it: **written on 2026-12-13, NOT deployed yet.**

**unbound config** (`/etc/config/unbound` and `/etc/unbound/unbound_srv.conf`, router-local,
not in this repo). The settings that differ from the package defaults:

| Setting | Value | Why |
|---|---|---|
| `listen_port`, `interface_auto` | `1053`, `0` | `unbound_srv.conf` adds `interface: 127.0.0.1` / `::1`. With `interface_auto 1`, unbound binds every address. |
| `dhcp_link`, `add_local_fqdn` | `none`, `0` | dnsmasq keeps DHCP names ("serial dnsmasq" in the package README). |
| `domain`, `domain_type` | `bellecerise.local`, `static` | Unknown `.local` names get a local NXDOMAIN instead of going to the roots. |
| `rebind_protection` | `0` | Matches dnsmasq's deliberate `rebind_protection=0`. At `1`, unbound strips private-IP answers from public DNS. |
| `validator`, `validator_ntp` | `1`, `1` | DNSSEC. Date checks are skipped until the clock syncs (see the chrony note below). |
| `recursion`, `query_minimize` | `aggressive`, `1` | Prefetch on, non-strict query minimisation. |
| `resource`, `num_threads` | `medium`, `1` | About 16 MB of cache; unbound uses about 13 MB RSS when idle. |
| `unbound_control` | `1` | Plain-text control socket on 127.0.0.1:8953. The Prometheus collector depends on it. |
| `iface_trig` | `lan`, `admin` | **Not `wan`:** unbound reloads on these interfaces' up events, and a reload on every PPPoE reconnect would empty its cache. |
| `unbound_srv.conf` | `serve-expired: yes`, `serve-expired-ttl: 86400`, `serve-expired-client-timeout: 1800` | Answers from stale cache for up to a day when a site's DNS servers are unreachable. |

**Gotchas found on 2026-12-12:**

- **opkg keeps an existing conffile.** If `/etc/config/unbound` already exists, opkg
  leaves it alone and writes the package default as `unbound-opkg`. A forwarding config
  left over from 2023 was still on the router; its copy is `/root/unbound.config.2023`.
  The package also starts itself on install, so write the config *before* installing,
  or it starts on port 53 next to dnsmasq.
- **chrony works with `validator_ntp`.** `/usr/sbin/chrony-hotplug` fires
  `hotplug.ntp ACTION=stratum` after `chronyc waitsync 300`. unbound's
  `/etc/hotplug.d/ntp/25-unbound` then writes `/var/lib/unbound/hotplug.time` and
  restarts unbound with full date checks. If the clock doesn't sync within 5 minutes,
  unbound keeps `val-override-date: -1` until the next reboot. To fix that by hand, run
  `ACTION=stratum sh /etc/hotplug.d/ntp/25-unbound`. The same applies the first time
  unbound is installed on a router that synced long ago.
- **Saving the unbound page in LuCI restarts unbound and empties its cache.** It keeps
  options that LuCI has no field for. Its only changes were adding `enabled '1'` and
  `iface_trig 'admin'`, and dropping two options that were already at their defaults.

**Monitoring.**

- **Router collector:** the custom Lua collector
  `hosts/openwrt/usr/lib/lua/prometheus-collectors/openwrt_services.lua` adds metrics to
  the existing `job="openwrt"` scrape.
  - `openwrt_service_running{service,procd_instance}`: every procd instance, plus an
    `instance="missing"` row for any expected service that has no instance.
  - `openwrt_dnsmasq_*_total`: counters from `ubus call dnsmasq metrics`.
  - `openwrt_unbound_*`: `up`, queries, cache hits and misses, answers per response code,
    bogus and stale answers, and recursion time. Read from the control socket over
    luasocket with a 2-second timeout, so a hung unbound can't block the scrape.
  - `openwrt_dns_upstream_up{upstream,server}`: one real `example.com` query from the
    router to each entry of the strict-order chain. This catches a fallback that has
    quietly stopped working, for example a provider withdrawing from Belgium.
  - `openwrt_unbound_dnssec_validating`: 1 when unbound answers `dnssec-failed.org` with
    SERVFAIL.
  - These DNS probes are listed in `DNS_PROBES`. They are sent in parallel, with a
    3-second limit; keep the ports in step with dnsmasq's server list. Each scrape costs
    about 10 ms: unbound and the proxies answer from cache.
  - The OpenWrt Lua exporter has no process or service collector of its own, and no feed
    package covers procd, dnsmasq or unbound.
- **Probes from the NAS:** see
  [endpoint-probes.md](endpoint-probes.md#dns-probes-router).
- **Alerts:**
  - `OpenWrtServiceDown`: excludes the one-time jobs `adblock`, `urandom_seed` and
    `chronyd/instance2`. procd's `respawn` flag can't tell services from one-time jobs:
    chronyd, miniupnpd, smcroute, urngd and ubihealthd are real services without it.
  - `UnboundNotResponding` (critical): the control socket or the `example.com` test query
    has failed for 2 minutes. This means the household is on the slow fallback path.
  - `DnssecNotValidating` (warning, after 10 minutes). It is held back while the control
    socket is down.
  - `DnsCheckFailing`: the resolve and adblock probes through dnsmasq.
  - `DnsFallbackDown` (warning, after 15 minutes): an https-dns-proxy instance stopped
    answering.
  - These are in addition to the existing `TargetDown` for the exporter itself.
- **Dashboard:** the Network Details dashboard has a DNS and router-services section.
- **Failure drills** (written, not run yet): [dns-drills.md](dns-drills.md).
- **Installing or updating the collector:** copy it with `scp -O`, because the router has
  no SFTP server and `scripts/deploy.ps1`'s plain `scp` fails against it. Check the syntax
  first with
  `lua -e 'assert(loadfile("/usr/lib/lua/prometheus-collectors/openwrt_services.lua"))'`.
  A syntax error stops the whole exporter from starting, because it loads every collector
  at startup. Then run `/etc/init.d/prometheus-node-exporter-lua restart`.

**Backup and upgrades.**

- **The collector file:** it lives outside `/etc`, so it is listed in
  `/etc/sysupgrade.conf`. That one list drives both what a sysupgrade keeps and what the
  nightly `openwrt-backup` DAG's `sysupgrade -k -b` exports (see
  [backups.md](backups.md#router-and-truenas-config-exports)).
- **The unbound files:** `/etc/config/unbound` and `/etc/unbound/unbound_srv.conf` are
  already in the `sysupgrade -l` set, as changed package config files.
- **Packages:** the nightly `/etc/packages.list` cron job (01:01) records unbound,
  https-dns-proxy, `libubus-lua` and `luasocket`. `/etc/restore-packages.sh` reinstalls
  them after an upgrade. Restart the exporter afterwards so it loads the collector again.
- **Gap after a sysupgrade:** neither unbound nor https-dns-proxy is in the stock image. So
  until the restore runs, every dnsmasq upstream is missing and DNS is down, and the
  restore's `opkg update` can't resolve the feed either. Before running the restore,
  temporarily add `uci add_list dhcp.@dnsmasq[0].server='9.9.9.10'` (and remove it
  afterwards). Or build the image with the packages included (owut, not tried yet).

## SQM (cake) — WAN and guest/work shaping

`/etc/config/sqm` on the router (not tracked in this repo — router-local config) runs
three queues — `cake`/`layer_cake.qos` until 2026-09-29, temporarily `fq_codel`/`simple.qos`
since then as an experiment (see
[Per-packet softirq cost grows with uptime](#per-packet-softirq-cost-grows-with-uptime-2026-09-29-root-cause-open)):

- **`eth1`/`wan`**: the actual internet-facing queue. The physical path is
  **VDSL2 → Fritzbox (modem mode, does the DSL/ATM work) → OpenWrt `eth1` over plain
  Ethernet → PPPoE**. Because the Fritzbox absorbs the DSL/ATM layer, the router never
  sees ATM framing — `linklayer` must be `ethernet` (not `atm`), with `overhead 34` (the
  standard PPPoE-over-VDSL2 value). An earlier config had `linklayer atm` / `overhead 0`,
  which is internally inconsistent (ATM cell-quantization with no accounted overhead) and
  wrong for this modem setup regardless — fixed 2026-09-15.
- **`br-lan.20` (`guest`) and `br-lan.30` (`work`)**: separate per-VLAN queues, not there
  for Wi-Fi bufferbloat but to cap how much `guest`/`work` can consume of the shared WAN
  link so `lan`/`admin` traffic can't be starved. On a LAN-side (non-`wan`) SQM interface
  the `download`/`upload` fields are reversed from the WAN instance: `download` throttles
  ingress-to-router (that VLAN's client *uploads*), `upload` throttles egress-from-router
  (that VLAN's client *downloads*). Current split: `guest` 6000/18000 (up/down),
  `work` 18000/55000 — `work` intentionally gets a much higher ceiling than `guest`
  (confirmed by design 2026-09-15), even though at 78-85% of the WAN's own
  23000/65000 up/down it leaves little headroom if `work` actually maxes out.

## SNMP (switch/APs)

Works end-to-end now. Root causes chained through: missing `lan`→`admin` VLAN firewall
forwarding for UDP/161, then the switch itself lacking a default gateway (JetStream
T1600G-28PS: under **L3 FEATURES → Static Routing**, not System Info — that's only for the
simpler T1500 family), then finally Prometheus's default 10s scrape timeout being too
short for the switch's full interface-table walk (fixed with `scrape_interval: 60s` /
`scrape_timeout: 55s` on the `snmp-switch`/`snmp-ap` jobs).

## SQM (traffic shaping)

`/etc/config/sqm` runs `cake` on three queues, one per uplink/VLAN pair:

| Queue | Interface | Download | Upload |
|---|---|---|---|
| `eth1` | `wan` | 65000 kbit | 23000 kbit |
| (unnamed) | `br-lan.20` (`guest`) | 6000 kbit | 18000 kbit |
| (unnamed) | `br-lan.30` (`work`) | 18000 kbit | 55000 kbit |

The `wan` queue uses `linklayer 'atm'` with `overhead '0'` — worth revisiting if the WAN
link type ever changes (ATM overhead accounting is PPPoA/ADSL-era; a fiber/PPPoE-only line
wouldn't need it). SQM/cake itself was **ruled out** as a cause of the router slowdown
below — cake doesn't do connection tracking, it only shapes/queues packets already past
netfilter.

## nf_conntrack exhaustion from BitMagnet's DHT crawler (2026-09-15)

**Symptom:** internet became "excruciatingly slow" over a couple of days, never happened
before, only fixed by a router reboot. Coincided with standing up `bitmagnet` (see
[bitmagnet.md](bitmagnet.md)).

**Root cause:** `bitmagnet`'s entire function is crawling the mainline DHT network — it
opens far more short-lived UDP sessions to random internet peers than a normal torrent
client's incidental DHT participation. Its DHT port (`3334/udp`) is NAT'd straight out
through the router's `wan`, so every one of those sessions is a `nf_conntrack` entry. This
matches a well-documented OpenWrt failure mode: DHT churn overflows
`nf_conntrack_max`, the router drops packets and degrades until reboot clears the table.
Not SQL, not SQM — both were initially suspected and ruled out.

**Diagnostics that matter here** (checked 2026-09-15, router has ~496MB RAM):

- `sysctl net.netfilter.nf_conntrack_max` / `_count` / `hashsize` — compare live count to
  max to see how close to the wall you are; `hashsize` came back numerically equal to
  `max` (`64512`/`64512`) rather than the kernel's usual 4x ratio.
- **`nf_conntrack_max`/`hashsize` are the kernel's own RAM-scaled automatic default, not
  set anywhere on this router** — confirmed absent from `/etc/modules.d/nf-conntrack`
  (loads bare `nf_conntrack`, no `hashsize=` option), `uci show firewall`/`system`, and
  every installed package (`sqm-scripts`/`luci-app-sqm` present, but SQM doesn't touch
  conntrack sizing; no `nlbwmon`/accounting package installed despite `nf_conntrack_acct=1`
  being set — that's just the stock default file, not an installed tool acting on it).
- `logread`/`dmesg` are useless for retroactively confirming "table full" — the log ring
  buffer is RAM-only and a reboot wipes it regardless of buffer size.
- `/etc/sysctl.d/11-nf-conntrack.conf` **ships from `base-files` and says so in its own
  header** (`Do not edit, changes to this file will be lost on upgrades` /
  `/etc/sysctl.conf can be used to customize sysctl settings`) — sets
  `nf_conntrack_udp_timeout=60`/`udp_timeout_stream=180` among others. Confirmed via
  `/etc/init.d/sysctl` that `/etc/sysctl.d/*.conf` is applied **before** `/etc/sysctl.conf`
  in the same boot loop, so a `sysctl.conf` override of the same keys genuinely wins — the
  header comment is accurate, not just a suggestion.
- `/etc/sysctl.d/*` is **not** in the `sysupgrade` preserve set on this router
  (`sysupgrade -l | grep sysctl.d` returns nothing) — don't put custom tuning there even
  though upstream OpenWrt supports reading that directory; on this install it's
  package-managed/ephemeral. `/etc/sysctl.conf` is the correct customization point.

**Fix applied:**

- `bitmagnet` service: `DHT_CRAWLER_SCALING_FACTOR=5` (default `10`, higher = more
  aggressive) in `compose/docker-compose-downloads.yml` — throttles crawl concurrency at
  the source. **Not yet redeployed** as of this writing.
- Router `/etc/sysctl.conf`: raise `nf_conntrack_max` to `131072` and shorten
  `nf_conntrack_udp_timeout`/`_udp_timeout_stream` (`30`/`120`) so DHT probe entries expire
  faster than they can accumulate. Persistence needs verifying per-device: confirm via
  `opkg files base-files | grep sysctl.conf` (auto-tracked conffile) and/or an explicit
  line in `/etc/sysupgrade.conf`, then `sysupgrade -l | grep sysctl.conf` to prove it
  before trusting the next firmware upgrade. **Not yet applied** — pending.

If the slowdown recurs after both land, next step is watching `nf_conntrack_count` live
under load (`watch -n1 'cat /proc/sys/net/netfilter/nf_conntrack_count'`) to see whether
it's climbing again — that'd point at a lower scaling factor still, or routing bitmagnet's
DHT egress through a VPN container instead of the home WAN directly.

## Per-packet softirq cost grows with uptime (2026-09-29, root cause open)

**Symptom:** throughput through the router collapses over days of uptime and a reboot
restores it. The admin desktop (VLAN 99) → NAS (VLAN 10) SMB copy is routed by the
router: ~125 Mbit/s at 14 days uptime vs. 734 Mbit/s minutes after a reboot. WAN traffic
suffers too (one core ~89% softirq at ~48 Mbit/s download at day 14).

**Mechanism:** softirq CPU time *per packet* climbs steadily with uptime —
~26–43 µs (day 1) → ~75–110 (day 3–5) → ~100–140 (day 14) → ~440 before the
2026-09-15 reboot (~107 days up). With one `eth0` IRQ on CPU0 and packet steering
hashing each flow to a single core, one big flow saturates one core. Tracked on the
Network Details dashboard ("Router softirq cost per packet") and by the
`RouterPacketCostHigh` alert (6h average > 90 µs for 3h).

**Ruled out** (before/after-reboot counter snapshots, `/root/snap.sh` on the router):
conntrack (size and `search_restart`), memory/slab leak, neighbour/route/FDB/nft-set
growth, interface errors, ruleset size, `br_netfilter` (not loaded), CPU frequency (no
cpufreq driver). The kernel has no `perf` and no `/proc/slabinfo`, so profiling isn't
possible on the stock image. openwrt#21873 (CAKE decay) does not match — 24.10 x86 VM,
CPU not saturated.

**Changes made:** software flow offloading enabled (`firewall.@defaults[0].flow_offloading=1`,
confirmed working — flows show `[OFFLOAD]`); it lowers the per-packet baseline, so compare
new curves against a post-offload reboot, not the older numbers. Packet steering was
already on (`rps_cpus=3`).

**Elimination experiments** (one at a time, ~4–5 days each — the curve rises measurably
by day 3):

1. SQM `cake`/`layer_cake.qos` → `fq_codel`/`simple.qos` on all three queues — started
   2026-09-29 (judge ~2026-10-03 against the fresh-boot curve above; revert both uci
   options if it makes no difference).
2. adblock report off (`adblock.global.adb_report=0` — its `tcpdump` taps every `br-lan`
   packet).
3. If neither flattens the curve: upgrade to 24.10 (kernel 6.6, newer mvneta/mv88e6xxx).

## openHABian reverse proxy (Caddy) + its cert

The Pi runs **Caddy** (not Docker, not Traefik — Traefik only fronts the NAS stack),
config tracked at `hosts/openhabian/etc/caddy/Caddyfile`. As of this session it serves
three vhosts, all sharing one cert:

- `openhabian.bellecerise.local` (+ `openhabian`, `192.168.1.154`) → openHAB on `:8080`
- `grafana.openhabian.bellecerise.local` → the bundled Grafana on `:3000`
- `influx.openhabian.bellecerise.local` → the bundled InfluxDB 1.x on `:8086`

The subdomains resolve via a single OpenWrt dnsmasq line
`address=/openhabian.bellecerise.local/192.168.1.154`, which matches the parent name and
**every sub-label** of it, so new `*.openhabian.bellecerise.local` names need no further
DNS edits. Grafana additionally needs `[server] domain` / `root_url` set to its subdomain
in `/etc/grafana/grafana.ini`. InfluxDB's HTTP API is unauthenticated on a stock
openHABian install — the `influx.` vhost exposes it to anything that reaches the Pi on
443; add auth in Caddy if that matters.

**The cert** (`/etc/caddy/certs/openhab.{crt,key}`) is issued by `acme.sh` via **HTTP-01,
`--standalone`** against the NAS step-ca's ACME directory
(`https://step-ca.networking.bellecerise.local:8999/acme/acme/directory`), renewed nightly
by `/home/openhabian/acme-renew.sh` (root cron, `0 3 * * *`). Hard-won details:

- The script **stops Caddy** for the run so acme.sh's standalone server can bind `:80`;
  step-ca then connects back to `http://<name>:80/.well-known/acme-challenge/...` for
  each identifier. If Caddy isn't actually stopped (e.g. an interactive run that fails a
  polkit prompt), validation fails with
  `urn:ietf:params:acme:error:connection "could not connect to validation target"` and
  the order sits `pending` until it times out.
- step-ca **does** issue for the bare `openhabian` short-name and the `192.168.1.154` IP
  identifier — both validate over HTTP-01 the same way (confirmed this session).
- `acme.sh --cron` renews against each cert's **recorded** SAN set; a plain
  `acme.sh --issue -d ... -d ...` is what *changes* that set. So after editing the domain
  list you must run one explicit `--issue` (the script's `--force` flag does exactly
  this) before `--cron` will carry the new names forward.
- `acme.sh --cron`/`--renew` auto-run the saved deploy hook (copy fullchain+key to
  `/etc/caddy/certs/`, `chown caddy:caddy`, `systemctl reload-or-restart caddy`); a plain
  `--issue` does **not** — the reworked script calls `--install-cert` explicitly after a
  forced issue to cover that path.
- **Don't run `sudo acme.sh ...` directly** — acme.sh's sudo guard aborts before doing
  anything. Invoke it *from* the script (its `SUDO_COMMAND` is then the script, not
  acme.sh) or from a root login shell (`sudo su -`).
- `acme-renew.sh` logs to `/var/log/acme-renew.log` with a `logrotate.d/acme-renew` rule
  (monthly, keep 6, compressed).

There is a Grafana alert (`CertExpiringSoon`, in `rules.yml`) whose most load-bearing job
is watching these three subdomains' shared cert, since nothing else notices a silent
renewal failure.

## Shared `embed` middleware (iframe embedding, 2026-12-06)

Defined once on the internal `traefik` container's labels: strips `X-Frame-Options` and sets
`Content-Security-Policy: frame-ancestors 'self' https://*.bellecerise.local`, so any internal
site (Dashy, Organizr, Homarr) may frame the app and nothing else can. Attach it per router with
`traefik.http.routers.<name>-secure.middlewares=embed@docker`, **only** for apps that block
framing (currently Dagu, Navidrome). Not entrypoint-wide on purpose: Traefik *replaces* an
upstream CSP rather than adding a second one (`res.Header.Set` in unrolled/secure's
`ModifyResponseHeaders`), so it would wipe the app's own policy, e.g. qBittorrent's
`script-src`. Apps that already allow framing need nothing. The networking stack must be
deployed first: a router referencing a middleware that doesn't exist yet is disabled (404).
Find blockers with a redirect-following header check (`curl -skL -D - -o /dev/null …`).
