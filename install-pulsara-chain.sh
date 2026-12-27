#!/usr/bin/env bash
# Pulsara Chain + Pulsara Scan + Pulsara Exchange installer (NEXORA LLC)
# Usage: bash install-pulsara-chain.sh <bundle-commit-sha> <bundle-sha256>
# Safe to run again: keeps existing chain data, keys and exchange data.
set -euo pipefail
SHA="${1:?commit sha required}"; BUNDLE_SHA="${2:?bundle sha256 required}"
REPO="https://raw.githubusercontent.com/maxroorr/pulsara-deploy/$SHA"
ROOT=/opt/pulsara-chain; SECRETS=$ROOT/secrets; CHAIN=$ROOT/chain
OWNER=0xC56194d56FfAD926c37b814AD987Aec4A4911Aa1
ADMIN_EMAIL=masroorshahani@gmail.com
P_RPC=8645; P_P2P=30313; P_SCAN=4710; P_EX=4720
BESU_V=26.10.2; BESU_SHA=8cc633e19cb23cd38b5d6ad988b725c8533389a773aea65782fd16d37946825b
JRE_URL="https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.5.1%2B2/OpenJDK25U-jre_x64_linux_hotspot_25.0.5.1_2.tar.gz"
JRE_SHA=2edef9e4f81ec5ee426d023336d4cfbd7b4644e99884e7a73a6a867b70b17acf
say(){ printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

say "Checking the server"
[ "$(id -u)" = 0 ] || { echo "Run as root"; exit 1; }
command -v node >/dev/null || { echo "Node.js is missing"; exit 1; }
NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]'); [ "$NODE_MAJOR" -ge 18 ] || { echo "Node.js 18+ needed (found $(node -v))"; exit 1; }
for p in $P_RPC $P_SCAN $P_EX; do if ss -ltn | grep -q ":$p " && ! systemctl is-active --quiet pulsara-chain pulsara-scan pulsara-exchange 2>/dev/null; then echo "Port $p is already used by another program"; ss -ltnp | grep ":$p "; exit 1; fi; done
AVAIL_MB=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo); echo "Free memory: ${AVAIL_MB} MB"
HEAP=768m; [ "$AVAIL_MB" -lt 1500 ] && HEAP=512m; [ "$AVAIL_MB" -lt 900 ] && { echo "Not enough free memory (need about 900 MB)"; exit 1; }
apt-get install -y -qq nginx certbot python3-certbot-nginx curl tar >/dev/null 2>&1 || true
mkdir -p $ROOT/bin $SECRETS $CHAIN && chmod 700 $SECRETS

say "Downloading the app bundle"
cd /tmp && curl -fsSL "$REPO/pulsara-chain-bundle.tgz" -o pulsara-chain-bundle.tgz
echo "$BUNDLE_SHA  pulsara-chain-bundle.tgz" | sha256sum -c -
rm -rf /tmp/pcb && mkdir /tmp/pcb && tar xzf pulsara-chain-bundle.tgz -C /tmp/pcb
for d in app exchange contracts; do mkdir -p $ROOT/$d; cp -r /tmp/pcb/pulsara-chain/$d/. $ROOT/$d/; done

say "Installing Java 25 and Besu $BESU_V (checksums verified)"
if [ ! -x $ROOT/bin/jre25/bin/java ]; then curl -fsSL "$JRE_URL" -o /tmp/jre25.tgz; echo "$JRE_SHA  /tmp/jre25.tgz" | sha256sum -c -; mkdir -p $ROOT/bin/jre25 && tar xzf /tmp/jre25.tgz -C $ROOT/bin/jre25 --strip-components=1; fi
if [ ! -x $ROOT/bin/besu-$BESU_V/bin/besu ]; then curl -fsSL "https://github.com/besu-eth/besu/releases/download/$BESU_V/besu-$BESU_V.tar.gz" -o /tmp/besu.tgz; echo "$BESU_SHA  /tmp/besu.tgz" | sha256sum -c -; tar xzf /tmp/besu.tgz -C $ROOT/bin; fi
export JAVA_HOME=$ROOT/bin/jre25

