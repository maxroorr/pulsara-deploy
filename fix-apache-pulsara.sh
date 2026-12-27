#!/usr/bin/env bash
# Pulsara Chain: put scan / rpc / exchange.nexorallc.co behind the server's existing Apache (NEXORA LLC)
set -uo pipefail
say(){ printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "Run as root"; exit 1; }
P_SCAN=4710; P_EX=4720; EMAIL=masroorshahani@gmail.com

say "Stopping the unused nginx (Apache serves this server)"
systemctl disable --now nginx >/dev/null 2>&1 || true
rm -f /etc/nginx/sites-enabled/pulsara-chain.conf

say "Checking the Pulsara services"
for s in pulsara-chain pulsara-scan pulsara-exchange; do printf '%-18s %s\n' "$s" "$(systemctl is-active $s)"; done
curl -s -m 5 http://127.0.0.1:$P_SCAN/api/stats | head -c 160; echo
curl -s -m 5 http://127.0.0.1:$P_EX/api/info | head -c 100; echo

say "Adding Apache sites"
a2enmod proxy proxy_http headers rewrite ssl >/dev/null
cat > /etc/apache2/sites-available/pulsara-chain.conf <<EOF
<VirtualHost *:80>
  ServerName scan.nexorallc.co
  ProxyPreserveHost On
  ProxyPass / http://127.0.0.1:$P_SCAN/
  ProxyPassReverse / http://127.0.0.1:$P_SCAN/
</VirtualHost>
<VirtualHost *:80>
  ServerName rpc.nexorallc.co
  ProxyPass / http://127.0.0.1:$P_SCAN/rpc
  ProxyPassReverse / http://127.0.0.1:$P_SCAN/rpc
</VirtualHost>
<VirtualHost *:80>
  ServerName exchange.nexorallc.co
  ProxyPreserveHost On
  ProxyTimeout 3600
  ProxyPass /api/stream http://127.0.0.1:$P_EX/api/stream flushpackets=on
  ProxyPass / http://127.0.0.1:$P_EX/
  ProxyPassReverse / http://127.0.0.1:$P_EX/
</VirtualHost>
EOF
a2ensite pulsara-chain >/dev/null
apachectl configtest || { echo "Apache config error, site disabled again"; a2dissite pulsara-chain >/dev/null; exit 1; }
systemctl reload apache2

say "Getting free SSL certificates (Let's Encrypt)"
apt-get install -y -qq python3-certbot-apache >/dev/null 2>&1 || true
certbot --apache -n --agree-tos -m $EMAIL --redirect -d scan.nexorallc.co -d rpc.nexorallc.co -d exchange.nexorallc.co || echo "SSL step failed: the sites still work on http. Run this script again later."

say "Checking the public sites"
sleep 2
for u in https://scan.nexorallc.co/api/stats https://exchange.nexorallc.co/api/info; do printf '%s -> ' "$u"; curl -s -m 8 -o /dev/null -w '%{http_code}\n' "$u"; done
printf 'https://rpc.nexorallc.co -> '; curl -s -m 8 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' https://rpc.nexorallc.co; echo
printf 'scanner still OK -> '; curl -s -m 8 -o /dev/null -w '%{http_code}\n' https://scanner.nexorallc.co/
echo
echo "DONE. Open https://exchange.nexorallc.co and https://scan.nexorallc.co"
