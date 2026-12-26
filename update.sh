#!/bin/bash
# Pulsara safe updater.
# Usage: bash pulsara-update.sh <commit> <package-sha256>
# What it does, in order (and nothing else):
#   1. Downloads the package for that exact commit and checks its SHA-256. Stops on any mismatch.
#   2. Checks the archive and lists what will change.
#   3. Backs up the current code, the data folder (database, sessions, fund data) and the service file, and checks the backup.
#   4. Writes a rollback script for this backup.
#   5. Installs the new code, keeps all data, restarts the Pulsara service only.
#   6. Health check. If Pulsara does not answer, it rolls back by itself.
# It never touches Apache, nginx, SSL certificates, the firewall, DNS or any other site or service.
set -euo pipefail
COMMIT="${1:?commit missing}"; WANT="${2:?package sha256 missing}"
APP="${APP:-/opt/pulsara}"; BK_ROOT="${BK_ROOT:-/root/pulsara-backups}"; REL_ROOT="${REL_ROOT:-/root/pulsara-releases}"
REPO="${REPO:-https://raw.githubusercontent.com/maxroorr/pulsara-deploy}"
RESTART="${RESTART_CMD:-systemctl restart pulsara}"; STOP="${STOP_CMD:-systemctl stop pulsara}"
PORT="${PORT:-$(grep -oP 'PORT=\K[0-9]+' /etc/systemd/system/pulsara.service 2>/dev/null | head -1 || echo 3070)}"
say() { echo -e "\n\033[1;36m==> $*\033[0m"; }
die() { echo -e "\033[1;31mSTOPPED: $*\033[0m"; exit 1; }
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "commit must be the full 40-character id"
[[ "$WANT" =~ ^[0-9a-f]{64}$ ]] || die "package sha256 must be 64 hex characters"
[ -d "$APP" ] || die "$APP not found"
TS=$(date -u +%Y%m%d-%H%M%S); REL="$REL_ROOT/$COMMIT"; BK="$BK_ROOT/$TS"
mkdir -p "$REL" "$BK"; chmod 700 "$BK_ROOT" "$BK"

say "1/6 Downloading commit ${COMMIT:0:7} and checking it"
# large packages come in parts (pulsara.b64.01, .02, ...); joined they must match the checksum below
rm -f "$REL/pulsara.b64"
if curl -fsSL "$REPO/$COMMIT/pulsara.b64.01" -o "$REL/part.01" 2>/dev/null; then
  cat "$REL/part.01" > "$REL/pulsara.b64"; i=2
  while P=$(printf '%02d' $i) && curl -fsSL "$REPO/$COMMIT/pulsara.b64.$P" -o "$REL/part.$P" 2>/dev/null; do cat "$REL/part.$P" >> "$REL/pulsara.b64"; i=$((i+1)); done
  rm -f "$REL"/part.*; echo "Downloaded the package in $((i-1)) parts."
else
  curl -fsSL "$REPO/$COMMIT/pulsara.b64" -o "$REL/pulsara.b64"
fi
GOT=$(sha256sum "$REL/pulsara.b64" | cut -d' ' -f1)
echo "expected $WANT"; echo "received $GOT"
[ "$GOT" = "$WANT" ] || die "package checksum does not match. Nothing was changed."
base64 -d "$REL/pulsara.b64" > "$REL/p.tgz"
tar tzf "$REL/p.tgz" > "$REL/files.txt" || die "archive is damaged. Nothing was changed."
grep -qx 'server.js' "$REL/files.txt" || die "archive has no server.js. Nothing was changed."
if grep -E '(^/|\.\./)' "$REL/files.txt" >/dev/null; then die "archive contains unsafe paths. Nothing was changed."; fi
echo "OK: $(wc -l < "$REL/files.txt") files"

