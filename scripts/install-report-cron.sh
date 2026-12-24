#!/usr/bin/env bash
# Install the daily production summary cron job (09:00 server time). Run once on the VPS as root.
set -euo pipefail

CRON_FILE="/etc/cron.d/money-manager-report"

cat > "$CRON_FILE" <<'CRON'
0 9 * * * root /opt/money-manager/scripts/daily-report.sh >> /var/log/money-manager-report.log 2>&1
CRON
chmod 644 "$CRON_FILE"

echo "✅ Cron installed: $CRON_FILE (daily at 09:00)"
