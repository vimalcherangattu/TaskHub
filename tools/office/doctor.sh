#!/bin/bash
# Office doctor: checks the free-model gateway and the KDP desk, re-runs the dry run, and reports
# what it saw to Task Hub (office_report, jobs "doctor" and "kdp-desk-dry"), keys masked.
# Run as root on the server:
#   curl -fsSL https://raw.githubusercontent.com/vimalcherangattu/taskhub/vimal/epic-mccarthy-96xtf1/tools/office/doctor.sh | bash
set -uo pipefail
cd /opt/office || exit 1
mask() { sed -E 's/(sk-or-v1-|sk-ant-|sk-|gsk_|csk-|AIza)[A-Za-z0-9_-]{6,}/\1***/g; s/(KEY|TOKEN|PASSWORD)=[^ ]+/\1=***/g'; }
report() {  # job status text
  TOKEN="$(grep -m1 '^OFFICE_HEARTBEAT_TOKEN=' secrets.env | cut -d= -f2-)"
  curl -sS -m 20 -X POST "https://mbbucsageoyxhekzbmyq.supabase.co/rest/v1/rpc/office_report" \
    -H "apikey: sb_publishable_mVoEHUZ40dF4cp-jRF__IA_hObDMvif" -H "Content-Type: application/json" \
    -d "$(jq -nc --arg t "$TOKEN" --arg j "$1" --arg s "$2" --arg x "$3" '{p_token:$t, p_job:$j, p_status:$s, p_text:$x}')"
  echo
}
dc() { docker compose --env-file secrets.env "$@"; }

R=https://raw.githubusercontent.com/vimalcherangattu/taskhub/vimal/epic-mccarthy-96xtf1/tools/office
curl -fsSL "$R/kdp-desk/run.sh" -o jobs/kdp-desk/run.sh && curl -fsSL "$R/kdp-desk/prompt.md" -o jobs/kdp-desk/prompt.md
chmod 755 jobs/kdp-desk/run.sh; chown office:office jobs/kdp-desk/run.sh jobs/kdp-desk/prompt.md
echo "== gateway"
chmod 755 llm; chmod 644 llm/config.yaml 2>/dev/null
dc --profile llm up -d ollama llm >/dev/null 2>&1
ok=no
for i in $(seq 1 24); do
  curl -sf -m 3 http://127.0.0.1:4000/health/liveliness >/dev/null && { ok=yes; break; }
  sleep 5
done
fast="$(sudo -u office free-llm ask 'Say hi in five words' 2>&1 | tr '\n' ' ' | head -c 220)"
qwen="$(sudo -u office env FREE_LLM_MODEL=free-qwen free-llm ask 'Say hi in five words' 2>&1 | tr '\n' ' ' | head -c 220)"
logs="$(dc logs --tail 25 llm 2>&1 | mask | tail -c 2500)"
ps="$(dc ps --format '{{.Service}}:{{.State}}' 2>&1 | tr '\n' ' ')"
cfg="$(grep -c 'model_name' llm/config.yaml 2>/dev/null) entries; files=$(grep -m1 '^COMPOSE_FILE=' secrets.env)"
echo "up=$ok fast=$fast"; echo "qwen=$qwen"
st=blocked; [ "$ok" = yes ] && [[ "$fast" == *"Free model draft"* ]] && st=ok
report doctor "$st" "gateway up=$ok | ps: $ps | cfg: $cfg | fast: $fast | qwen: $qwen | llm logs: $logs"

echo "== KDP desk dry run (runs in the foreground, up to ~30 min; you can close the window, it keeps going)"
last="$(ls -t /opt/office/jobs/kdp-desk/logs/*DRY_RUN.log 2>/dev/null | head -1)"
[ -n "$last" ] && report kdp-dry-prev blocked "previous dry run log tail: $(tail -c 2500 "$last" | mask)"
systemctl start --no-block kdp-desk-dry.service
echo "Dry run started. Done here; results go to Task Hub."