say "Installing Node packages"
for d in app exchange contracts; do (cd $ROOT/$d && npm install --omit=dev --no-audit --no-fund --silent); done

if [ ! -f $CHAIN/genesis.json ]; then
  say "Creating Pulsara Chain genesis (new validator key + faucet wallet, made on this server)"
  FAUCET_ADDR=$(cd $ROOT/app && node -e "const {Wallet}=require('ethers');const w=Wallet.createRandom();require('fs').writeFileSync('$SECRETS/faucet.key',w.privateKey,{mode:0o600});console.log(w.address)")
  cat > /tmp/qbft.json <<EOF
{ "genesis": { "config": { "chainId": 717171, "berlinBlock": 0, "londonBlock": 0, "shanghaiTime": 0, "cancunTime": 0,
  "qbft": { "blockperiodseconds": 2, "epochlength": 30000, "requesttimeoutseconds": 4 } },
  "nonce": "0x0", "timestamp": "0x0", "gasLimit": "0x1c9c380", "difficulty": "0x1",
  "mixHash": "0x63746963616c2062797a616e74696e65206661756c7420746f6c6572616e6365", "coinbase": "0x0000000000000000000000000000000000000000",
  "alloc": { "${OWNER#0x}": { "balance": "0x33b2e3c9fd0803ce8000000" }, "${FAUCET_ADDR#0x}": { "balance": "0x84595161401484a000000" } } },
  "blockchain": { "nodes": { "generate": true, "count": 1 } } }
EOF
  rm -rf /tmp/qbftnet && $ROOT/bin/besu-$BESU_V/bin/besu operator generate-blockchain-config --config-file=/tmp/qbft.json --to=/tmp/qbftnet --private-key-file-name=key >/dev/null 2>&1
  cp /tmp/qbftnet/genesis.json $CHAIN/genesis.json; cp /tmp/qbftnet/keys/*/key $SECRETS/validator.key; chmod 600 $SECRETS/*.key; rm -rf /tmp/qbftnet
fi

say "Creating services"
cat > /etc/systemd/system/pulsara-chain.service <<EOF
[Unit]
Description=Pulsara Chain validator node (Besu QBFT)
After=network.target
[Service]
Environment=JAVA_HOME=$ROOT/bin/jre25
Environment=BESU_OPTS=-Xmx$HEAP
ExecStart=$ROOT/bin/besu-$BESU_V/bin/besu --data-path=$CHAIN/data --genesis-file=$CHAIN/genesis.json --node-private-key-file=$SECRETS/validator.key --p2p-port=$P_P2P --rpc-http-enabled --rpc-http-host=127.0.0.1 --rpc-http-port=$P_RPC --rpc-http-api=ETH,NET,QBFT,WEB3,TXPOOL --host-allowlist=localhost,127.0.0.1 --min-gas-price=0 --profile=ENTERPRISE --logging=WARN
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/pulsara-scan.service <<EOF
[Unit]
Description=Pulsara Scan explorer, faucet and public RPC
After=pulsara-chain.service
[Service]
WorkingDirectory=$ROOT/app
Environment=PORT=$P_SCAN RPC_URL=http://127.0.0.1:$P_RPC FAUCET_KEY_FILE=$SECRETS/faucet.key DATA_DIR=$ROOT/app/data
ExecStart=$(command -v node) server.js
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/pulsara-exchange.service <<EOF
[Unit]
Description=Pulsara Exchange (CEX)
After=pulsara-chain.service
[Service]
WorkingDirectory=$ROOT/exchange
Environment=PORT=$P_EX RPC_URL=http://127.0.0.1:$P_RPC ADMIN_EMAIL=$ADMIN_EMAIL DATA_DIR=$ROOT/exchange/data
ExecStart=$(command -v node) server.js
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now pulsara-chain >/dev/null 2>&1
say "Waiting for the chain to produce blocks"
B=""; for i in $(seq 1 90); do B=$( (curl -s -m 2 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' http://127.0.0.1:$P_RPC || true) | sed -n 's/.*"result":"\(0x[0-9a-f]*\)".*/\1/p' || true); [ -n "$B" ] && [ "$((B))" -gt 2 ] && break; sleep 2; done
B=${B:-0x0}
echo "Chain block: $((B))"; systemctl is-active pulsara-chain || true; [ "$((B))" -gt 2 ] || { echo "Chain did not start. Log:"; journalctl -u pulsara-chain -n 30 --no-pager; exit 1; }

