#!/bin/bash
# Tharavad KDP desk: one unattended Claude Code run as 'office'. Usage: run.sh [--dry-run]
# Installed to /opt/office/jobs/kdp-desk/run.sh by install.sh; the systemd timer calls it without flags.
set -uo pipefail
cd /opt/office/jobs/kdp-desk || exit 1
MODE=LIVE; JOB=kdp-desk
[ "${1:-}" = "--dry-run" ] && { MODE=DRY_RUN; JOB=kdp-desk-dry; }
mkdir -p logs /config/kdp 2>/dev/null || true
log="logs/$(date +%Y%m%d-%H%M)-$MODE.log"

prompt="$(sed "s/{{MODE}}/$MODE/" prompt.md)"
timeout 100m claude -p "$prompt" --dangerously-skip-permissions --max-turns 150 >"$log" 2>&1
rc=$?
result="$(grep -m1 -o 'RESULT: .*' <(tac "$log") | cut -c1-300)"
[ -n "$result" ] || result="RESULT: blocked — no result line (exit $rc), see $log on the server"
status=ok; [[ "$result" == "RESULT: ok"* ]] || status=blocked
echo "$result"
if [ "$status" = blocked ]; then
  result="$result | log tail: $(tail -c 2000 "$log" | sed -E 's/(sk-or-v1-|sk-ant-|sk-|gsk_|csk-|AIza)[A-Za-z0-9_-]{6,}/\1***/g')"
fi

# Report to Task Hub with the heartbeat token (office_report), so Claude in a chat can read the outcome.
SB_URL=https://mbbucsageoyxhekzbmyq.supabase.co
SB_KEY=sb_publishable_mVoEHUZ40dF4cp-jRF__IA_hObDMvif
TOKEN="$(grep -m1 '^OFFICE_HEARTBEAT_TOKEN=' /opt/office/secrets.env | cut -d= -f2-)"
if [ -n "$TOKEN" ]; then
  curl -sf -m 20 -X POST "$SB_URL/rest/v1/rpc/office_report" -H "apikey: $SB_KEY" -H "Content-Type: application/json" \
    -d "$(jq -nc --arg t "$TOKEN" --arg j "$JOB" --arg s "$status" --arg x "$result" \
          '{p_token:$t, p_job:$j, p_status:$s, p_text:$x}')" >/dev/null || echo "(report to Task Hub failed)"
fi
exit 0
