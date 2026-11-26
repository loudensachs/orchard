#!/bin/zsh
# Build a drag-to-Applications installer. Set ORCHARD_SIGN to a signing identity if available.
set -euo pipefail
cd "${0:A:h}"
./build.sh
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
cp -R build/Orchard.app "$staging/"
ln -s /Applications "$staging/Applications"
mkdir -p build
hdiutil create -quiet -volname Orchard -srcfolder "$staging" -format UDZO -ov build/Orchard.dmg
echo "built build/Orchard.dmg"
