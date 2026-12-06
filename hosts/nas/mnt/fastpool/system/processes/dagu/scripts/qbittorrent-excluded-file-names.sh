#!/bin/sh
set -eu

LIST=${EXCLUDED_FILE_NAMES_LIST:-/qbittorrent-excluded-file-names.txt}
CONTAINER=${QBT_CONTAINER:-qbittorrent}
API=http://localhost:${QBT_WEBUI_PORT:-8282}/api/v2

if [ ! -f "$LIST" ]; then
  echo "$LIST is not a regular file (a directory means the host file was missing when Docker bind-mounted it)" >&2
  exit 1
fi
patterns=$(tr -d '\r' < "$LIST" \
  | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' -e '/^#/d')
if [ -z "$patterns" ]; then
  echo "$LIST has no patterns; refusing to clear qBittorrent's excluded file names" >&2
  exit 1
fi
count=$(printf '%s\n' "$patterns" | wc -l | tr -d ' ')
joined=$(printf '%s\n' "$patterns" \
  | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' \
  | awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }')

qbt() { docker exec "$CONTAINER" curl -fsS "$@"; }

qbt -X POST "$API/app/setPreferences" \
  --data-urlencode "json={\"excluded_file_names_enabled\":true,\"excluded_file_names\":\"$joined\"}"

prefs=$(qbt "$API/app/preferences")
if ! printf '%s' "$prefs" | grep -q '"excluded_file_names_enabled":true'; then
  echo "qBittorrent did not report excluded_file_names_enabled=true after the update" >&2
  exit 1
fi
if ! printf '%s' "$prefs" | grep -qF "\"excluded_file_names\":\"$joined\""; then
  echo "qBittorrent's excluded_file_names does not match $LIST after the update" >&2
  exit 1
fi
echo "qBittorrent excluded file names set ($count patterns)"
