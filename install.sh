#!/bin/bash
# Pulsara installer. Safe to run again: it updates the code and keeps all user data.
set -e
DOMAIN="${DOMAIN:-scanner.nexorallc.co}"
ADMIN_EMAIL="${ADMIN_EMAIL:-masroorshahani@gmail.com}"
BASE="${BASE_URL:?BASE_URL missing}"
APP=/opt/pulsara
say() { echo -e "\n\033[1;36m==> $*\033[0m"; }
[ "$(id -u)" = 0 ] || { echo "Please run as root (add sudo)."; exit 1; }

say "1/6 Checking Node.js"
need_node=1
if command -v node >/dev/null 2>&1; then v=$(node -v | sed 's/v//;s/\..*//'); [ "$v" -ge 18 ] && need_node=0; fi
if [ "$need_node" = 1 ]; then
  say "Installing Node.js 20"
  apt-get update -y >/dev/null 2>&1 || true
  apt-get install -y ca-certificates curl gnupg >/dev/null 2>&1 || true
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null 2>&1
  apt-get install -y nodejs >/dev/null 2>&1
fi
echo "Node $(node -v)"
NODE_BIN=$(command -v node)

say "2/6 Downloading Pulsara"
mkdir -p $APP /tmp/pulsara-dl
curl -fsSL "$BASE/pulsara.b64" -o /tmp/pulsara-dl/p.b64
base64 -d /tmp/pulsara-dl/p.b64 > /tmp/pulsara-dl/p.tgz
tar tzf /tmp/pulsara-dl/p.tgz >/dev/null
id pulsara >/dev/null 2>&1 || useradd --system --home $APP --shell /usr/sbin/nologin pulsara
rm -rf $APP/public $APP/server.js $APP/package.json
tar xzf /tmp/pulsara-dl/p.tgz -C $APP
mkdir -p $APP/research
curl -fsSL "$BASE/history-track.json.gz" -o $APP/research/history-track.json.gz.new && mv $APP/research/history-track.json.gz.new $APP/research/history-track.json.gz || echo "History data skipped (Time Machine will use live data only)"
mkdir -p $APP/data
chown -R pulsara:pulsara $APP
rm -rf /tmp/pulsara-dl

say "3/6 Choosing a free port"
PORT=3070
if [ -f /etc/systemd/system/pulsara.service ]; then PORT=$(grep -oP 'PORT=\K[0-9]+' /etc/systemd/system/pulsara.service | head -1); fi
if ! systemctl is-active --quiet pulsara 2>/dev/null; then while ss -ltn | grep -q ":$PORT "; do PORT=$((PORT+1)); done; fi
echo "Port $PORT"

say "4/6 Starting the Pulsara service"
cat > /etc/systemd/system/pulsara.service <<UNIT
[Unit]
Description=Pulsara Coin Scanner
After=network-online.target
Wants=network-online.target

[Service]
User=pulsara
WorkingDirectory=$APP
Environment=PORT=$PORT
Environment=DATA_DIR=$APP/data
Environment=ADMIN_EMAIL=$ADMIN_EMAIL
ExecStart=$NODE_BIN $APP/server.js
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=$APP/data

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable pulsara >/dev/null 2>&1
systemctl restart pulsara
sleep 2
curl -fsS "http://127.0.0.1:$PORT/api/ping" >/dev/null && echo "Pulsara is running on port $PORT" || { journalctl -u pulsara -n 30 --no-pager; exit 1; }

say "5/6 Setting up the website address ($DOMAIN)"
command -v nginx >/dev/null 2>&1 || { apt-get install -y nginx >/dev/null 2>&1; }
cat > /etc/nginx/sites-available/$DOMAIN <<NGX
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    client_max_body_size 1m;
    location / {
        proxy_pass http://127.0.0.1:$PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 60s;
    }
}
NGX
ln -sf /etc/nginx/sites-available/$DOMAIN /etc/nginx/sites-enabled/$DOMAIN
nginx -t && systemctl reload nginx

say "6/6 HTTPS certificate"
SERVER_IP=$(curl -fsS -4 https://api.ipify.org 2>/dev/null || curl -fsS -4 https://ifconfig.me 2>/dev/null || echo unknown)
DNS_IP=$(getent ahostsv4 $DOMAIN 2>/dev/null | awk '{print $1; exit}')
echo "This server: $SERVER_IP    $DOMAIN points to: ${DNS_IP:-nothing yet}"
if [ "$SERVER_IP" != "unknown" ] && [ "$SERVER_IP" = "$DNS_IP" ]; then
  command -v certbot >/dev/null 2>&1 || apt-get install -y certbot python3-certbot-nginx >/dev/null 2>&1
  certbot --nginx -d $DOMAIN --non-interactive --agree-tos -m $ADMIN_EMAIL --redirect && echo "HTTPS is ready" || echo "Certificate step failed. Run this command again after a minute."
  echo; echo "DONE. Open https://$DOMAIN"
else
  echo; echo "Pulsara is installed, but $DOMAIN does not point to this server yet."
  echo "Add an A record:  scanner  ->  $SERVER_IP   (at your DNS provider), wait 2 minutes, then run this same command again."
fi
