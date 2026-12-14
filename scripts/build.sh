#!/bin/zsh
# Builds with swiftc directly: Swift Package Manager fails to link manifests on this Mac.
#   scripts/build.sh          core library, checks (and runs them), Kopi.app
set -euo pipefail
cd "$(dirname "$0")/.."
out=build
mkdir -p $out
flags=(-swift-version 5 -target arm64-apple-macosx14.2 -O)

# This Mac's Command Line Tools keep a stale module.modulemap beside bridging.modulemap,
# which redefines SwiftBridging. Hide the stale file for our build only (no sudo needed).
clt=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f $clt/module.modulemap && -f $clt/bridging.modulemap ]]; then
  : > $out/empty.modulemap
  print -r -- "{\"version\":0,\"roots\":[{\"type\":\"directory\",\"name\":\"$clt\",\"contents\":[{\"type\":\"file\",\"name\":\"module.modulemap\",\"external-contents\":\"$PWD/$out/empty.modulemap\"}]}]}" > $out/overlay.yaml
  flags+=(-vfsoverlay $PWD/$out/overlay.yaml -Xcc -ivfsoverlay -Xcc $PWD/$out/overlay.yaml)
fi

swiftc $flags -parse-as-library -emit-library -static -emit-module -module-name LyricsCore \
  -emit-module-path $out/LyricsCore.swiftmodule -o $out/libLyricsCore.a Sources/LyricsCore/*.swift
link=(-I $out -L $out -lLyricsCore)

swiftc $flags $link -o $out/LyricsChecks Sources/LyricsChecks/main.swift
$out/LyricsChecks

if [[ -d Sources/Lyrics ]] && ls Sources/Lyrics/*.swift >/dev/null 2>&1; then
  app=$out/KopiBar.app
  mkdir -p $app/Contents/MacOS
  swiftc $flags $link -parse-as-library -o $app/Contents/MacOS/KopiBar Sources/Lyrics/*.swift
  cp scripts/Info.plist $app/Contents/Info.plist
  # Releases set the version; local builds keep the one in VERSION.
  version=${KOPI_VERSION:-$(<VERSION)}
  plutil -replace CFBundleShortVersionString -string "$version" $app/Contents/Info.plist
  plutil -replace CFBundleVersion -string "${KOPI_BUILD:-1}" $app/Contents/Info.plist
  mkdir -p $app/Contents/Resources
  cp assets/Kopi.icns assets/MenuBar.png $app/Contents/Resources/
  # macOS ties permissions to the signature. An ad-hoc signature changes with every build, so
  # permissions are asked again. A certificate named "Lyrics Dev" keeps them across builds.
  if security find-identity -p codesigning | grep -q '"Lyrics Dev"'; then
    codesign --force --sign "Lyrics Dev" $app
  else
    codesign --force --sign - $app
    print "note: ad-hoc signed; macOS will ask for permissions again (docs/RESEARCH.md)"
  fi
  echo "built $app"
fi