if [ ! -f $ROOT/contracts/build/deployment.json ]; then
  say "Deploying Pulsara DEX + Token Factory contracts"
  (cd $ROOT/contracts && NODE_PATH=$ROOT/contracts/node_modules NO_COMPILE=1 NO_TEST=1 OWNER=$OWNER RPC_URL=http://127.0.0.1:$P_RPC DEPLOYER_KEY_FILE=$SECRETS/faucet.key node deploy.js)
fi
node -e "const fs=require('fs');const b='$ROOT/contracts/build/';const d=JSON.parse(fs.readFileSync(b+'deployment.json'));const abi=n=>JSON.parse(fs.readFileSync(b+n+'.json')).abi;fs.writeFileSync('$ROOT/app/public/dex/config.js','window.PULSARA_DEX='+JSON.stringify({...d,abi:{router:abi('PulsaraSwapRouter'),factory:abi('PulsaraSwapFactory'),pair:abi('PulsaraSwapPair'),tokenFactory:abi('PulsaraTokenFactory'),token:abi('PulsaraToken')}})+';')"
systemctl enable pulsara-scan pulsara-exchange >/dev/null 2>&1; systemctl restart pulsara-scan pulsara-exchange

say "Configuring nginx for scan / rpc / exchange.nexorallc.co"
cat > /etc/nginx/sites-available/pulsara-chain.conf <<EOF
server { listen 80; server_name scan.nexorallc.co;
  location / { proxy_pass http://127.0.0.1:$P_SCAN; proxy_set_header Host \$host; proxy_set_header X-Forwarded-For \$remote_addr; } }
server { listen 80; server_name rpc.nexorallc.co;
  location / { if (\$request_method = OPTIONS) { add_header Access-Control-Allow-Origin *; add_header Access-Control-Allow-Headers content-type; add_header Access-Control-Allow-Methods 'POST, OPTIONS'; return 204; }
    proxy_pass http://127.0.0.1:$P_SCAN/rpc; proxy_set_header X-Forwarded-For \$remote_addr; } }
server { listen 80; server_name exchange.nexorallc.co; client_max_body_size 1m;
  location /api/stream { proxy_pass http://127.0.0.1:$P_EX; proxy_buffering off; proxy_read_timeout 1h; proxy_set_header X-Forwarded-For \$remote_addr; }
  location / { proxy_pass http://127.0.0.1:$P_EX; proxy_set_header Host \$host; proxy_set_header X-Forwarded-For \$remote_addr; } }
EOF
ln -sf /etc/nginx/sites-available/pulsara-chain.conf /etc/nginx/sites-enabled/pulsara-chain.conf
nginx -t && systemctl reload nginx
say "Getting free SSL certificates (Let's Encrypt)"
certbot --nginx -n --agree-tos -m $ADMIN_EMAIL --redirect -d scan.nexorallc.co -d rpc.nexorallc.co -d exchange.nexorallc.co || echo "SSL step failed: the sites still work on http. Run the same command again later."

say "Checking"
sleep 3
curl -s -m 5 http://127.0.0.1:$P_SCAN/api/stats | head -c 200; echo
curl -s -m 5 http://127.0.0.1:$P_EX/api/info | head -c 120; echo
systemctl is-active pulsara-chain pulsara-scan pulsara-exchange
echo
echo "DONE. Open: https://exchange.nexorallc.co  https://scan.nexorallc.co  RPC: https://rpc.nexorallc.co (Chain ID 717171)"
echo "Register on the exchange with $ADMIN_EMAIL to get the Admin page."
echo "Secrets (validator key, faucet key, exchange hot wallet seed) are only on this server in $SECRETS and $ROOT/exchange/data. Back them up."
