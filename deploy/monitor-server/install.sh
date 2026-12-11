#!/bin/sh
# Third Eye monitor on the Lightsail server (Ubuntu 22.04/24.04), next to the iTeam relay.
# Run by the "Monitor server" workflow:   sudo sh /tmp/install.sh /tmp
# (the folder holds thirdeye-monitor-linux-amd64 / -arm64 and, optionally, AuthKey_XXXXXXXXXX.p8).
# Safe to run again: it only replaces the program; the pairing, watched trades and keys are kept.
set -eu
SRC="${1:-/tmp}"
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
DATA=/var/lib/thirdeye-monitor
OPT=/opt/thirdeye-monitor

case "$(uname -m)" in
  x86_64) BIN="$SRC/thirdeye-monitor-linux-amd64" ;;
  aarch64|arm64) BIN="$SRC/thirdeye-monitor-linux-arm64" ;;
  *) echo "Unsupported processor: $(uname -m)"; exit 1 ;;
esac
[ -f "$BIN" ] || { echo "Program not found: $BIN"; exit 1; }

echo "== Folders and user"
id thirdeye >/dev/null 2>&1 || useradd --system --home "$DATA" --shell /usr/sbin/nologin thirdeye
install -d -o thirdeye -g thirdeye -m 700 "$DATA"
install -d -m 755 "$OPT"
install -m 755 "$BIN" "$OPT/thirdeye-monitor.next"
mv "$OPT/thirdeye-monitor.next" "$OPT/thirdeye-monitor"
rm -f "$SRC"/thirdeye-monitor-linux-*

echo "== Apple push key"
for f in "$SRC"/AuthKey_*.p8; do
  [ -f "$f" ] || continue
  install -o thirdeye -g thirdeye -m 600 "$f" "$DATA/$(basename "$f")"
  rm -f "$f"
  echo "   installed $(basename "$f")"
done
if ! ls "$DATA"/AuthKey_*.p8 >/dev/null 2>&1 && [ -f /etc/iteam-relay/relay.env ]; then
  # An APNs .p8 key belongs to the Apple developer team, so the relay's key can also send Third Eye pushes.
  KF=$(sed -n 's/^APNS_KEY_FILE=//p' /etc/iteam-relay/relay.env | head -1)
  KID=$(sed -n 's/^APNS_KEY_ID=//p' /etc/iteam-relay/relay.env | head -1)
  if [ -n "$KF" ] && [ -f "$KF" ] && [ -n "$KID" ]; then
    install -o thirdeye -g thirdeye -m 600 "$KF" "$DATA/AuthKey_$KID.p8"
    echo "   using the iTeam relay's Apple key ($KID)"
  fi
fi
ls "$DATA"/AuthKey_*.p8 >/dev/null 2>&1 || echo "   no Apple key yet: alerts are kept but not pushed (see README)"

echo "== Background service"
cat > /etc/systemd/system/thirdeye-monitor.service <<'UNIT'
[Unit]
Description=Third Eye monitor (trade alerts)
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
User=thirdeye
Group=thirdeye
Environment=TZ=Asia/Kolkata
ExecStart=/opt/thirdeye-monitor/thirdeye-monitor run -data /var/lib/thirdeye-monitor
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=/var/lib/thirdeye-monitor
MemoryMax=256M

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable thirdeye-monitor >/dev/null 2>&1 || true
systemctl restart thirdeye-monitor

echo "== Tailscale (private link to your iPhone; nothing is opened to the internet)"
if ! command -v tailscale >/dev/null 2>&1; then
  curl -fsSL https://tailscale.com/install.sh | sh
fi

cat > /usr/local/bin/thirdeye-pair <<'PAIR'
#!/bin/sh
# Signs the server in to Tailscale (first time), publishes the monitor to your tailnet and shows a pairing code.
set -eu
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
if ! tailscale status >/dev/null 2>&1; then
  echo "Sign this server in to Tailscale with the SAME account as your iPhone. Open the link below:"
  tailscale up --hostname=thirdeye-server
fi
# Only TCP 8788 on the tailnet address. Port 443 is left alone: the iTeam relay listens on it.
tailscale serve --bg --tcp=8788 tcp://127.0.0.1:8787
echo
echo "In Third Eye, type this as the monitor address:  $(tailscale ip -4 | head -1)"
echo
exec sudo -u thirdeye /opt/thirdeye-monitor/thirdeye-monitor pair -data /var/lib/thirdeye-monitor
PAIR
cat > /usr/local/bin/thirdeye-status <<'STAT'
#!/bin/sh
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
systemctl --no-pager --lines=0 status thirdeye-monitor | head -3
exec sudo -u thirdeye /opt/thirdeye-monitor/thirdeye-monitor status -data /var/lib/thirdeye-monitor
STAT
chmod 755 /usr/local/bin/thirdeye-pair /usr/local/bin/thirdeye-status

sleep 4
if systemctl is-active --quiet thirdeye-monitor; then
  echo "Third Eye monitor $("$OPT/thirdeye-monitor" version) is running."
else
  echo "The monitor did not start:"; journalctl -u thirdeye-monitor --no-pager -n 20; exit 1
fi
if tailscale status >/dev/null 2>&1; then
  tailscale serve --bg --tcp=8788 tcp://127.0.0.1:8787 >/dev/null 2>&1 || true
  echo "Tailscale is signed in. For a pairing code, run in the Lightsail browser terminal:  thirdeye-pair"
else
  echo "Next, in the Lightsail browser terminal, run:  thirdeye-pair"
fi
