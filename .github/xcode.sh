#!/bin/bash
# The Xcode that everything for Apple is tested and built with at GitHub: the same one as for the versions made by hand. Another one can make the app look and
# behave differently. When it isn't there, or GitHub changed what is under its name, this stops.
set -euo pipefail
version=27.3 build=27C47
export DEVELOPER_DIR=/Applications/Xcode_$version.app/Contents/Developer
is=$(xcodebuild -version | tr '\n' ' ')
[ "$is" = "Xcode $version Build version $build " ] || { echo "This machine has \"$is\", and not Xcode $version ($build)." >&2; ls -d /Applications/Xcode* >&2; exit 1; }
echo "DEVELOPER_DIR=$DEVELOPER_DIR" >> "$GITHUB_ENV"
echo "$is"