say "2/6 What will change"
mkdir -p "$REL/new" && tar xzf "$REL/p.tgz" -C "$REL/new"
CHANGED=0; for f in $(cd "$REL/new" && find . -type f | sed 's|^\./||'); do if ! cmp -s "$REL/new/$f" "$APP/$f"; then echo "  changed: $f"; CHANGED=$((CHANGED+1)); fi; done | head -60
echo "(data folder is never replaced)"

say "3/6 Backing up the current version"
tar czf "$BK/code.tgz" -C "$APP" --exclude=./data --exclude=./research .
# the live service keeps writing to data while it is copied; tar then exits 1 ("file changed"), which still leaves a valid archive
if [ -d "$APP/data" ]; then rc=0; tar --warning=no-file-changed -czf "$BK/data.tgz" -C "$APP" data || rc=$?; [ "$rc" -le 1 ] || die "data backup failed. Nothing was changed."; fi
cp -a /etc/systemd/system/pulsara.service "$BK/" 2>/dev/null || true
tar tzf "$BK/code.tgz" >/dev/null || die "code backup check failed. Nothing was changed."
[ -f "$BK/data.tgz" ] && { tar tzf "$BK/data.tgz" >/dev/null || die "data backup check failed. Nothing was changed."; }
( cd "$BK" && sha256sum *.tgz > SHA256SUMS )
echo "Backup: $BK ($(du -sh "$BK" | cut -f1))"

sed "s|^\./||" "$REL/files.txt" | cut -d/ -f1 | grep -v "^$" | grep -vx data | grep -vx research | sort -u > "$BK/new-top.txt"
say "4/6 Writing the rollback script"
cat > "$BK/rollback.sh" <<RB
#!/bin/bash
# Rolls Pulsara back to the code from $TS. Add --with-data to also restore the data folder from that moment
# (that undoes everything users and the fund did since then, so it is off unless you ask for it).
set -e
cd "$BK" && sha256sum -c SHA256SUMS
$STOP || true
while read -r x; do rm -rf "$APP/\$x"; done < "$BK/new-top.txt"
tar xzf "$BK/code.tgz" -C "$APP"
if [ "\${1:-}" = "--with-data" ] && [ -f "$BK/data.tgz" ]; then rm -rf "$APP/data"; tar xzf "$BK/data.tgz" -C "$APP"; fi
chown -R pulsara:pulsara "$APP" 2>/dev/null || true
$RESTART
sleep 3
curl -fsS "http://127.0.0.1:$PORT/api/ping" >/dev/null && echo "Rolled back to $TS. Pulsara is running." || echo "Rolled back, but Pulsara is not answering yet: journalctl -u pulsara -n 40"
RB
chmod 700 "$BK/rollback.sh"; echo "Rollback: bash $BK/rollback.sh"

say "5/6 Installing the new code (data kept)"
while read -r x; do rm -rf "${APP:?}/$x"; done < "$BK/new-top.txt"   # only what the new package replaces; anything else in the folder stays
tar xzf "$REL/p.tgz" -C "$APP"
mkdir -p "$APP/data"; chown -R pulsara:pulsara "$APP" 2>/dev/null || true
$RESTART

say "6/6 Health check"
ok=0; for i in 1 2 3 4 5 6 7 8 9 10; do sleep 2; if curl -fsS "http://127.0.0.1:$PORT/api/ping" >/dev/null; then ok=1; break; fi; done
if [ $ok = 1 ]; then
  A=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/admin/fund" || true)
  echo "Pulsara answers on port $PORT. Admin API without login answers $A (401 = private, as it should be)."
  echo "$TS commit $COMMIT sha256 $WANT ok" >> "$BK_ROOT/deploy-log.txt"
  echo -e "\n\033[1;32mDONE.\033[0m Backup and rollback: $BK"
else
  echo "Pulsara did not answer. Rolling back automatically..."
  bash "$BK/rollback.sh"; echo "$TS commit $COMMIT FAILED, rolled back" >> "$BK_ROOT/deploy-log.txt"; exit 1
fi
