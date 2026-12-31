#!/bin/bash
# Makes the folder that is installed on the machine: make.sh <new folder>
# Updating, checking the signature, backing up and putting back work exactly as for Tiptop's server, with scripts that are tested with everything
# going wrong. So there is one version of them, in server/deploy, and this only puts the admin page's names into a copy. test.sh in it tests the copy.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
from=$here/../../server/deploy
mkdir "$1"
cd "$1"
for file in install.sh test.sh tiptop-{update,verify,backup,restore} tiptop-{update,backup}.{service,timer} verifier.Dockerfile; do
    to=${file/#tiptop-/tiptop-admin-}
    sed -E "
        s/tiptop-server/tiptop-admin/g
        s/tiptop-(update|verify|backup|restore|\{)/tiptop-admin-\1/g
        s/tiptop_data/tiptop_admin_data/g
        s|/opt/tiptop([/ ]\|$)|/opt/tiptop-admin\1|g
        s/tiptop\.db/admin.db/g
        s/server\.env/admin.env/g
        s/accounts/users/g
        s|127\.0\.0\.1:8790/v1/health|127.0.0.1:8791/health|g
        s/ci\.yml/admin.yml/g
        s/03:40/03:50/
        s/Tiptop's (server|database)/Tiptop's admin page/
    " "$from/$file" > "$to"
    [ ! -x "$from/$file" ] || chmod 755 "$to"
done
# A name that was forgotten would touch the server.
if grep -nE "tiptop-server|tiptop_data|/opt/tiptop(/|[^-]|$)|tiptop\.db|server\.env|8790|ci\.yml|accounts|tiptop-(update|verify|backup|restore|\{)" ./*; then
    echo "These lines still mean Tiptop's server, so this can't be installed."
    rm install.sh
    exit 1
fi
cp "$here"/{compose.yml,admin.env,nginx.conf} .
