local ubus = require("ubus")
local socket = require("socket")

-- adjust: services that must always have a running instance; a missing one is reported as procd_instance="missing"
local EXPECTED_SERVICES = { "dnsmasq", "unbound", "chronyd", "dropbear", "odhcpd", "uhttpd" }

local DNSMASQ_COUNTERS = {
  "dns_queries_forwarded", "dns_local_answered", "dns_stale_answered",
  "dns_unanswered", "dns_cache_inserted", "dns_cache_live_freed",
}

local UNBOUND_COUNTERS = {
  ["total.num.queries"] = "openwrt_unbound_queries_total",
  ["total.num.cachehits"] = "openwrt_unbound_cache_hits_total",
  ["total.num.cachemiss"] = "openwrt_unbound_cache_misses_total",
  ["total.num.prefetch"] = "openwrt_unbound_prefetches_total",
  ["total.num.expired"] = "openwrt_unbound_expired_answers_total",
  ["total.num.recursivereplies"] = "openwrt_unbound_recursive_replies_total",
  ["total.num.queries_timed_out"] = "openwrt_unbound_queries_timed_out_total",
  ["num.answer.secure"] = "openwrt_unbound_answers_secure_total",
  ["num.answer.bogus"] = "openwrt_unbound_answers_bogus_total",
}

-- footgun: needs unbound_control '1' in /etc/config/unbound (plain-text control socket on 127.0.0.1:8953)
local function unbound_stats()
  local conn = socket.tcp()
  conn:settimeout(2)
  if not conn:connect("127.0.0.1", 8953) then
    conn:close()
    return nil
  end
  conn:send("UBCT1 stats_noreset\n")
  local stats = {}
  while true do
    local line = conn:receive("*l")
    if not line then break end
    local key, value = line:match("^([%w%._]+)=([%d%.eE%+%-]+)$")
    if key then stats[key] = tonumber(value) end
  end
  conn:close()
  if stats["total.num.queries"] == nil then return nil end
  return stats
end

local function scrape_unbound()
  local stats = unbound_stats()
  metric("openwrt_unbound_up", "gauge", nil, stats and 1 or 0)
  if not stats then return end

  for key, name in pairs(UNBOUND_COUNTERS) do
    metric(name, "counter", nil, stats[key])
  end
  local avg, replies = stats["total.recursion.time.avg"], stats["total.num.recursivereplies"]
  if avg and replies then
    metric("openwrt_unbound_recursion_time_seconds_total", "counter", nil, avg * replies)
  end
  metric("openwrt_unbound_uptime_seconds", "gauge", nil, stats["time.up"])

  local rcode = metric("openwrt_unbound_answers_total", "counter")
  local cache = metric("openwrt_unbound_cache_bytes", "gauge")
  for key, value in pairs(stats) do
    local code = key:match("^num%.answer%.rcode%.(%u+)$")
    if code then rcode({ rcode = code }, value) end
    local name = key:match("^mem%.cache%.(%a+)$")
    if name then cache({ cache = name }, value) end
  end
end

local function scrape_services(conn)
  local services = conn:call("service", "list", {})
  if type(services) ~= "table" then error("ubus call service list failed") end

  local running = metric("openwrt_service_running", "gauge")
  for service, info in pairs(services) do
    for instance, state in pairs(info.instances or {}) do
      running({ service = service, procd_instance = instance }, state.running and 1 or 0)
    end
  end
  for _, service in ipairs(EXPECTED_SERVICES) do
    local info = services[service]
    if not (info and info.instances and next(info.instances)) then
      running({ service = service, procd_instance = "missing" }, 0)
    end
  end
end

local function scrape_dnsmasq(conn)
  local counters = conn:call("dnsmasq", "metrics", {})
  if type(counters) ~= "table" then return end
  for _, key in ipairs(DNSMASQ_COUNTERS) do
    metric("openwrt_dnsmasq_" .. key:sub(5) .. "_total", "counter", nil, counters[key])
  end
end

local function scrape()
  scrape_unbound()
  local conn = ubus.connect()
  if not conn then error("ubus connect failed") end
  local ok, err = pcall(function()
    scrape_services(conn)
    scrape_dnsmasq(conn)
  end)
  conn:close()
  if not ok then error(err) end
end

return { scrape = scrape }
