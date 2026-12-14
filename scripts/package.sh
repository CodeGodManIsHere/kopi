#!/bin/zsh
# Builds KopiBar.app and packs it into dist/KopiBar-<version>.dmg.
#   scripts/package.sh            version from the VERSION file
#   scripts/package.sh 1.2.0      a specific version
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:-$(<VERSION)}
[[ $version == <->.<->.<-> ]] || { print "version must look like 1.2.3, got: $version"; exit 1 }

KOPI_VERSION=$version KOPI_BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1) scripts/build.sh
codesign --verify --strict build/KopiBar.app

stage=build/dmg
rm -rf $stage; mkdir -p $stage dist
ditto build/KopiBar.app $stage/KopiBar.app
# Drag the app onto this to install it.
ln -s /Applications $stage/Applications
dmg=dist/KopiBar-$version.dmg
hdiutil create -quiet -ov -volname "Kopi Bar $version" -srcfolder $stage -fs HFS+ -format UDZO $dmg
hdiutil verify -quiet $dmg
print "packaged $dmg"
