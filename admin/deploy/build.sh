#!/bin/bash
# The build number of the admin page in a commit: build.sh [commit]
# Named after what goes into it, so that another file here doesn't make a new page.
set -euo pipefail
cd "$(dirname "$0")/../.."
at=${1:-HEAD}
parts=$(git rev-parse "$at":admin/{src,page,Cargo.toml,Cargo.lock,Dockerfile} "$at:design/icon/icon-small.svg")
sha256sum <<< "$parts" | cut -c1-16
