# DNS failure drills (router unbound)

Runbook for checking that every way the router's DNS can break is noticed. Each drill
breaks one thing on purpose, checks what the household would notice and which alert fires
(including the Pushover notification), then restores it. Background on the setup is in
[network.md](network.md#dns--dnsmasq-in-front-of-a-recursive-unbound).

**Status:** written 2026-12-12 and updated 2026-12-13 for the strict-order fallback to
https-dns-proxy. **Not run yet.** Run them once that setup has been stable for a day.
Fill in the results table at the bottom when you do.

Run them at a quiet time and tell the household that DNS may hiccup for a few minutes.
They go from least to most disruptive.

## Preparation (router)

`dnstest` checks the main kinds of lookup through dnsmasq, then DNSSEC directly on
unbound. `fresh` looks up a brand-new name each time, so neither dnsmasq's nor unbound's
cache can answer it, and prints how long it took:

```sh
dnstest() { for q in "example.com A" "doubleclick.net A" "nas.bellecerise.local A" "navidrome.bellecerise.be A"; do set -- $q; printf "%-36s " "$1 $2"; drill @127.0.0.1 $1 $2 | awk '/rcode/{gsub(",","",$6); r=$6} /^[^;].*IN/{a=$NF} END{print r, a}'; done; printf "%-36s " "unbound dnssec-failed.org"; drill -p 1053 @127.0.0.1 dnssec-failed.org A 2>&1 | grep -oE "rcode: [A-Z]+|Error" | head -1; }
fresh() { S=$(date +%s); R=$(drill @127.0.0.1 drill-$(date +%s).example.org A 2>&1 | grep -oE "rcode: [A-Z]+|Error" | head -1); echo "${R:-no answer} after $(( $(date +%s) - S ))s"; }
dnstest; fresh
```

When everything works, `fresh` prints `rcode: NOERROR after 0s`. It's `NOERROR`, not
`NXDOMAIN`, because `example.org` answers every subdomain (seen 2026-12-12). While unbound
isn't answering, it should still print `NOERROR`, but after about 5 s: drill's retry is
what moves dnsmasq on to the DoH fallback.

`dnssec-failed.org` through dnsmasq isn't in `dnstest` on purpose. With strict-order it
gets no answer at all and takes 15 s (see network.md).

Keep the Grafana Alerting page and the Network Details DNS section open. Expected alert
timings (rule `for` period, plus up to 1 minute of evaluation, plus a scrape):

| Alert | Fires about |
|---|---|
| UnboundNotResponding | 2–4 min after unbound stops answering |
| DnsCheckFailing | 3–5 min after a probe starts failing |
| OpenWrtServiceDown | 5–7 min after an instance stops or disappears |
| DnssecNotValidating | 10–12 min (held back while unbound's control socket is down) |
| DnsFallbackDown | 15–17 min after a DoH instance stops answering |

## 1. Crash: procd restarts unbound

```sh
pidof unbound; kill -9 $(pidof unbound); sleep 8; pidof unbound; fresh
```

- **Expect:** a new process ID within about 5 seconds, and `fresh` prints an `rcode` line.
- **Alert:** none. The outage is shorter than any rule's `for` period.

## 2. Service stopped (also covers "package missing after an upgrade")

```sh
/etc/init.d/unbound stop; sleep 3; fresh; dnstest
```

- **Household:** new names still resolve, through the DoH fallback, but each one waits for
  the device's retry. Names in dnsmasq's cache, the local names (`nas…`, `navidrome…`) and
  adblock are instant.
- **`fresh`:** `NOERROR` after about 5 s. The `unbound dnssec-failed.org` line errors,
  because unbound is down.
- **Alerts:**
  - `UnboundNotResponding` (about 3 minutes)
  - `OpenWrtServiceDown` with `unbound/missing` (about 6 minutes). That's the same row you
    get when an upgrade loses the package.
  - `DnsCheckFailing` should stay quiet. The blackbox probe waits long enough for the
    fallback; if it fires, note it.
  - `DnssecNotValidating` stays quiet, because it's held back while the control socket
    is down.

Wait until the alerts have fired, then restore:

```sh
/etc/init.d/unbound start; sleep 5; fresh
```

## 3. Hung: running but not answering

```sh
kill -STOP $(pidof unbound); sleep 3; fresh
```

- **Household and `fresh`:** the same as drill 2 (about 5 s per new name, via the fallback).
- **Alerts:** `UnboundNotResponding`. `OpenWrtServiceDown` must stay quiet, because procd
  still sees the process as running.
- **Also check in Grafana Explore** that the collector's 2-second timeout works and the
  scrape doesn't hang:
  `node_scrape_collector_duration_seconds{job="openwrt", collector="openwrt_services"}`
  should be about 2 seconds, with the other router metrics still arriving.

Restore:

```sh
kill -CONT $(pidof unbound); sleep 3; fresh
```

## 4. Broken config: misconfiguration

```sh
cp /etc/unbound/unbound_srv.conf /root/unbound_srv.conf.drill
echo "this-option-does-not-exist: yes" >> /etc/unbound/unbound_srv.conf
/etc/init.d/unbound restart; sleep 40
unbound-checkconf /var/lib/unbound/unbound.conf
ubus call service list '{"name":"unbound"}' | grep -E "running|pid"
logread -e unbound | tail -5
fresh
```

- **Expect:**
  - `unbound-checkconf` names the bad line.
  - procd gives up after 5 failed starts (`respawn 3600/5/5`), so after about 30 seconds the
    service shows `running: false` or disappears.
  - `fresh` answers via the fallback after about 5 s.
- **Alerts:** `OpenWrtServiceDown` and `UnboundNotResponding`.

Restore. A plain restart is needed, because procd has stopped retrying:

```sh
cp /root/unbound_srv.conf.drill /etc/unbound/unbound_srv.conf
unbound-checkconf /var/lib/unbound/unbound.conf
/etc/init.d/unbound restart; sleep 5; fresh; rm /root/unbound_srv.conf.drill
```

## 5. Adblock not blocking

```sh
/etc/init.d/adblock stop; sleep 10; drill @127.0.0.1 doubleclick.net A | grep -E "rcode|IN\s+A"
```

- **Expect:** `NOERROR` with real addresses.
- **Alert:** `DnsCheckFailing` for adblock (about 4–5 minutes, because that probe runs every
  60 seconds).

Restore. adblock downloads its lists again, which takes a minute or two:

```sh
/etc/init.d/adblock start; sleep 90; logread -e adblock | tail -3; drill @127.0.0.1 doubleclick.net A | grep rcode
```

## 6. Router reboot: DNSSEC and clock at boot

The whole network is down for about 1–2 minutes.

```sh
reboot
```

About 5 minutes after it's back up:

```sh
uptime
ls -l /var/lib/unbound/hotplug.time
grep -c "val-override-date" /var/lib/unbound/unbound.conf
logread | grep -E "chrony|unbound: .*start of service" | tail -8
dnstest; fresh
```

Expected:
- **`hotplug.time`** exists, a minute or two after boot.
- **The `val-override-date` count is `0`.**
- **The log** shows unbound starting twice: once at boot without date checks, then again
  after chrony's sync signal.
- **`dnstest`** is all normal.
- **Alerts:** at most a brief `TargetDown` or `DnsCheckFailing` that fires and resolves.

If `hotplug.time` is missing, chrony didn't sync within its 5-minute wait. Run
`ACTION=stratum sh /etc/hotplug.d/ntp/25-unbound`, and note it down: that would be a
reason to add automation for it.

## 7. Fallback broken: the DoH proxies stop

The household notices nothing, because unbound is healthy. This drill checks that a broken
fallback is caught before you need it.

```sh
/etc/init.d/https-dns-proxy stop; sleep 3; uci show dhcp.@dnsmasq[0] | grep server; fresh
```

- **Expect:** `fresh` is instant through unbound, and dnsmasq's server list is unchanged.
  If the list changed, https-dns-proxy is editing dnsmasq again: check
  `dnsmasq_config_update` is `'-'`.
- **Alerts:** `DnsFallbackDown` for `quad9` and `dns4eu` (about 16 minutes), and
  `OpenWrtServiceDown` with `https-dns-proxy/missing` (about 6 minutes).

Restore:

```sh
/etc/init.d/https-dns-proxy start; sleep 5; uci show dhcp.@dnsmasq[0] | grep server; drill -p 5053 @127.0.0.1 example.com | grep rcode
```

## Not drilled on purpose

- **A real WAN outage.** serve-expired would answer from stale cache, but testing it means
  taking the internet down.
- **An actual sysupgrade.** At the next real release, check that `/etc/restore-packages.sh`
  brings back unbound and the exporter, and that the collector file survived.

## Results

| Drill | Date | Household effect seen | Alert(s) + minutes to fire | Pushover arrived | Recovered cleanly |
|---|---|---|---|---|---|
| 1 crash | | | | | |
| 2 stop | | | | | |
| 3 hang | | | | | |
| 4 bad config | | | | | |
| 5 adblock | | | | | |
| 6 reboot | | | | | |
| 7 fallback | | | | | |
