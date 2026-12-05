#!/bin/bash
# Installs the Tharavad KDP desk on the office server and starts a dry run in the background.
# Run as root on the server:
#   curl -fsSL https://raw.githubusercontent.com/vimalcherangattu/taskhub/vimal/epic-mccarthy-96xtf1/tools/office/kdp-desk/install.sh | bash
# Safe to run again. Holds no secrets.
set -euo pipefail
BRANCH=vimal/epic-mccarthy-96xtf1
RAW="https://raw.githubusercontent.com/vimalcherangattu/taskhub/$BRANCH/tools/office/kdp-desk"
J=/opt/office/jobs/kdp-desk
say() { printf '\n== %s\n' "$*"; }

say "1/6 files"
install -d -o office -g office -m 750 /opt/office/jobs "$J" "$J/logs"
curl -fsSL "$RAW/run.sh" -o "$J/run.sh"
curl -fsSL "$RAW/prompt.md" -o "$J/prompt.md"
chmod 755 "$J/run.sh"; chown office:office "$J/run.sh" "$J/prompt.md"

say "2/6 shared upload folder (/config/kdp is the same path on the server and in the browser)"
[ -e /config ] || ln -s /opt/office/browser /config
install -d -o "$(stat -c %u /opt/office/browser)" -g "$(stat -c %g /opt/office/browser)" -m 775 /opt/office/browser/kdp
usermod -aG "$(stat -c %G /opt/office/browser)" office 2>/dev/null || true

say "3/6 DevTools bridge for Playwright (tailnet only)"
cat >/opt/office/compose.override.yml <<'EOF'
services:
  cdp:
    image: alpine/socat:latest
    network_mode: service:ts-home
    depends_on: [browser]
    restart: unless-stopped
    command: ["tcp-listen:9223,fork,reuseaddr", "tcp:127.0.0.1:9222"]
EOF
chown office:office /opt/office/compose.override.yml
(cd /opt/office && docker compose --env-file secrets.env up -d cdp)
IP="$(tailscale ip -4 office-browser 2>/dev/null | head -1)"; IP="${IP:-100.108.20.26}"
sleep 3
if curl -sf -m 10 "http://$IP:9223/json/version" | jq -r .Browser; then CDP=ok; else CDP=fail; echo "DevTools not reachable on $IP:9223"; fi

say "4/6 Playwright MCP for Claude Code (user office)"
sudo -u office -H claude mcp remove --scope user playwright >/dev/null 2>&1 || true
sudo -u office -H claude mcp add --scope user playwright -- npx -y @playwright/mcp@latest --cdp-endpoint "http://$IP:9223"
MCPS="$(sudo -u office -H bash -c 'cd /opt/office/jobs/kdp-desk && timeout 90 claude mcp list' 2>&1 | tail -n 25 || true)"
echo "$MCPS"

say "5/6 daily timer (10:40 IST; the playbook decides if anything is due)"
cat >/etc/systemd/system/kdp-desk.service <<EOF
[Unit]
Description=Tharavad KDP desk (live)
After=network-online.target docker.service
[Service]
Type=oneshot
User=office
Environment=HOME=/home/office
ExecStart=$J/run.sh
TimeoutStartSec=110min
EOF
cat >/etc/systemd/system/kdp-desk-dry.service <<EOF
[Unit]
Description=Tharavad KDP desk (dry run)
[Service]
Type=oneshot
User=office
Environment=HOME=/home/office
ExecStart=$J/run.sh --dry-run
TimeoutStartSec=110min
EOF
cat >/etc/systemd/system/kdp-desk.timer <<'EOF'
[Unit]
Description=Tharavad KDP desk daily 10:40 IST
[Timer]
OnCalendar=*-*-* 10:40:00 Asia/Kolkata
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now kdp-desk.timer

say "6/6 report to Task Hub and start the dry run in the background"
TOKEN="$(grep -m1 '^OFFICE_HEARTBEAT_TOKEN=' /opt/office/secrets.env | cut -d= -f2-)"
curl -sf -m 20 -X POST "https://mbbucsageoyxhekzbmyq.supabase.co/rest/v1/rpc/office_report" \
  -H "apikey: sb_publishable_mVoEHUZ40dF4cp-jRF__IA_hObDMvif" -H "Content-Type: application/json" \
  -d "$(jq -nc --arg t "$TOKEN" --arg s "$([ $CDP = ok ] && echo ok || echo blocked)" \
        --arg x "cdp=$CDP ip=$IP timer=$(systemctl is-enabled kdp-desk.timer) mcp: $MCPS" \
        '{p_token:$t, p_job:"kdp-install", p_status:$s, p_text:$x}')" >/dev/null && echo "reported to Task Hub" || echo "report failed"
systemctl start --no-block kdp-desk-dry.service
echo
echo "Done. The dry run is running in the background (10-30 min). You can close this window."
echo "Next live run: $(systemctl list-timers kdp-desk.timer --no-pager | sed -n 2p | cut -c1-40)"
