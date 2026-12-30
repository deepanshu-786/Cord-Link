#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
"${CXX:-c++}" -std=c++17 -O2 -Wall -Wextra -Wpedantic engine/main.cpp -o build/cord-engine
python3 tests/test_engine.py
if command -v pkg-config >/dev/null && pkg-config --exists libmtp; then
 "${CXX:-c++}" -std=c++17 -O2 -Wall -Wextra -Wpedantic $(pkg-config --cflags libmtp) engine/mtp.cpp $(pkg-config --libs libmtp) -o build/cord-mtp
 build/cord-mtp devices
else
 echo "MTP physical integration not available; install libmtp and connect an Android phone for device tests."
fi
