#!/bin/bash
# Pulsara Exchange v6: Binance-style UI, global spot markets, USD-M futures (demo). NEXORA LLC.
set -euo pipefail
B=/opt/pulsara-chain/exchange-v6.tgz
WANT=e03e319043fda7c12c27f8bd49b9310c4293ff371e5cc3ef4a3c3cce07120899
echo "==> Checking bundle"
GOT=$(sha256sum "$B" | cut -d' ' -f1); [ "$GOT" = "$WANT" ] || { echo "Bundle checksum mismatch: $GOT"; exit 1; }
D=/opt/pulsara-chain/exchange; TS=$(date +%Y%m%d-%H%M%S); BK=/opt/pulsara-chain/backups/exchange-$TS
echo "==> Backing up current exchange to $BK (code and data, not node_modules)"
mkdir -p "$BK"; (cd "$D" && tar --exclude=node_modules -czf "$BK/exchange.tgz" .)
echo "==> Installing v6"
tar -xzf "$B" -C "$D"
systemctl restart pulsara-exchange
echo "==> Waiting for live market data from Binance"
for i in $(seq 1 30); do
  R=$(curl -s -m 5 http://127.0.0.1:4720/api/mkt/list || true)
  C=$(printf '%s' "$R" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const j=JSON.parse(s);console.log(j.spot.length+" "+j.fut.length)}catch{console.log("0 0")}})')
  set -- $C; [ "$1" -gt 50 ] && [ "$2" -gt 50 ] && break; sleep 3
done
echo "Spot markets: $1 · Perpetual contracts: $2"
systemctl is-active pulsara-exchange
curl -s -o /dev/null -w "Public site: %{http_code}\n" https://exchange.nexorallc.co/
curl -s -m 8 "https://exchange.nexorallc.co/api/mkt/premium?sym=BTCUSDT" | head -c 160; echo
journalctl -u pulsara-exchange -n 5 --no-pager | tail -5
[ "$1" -gt 50 ] || { echo "WARNING: market data not loaded yet. Send me this output."; exit 1; }
echo "DONE. Backup kept at $BK"
