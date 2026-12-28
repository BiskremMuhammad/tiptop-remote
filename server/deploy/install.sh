#!/bin/bash
# Run as root from this folder, on the machine, with an image that is there already. Keeps settings and data.
set -euo pipefail
cd "$(dirname "$0")"
for tool in curl docker flock setpriv sqlite3; do command -v $tool > /dev/null || { echo "Install $tool first."; exit 1; }; done
sqlite3 -safe :memory: 'SELECT 1' > /dev/null || { echo "sqlite3 has to be 3.37 or newer, or no backup would work."; exit 1; }
install -d -m 755 /opt/tiptop /opt/tiptop/web
install -d -m 700 /opt/tiptop/docker
# Until December 2026 the server could write here.
install -d -m 700 -o root -g root /opt/tiptop/backups
chown -hR root:root /opt/tiptop/backups
install -m 644 compose.yml verifier.Dockerfile /opt/tiptop/
install -m 755 tiptop-update tiptop-verify tiptop-backup tiptop-restore /opt/tiptop/
[ -e /opt/tiptop/server.env ] || install -m 600 server.env /opt/tiptop/
install -m 644 tiptop-update.service tiptop-update.timer tiptop-backup.service tiptop-backup.timer /etc/systemd/system/
systemctl daemon-reload
[ $# -eq 0 ] || /opt/tiptop/tiptop-update "$1"
