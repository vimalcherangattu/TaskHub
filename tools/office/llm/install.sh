#!/bin/bash
# More free models on the office server: local Qwen (Ollama), more providers with fallback,
# a weekly picker that keeps only live model ids, and `office-addkey` to add keys without chat.
# Run as root on the server:
#   curl -fsSL https://raw.githubusercontent.com/vimalcherangattu/taskhub/vimal/epic-mccarthy-96xtf1/tools/office/llm/install.sh | bash
# Safe to run again. Holds no secrets.
set -euo pipefail
RAW="https://raw.githubusercontent.com/vimalcherangattu/taskhub/vimal/epic-mccarthy-96xtf1/tools/office/llm"
O=/opt/office
say() { printf '\n== %s\n' "$*"; }

say "1/5 picker and key tool"
chmod 755 $O/llm
curl -fsSL "$RAW/pick_models.py" -o $O/llm/pick_models.py && chmod 755 $O/llm/pick_models.py
cat >/usr/local/bin/office-addkey <<'EOF'
#!/bin/bash
# Add or replace free-model API keys in /opt/office/secrets.env. Typing is hidden; nothing is printed.
# Usage: ssh -t root@office office-addkey
set -euo pipefail
S=/opt/office/secrets.env
for k in OPENROUTER_API_KEY CEREBRAS_API_KEY MISTRAL_API_KEY GROQ_API_KEY GEMINI_API_KEY; do
  have="$(grep -c "^$k=." "$S" || true)"
  read -rsp "$k $( [ "$have" = 0 ] && echo '(none yet)' || echo '(set; Enter keeps it)'): " v; echo
  [ -z "$v" ] && continue
  if grep -q "^$k=" "$S"; then sed -i "s|^$k=.*|$k=$v|" "$S"; else echo "$k=$v" >> "$S"; fi
done
chmod 600 "$S"; chown office:office "$S"
echo "Saved. Picking models..."
/usr/local/bin/office-llm-refresh
EOF
chmod 755 /usr/local/bin/office-addkey

cat >/usr/local/bin/office-llm-refresh <<'EOF'
#!/bin/bash
# Re-pick live free models, restart the gateway, test it, report to Task Hub.
cd /opt/office || exit 1
sum="$(sudo -u office python3 llm/pick_models.py 2>&1)"; echo "$sum"
grep -q '^OPENROUTER_API_KEY=\|^CEREBRAS_API_KEY=\|^MISTRAL_API_KEY=' secrets.env || true
docker compose --env-file secrets.env --profile llm up -d --force-recreate llm >/dev/null 2>&1
sleep 25
t="$(sudo -u office free-llm ask 'Say hi in five words' 2>&1 | tail -n +3 | head -c 200)"
tq="$(FREE_LLM_MODEL=free-qwen sudo -E -u office free-llm ask 'Say hi in five words' 2>&1 | head -c 160)"
echo "free-fast: $t"; echo "free-qwen: $tq"
st=blocked; [ -n "$t" ] && ! grep -qi 'gateway' <<<"$t" && st=ok
TOKEN="$(grep -m1 '^OFFICE_HEARTBEAT_TOKEN=' secrets.env | cut -d= -f2-)"
curl -sf -m 20 -X POST "https://mbbucsageoyxhekzbmyq.supabase.co/rest/v1/rpc/office_report" \
  -H "apikey: sb_publishable_mVoEHUZ40dF4cp-jRF__IA_hObDMvif" -H "Content-Type: application/json" \
  -d "$(jq -nc --arg t "$TOKEN" --arg s "$st" --arg x "$sum | fast: $t | qwen: $tq" \
        '{p_token:$t, p_job:"free-llm", p_status:$s, p_text:$x}')" >/dev/null || echo "(report failed)"
EOF
chmod 755 /usr/local/bin/office-llm-refresh

say "2/5 local Qwen (Ollama, CPU only; small and slow, never rate-limited)"
cat >$O/compose.llm.yml <<'EOF'
services:
  ollama:
    image: ollama/ollama:latest
    profiles: [llm]
    restart: unless-stopped
    ports: ["127.0.0.1:11434:11434"]
    volumes: ["./ollama:/root/.ollama"]
    environment:
      OLLAMA_KEEP_ALIVE: 10m
      OLLAMA_NUM_PARALLEL: "1"
      OLLAMA_MAX_LOADED_MODELS: "1"
    mem_limit: 2500m
  llm:
    depends_on: [ollama]
    environment:
      OPENROUTER_API_KEY: ${OPENROUTER_API_KEY:-}
      CEREBRAS_API_KEY: ${CEREBRAS_API_KEY:-}
      MISTRAL_API_KEY: ${MISTRAL_API_KEY:-}
EOF
# compose.override.yml (KDP desk) is auto-loaded; add this file through COMPOSE_FILE for every compose call.
grep -q '^COMPOSE_FILE=' $O/secrets.env || echo 'COMPOSE_FILE=compose.yml:compose.override.yml:compose.llm.yml' >> $O/secrets.env
grep -q '^COMPOSE_FILE=' $O/.env 2>/dev/null || echo 'COMPOSE_FILE=compose.yml:compose.override.yml:compose.llm.yml' >> $O/.env
install -d -o office -g office $O/ollama
chown office:office $O/compose.llm.yml $O/.env
(cd $O && docker compose --env-file secrets.env --profile llm up -d ollama)
sleep 5
docker exec office-ollama-1 ollama pull qwen3:1.7b

say "3/5 weekly re-pick (Mondays 06:10 IST)"
cat >/etc/systemd/system/office-llm-pick.service <<'EOF'
[Unit]
Description=Re-pick live free models for the gateway
[Service]
Type=oneshot
ExecStart=/usr/local/bin/office-llm-refresh
EOF
cat >/etc/systemd/system/office-llm-pick.timer <<'EOF'
[Unit]
Description=Weekly free-model re-pick
[Timer]
OnCalendar=Mon *-*-* 06:10:00 Asia/Kolkata
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload && systemctl enable --now office-llm-pick.timer

say "4/5 tell Claude Code on the server about the Qwen alias"
sed -i 's/free model (Gemini or Groq free tier)/free model (free cloud tiers with fallback to Qwen on this server)/' $O/llm/free_llm.py || true

say "5/5 pick models with the keys you already have, restart, test"
/usr/local/bin/office-llm-refresh
echo
echo "Done. To add more free providers later (OpenRouter, Cerebras, Mistral): ssh -t root@office office-addkey"
