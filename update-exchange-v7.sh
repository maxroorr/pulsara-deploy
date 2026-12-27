#!/bin/bash
# Pulsara Exchange v7: real USDT deposits and withdrawals on Tron (TRC20), BSC (BEP20) and Ethereum (ERC20). NEXORA LLC.
set -euo pipefail
B=/opt/pulsara-chain/exchange-v7.tgz
WANT=a625bbc284b9999146ab59695db7e8fcca5b003e80c4c66bd6ffa40e40784b14
echo "==> Checking bundle"
GOT=$(sha256sum "$B" | cut -d' ' -f1); [ "$GOT" = "$WANT" ] || { echo "Bundle checksum mismatch: $GOT"; exit 1; }
D=/opt/pulsara-chain/exchange; TS=$(date +%Y%m%d-%H%M%S); BK=/opt/pulsara-chain/backups/exchange-$TS
echo "==> Backing up current exchange to $BK (code and data, not node_modules)"
mkdir -p "$BK"; (cd "$D" && tar --exclude=node_modules -czf "$BK/exchange.tgz" .)
echo "==> Installing v7"
tar -xzf "$B" -C "$D"
systemctl restart pulsara-exchange
sleep 6
systemctl is-active pulsara-exchange
curl -s -o /dev/null -w "Public site: %{http_code}\n" https://exchange.nexorallc.co/
curl -s -m 8 https://exchange.nexorallc.co/api/networks | head -c 300; echo
echo "==> Checking Tron, BSC and Ethereum from this server"
cd "$D" && DATA_DIR="$D/data" node netcheck.js
journalctl -u pulsara-exchange -n 4 --no-pager | tail -4
echo "DONE. Backup kept at $BK"
