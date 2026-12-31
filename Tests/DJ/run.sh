#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
src="$PWD/vendor/AudioStreaming/Sources"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "module MeloDJ { header \"$src/MeloDJ/include/MeloDJ.h\" export * }" > "$tmp/module.modulemap"
cxxlib=-lstdc++
if [[ $(uname) == Darwin ]]; then cxxlib=-lc++; export MACOSX_DEPLOYMENT_TARGET=15.0; fi
clang++ -std=c++17 -O3 -Wall -Werror -I"$src/MeloDJ/include" -c "$src/MeloDJ/MeloDJ.cpp" -o "$tmp/dj.o"
swiftc -parse-as-library -O -swift-version 6 -I "$tmp" "$src"/AudioStreaming/DJ/*.swift -whole-module-optimization -emit-module -emit-module-path "$tmp/AudioStreaming.swiftmodule" -module-name AudioStreaming -c -o "$tmp/bridge.o"
python3 Tests/DJ/make_signals.py "$tmp"
swiftc -parse-as-library -swift-version 5 -I "$tmp" App/Favorites.swift App/StagedAudio.swift App/DeckDrop.swift Tests/DJ/ImportChecks.swift "$tmp/bridge.o" "$tmp/dj.o" "$cxxlib" -o "$tmp/import-check"
"$tmp/import-check" "$tmp"
swiftc -parse-as-library -O -swift-version 5 -I "$tmp" Tests/DJ/Checks.swift "$tmp/bridge.o" "$tmp/dj.o" "$cxxlib" -o "$tmp/check"
"$tmp/check" "$tmp"
clang++ -std=c++17 -O3 -I"$src/MeloDJ/include" Tests/DJ/RenderStress.cpp "$tmp/dj.o" -o "$tmp/stress"
"$tmp/stress"
clang++ -std=c++17 -pthread -O3 -I"$src/MeloDJ/include" Tests/DJ/ControlRace.cpp "$tmp/dj.o" -o "$tmp/race"
"$tmp/race"
