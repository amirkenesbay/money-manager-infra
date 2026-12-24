#!/usr/bin/env bash
# Daily production summary: app errors from the logs + speed of saving an operation -> Telegram (ALERT_CHAT_ID).
# Ids are masked before anything is sent. `--dry-run` prints the message instead of sending it.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_CONTAINER="money-manager-ai"
PROMETHEUS_CONTAINER="money-manager-prometheus"
PERIOD="24h"
TARGET_MS=100
TOP_ERRORS=5
SPEED_PERIOD="7d"
SAVE_LABELS='method="POST",uri="/api/v1/groups/{groupId}/operations"'
P95_QUERY="histogram_quantile(0.95, sum(rate(http_server_requests_seconds_bucket{${SAVE_LABELS}}[${SPEED_PERIOD}])) by (le))"
SLOWEST_QUERY="max_over_time(max(http_server_requests_seconds_max{${SAVE_LABELS}})[${PERIOD}:1m])"

send() {
  set -a; . ./.env; set +a
  curl -fsS -X POST "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
    -d chat_id="${ALERT_CHAT_ID}" --data-urlencode text="$1" >/dev/null
}

DRY_RUN="${1:-}"

deliver() {
  if [ "$DRY_RUN" = "--dry-run" ]; then
    printf '%s\n' "$1"
  else
    send "$1"
  fi
}

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT
trap 'deliver "❌ Сводка с прода не собралась"' ERR
docker logs --since "$PERIOD" "$APP_CONTAINER" >"$LOG" 2>&1

count() { grep -cE "$1" "$LOG" || true; }

problems() {
  { grep -E "\] (ERROR|WARN) " "$LOG" || true; } \
    | { grep -vE "DefaultBotSession|Failed to send notification" || true; } \
    | sed -E 's/^[0-9:.]+ \[[^]]*\] +//; s/chatId=[^ ,]*, userId=[^ ]* - //; s/[0-9]+:[A-Za-z0-9_-]{30,}/TOKEN/g; s/[0-9a-f]{24}/ID/g; s/[0-9]{5,}/N/g' \
    | cut -c1-160 \
    | iconv -c -f UTF-8 -t UTF-8
}

millis() {
  docker exec "$PROMETHEUS_CONTAINER" promtool query instant http://localhost:9090 "$1" 2>/dev/null \
    | awk '$3 ~ /^[0-9.]+$/ { printf "%.0f", $3 * 1000 }' || true
}

P95_MS="$(millis "$P95_QUERY")"
SLOWEST_MS="$(millis "$SLOWEST_QUERY")"

PROBLEMS="$(problems)"
PROBLEM_COUNT="$(printf '%s' "$PROBLEMS" | grep -c . || true)"
UNDELIVERED="$(count 'Failed to send notification')"
CONNECTION_DROPS="$(count 'ERROR.*DefaultBotSession')"

ICON="🟢"
[ "$PROBLEM_COUNT" -eq 0 ] || ICON="🟠"

MESSAGE="${ICON} Прод за сутки

Ошибки и предупреждения: ${PROBLEM_COUNT}
Самая долгая запись операции: ${SLOWEST_MS:-?} мс
95% записей за 7 дней: до ${P95_MS:-?} мс, цель ${TARGET_MS} мс
Напоминания не дошли: ${UNDELIVERED}
Сбои связи с Telegram: ${CONNECTION_DROPS}"

if [ "$PROBLEM_COUNT" -gt 0 ]; then
  MESSAGE="${MESSAGE}

$(printf '%s\n' "$PROBLEMS" | sort | uniq -c | sort -rn | sed -n "1,${TOP_ERRORS}p" | sed -E 's/^ *([0-9]+) /\1× /')"
fi

deliver "$MESSAGE"
