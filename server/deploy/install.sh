#!/bin/bash
# Run as root from this folder, on the machine, with an image that is there already. Keeps settings and data.
set -euo pipefail
cd "$(dirname "$0")"
install -d -m 755 /opt/tiptop /opt/tiptop/web
install -d -m 700 /opt/tiptop/docker
# 65532 is the user in the image.
install -d -m 700 -o 65532 -g 65532 /opt/tiptop/backups
install -m 644 compose.yml /opt/tiptop/
install -m 755 tiptop-update tiptop-backup /opt/tiptop/
[ -e /opt/tiptop/server.env ] || install -m 600 server.env /opt/tiptop/
install -m 644 tiptop-update.service tiptop-update.timer tiptop-backup.service tiptop-backup.timer /etc/systemd/system/
systemctl daemon-reload
[ $# -eq 0 ] || /opt/tiptop/tiptop-update "$1"
