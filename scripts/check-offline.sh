#!/bin/bash
# Fails if the sources or the built binary contain networking code.
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0

if grep -rnE 'URLSession|import Network|NWConnection|https?://' Sources Package.swift; then
  echo "FAIL: networking reference in sources"; fail=1
fi

# Vendored libwebp: comments carry licence URLs, so look for actual network calls instead.
if grep -rnE '\b(socket|connect|getaddrinfo|gethostbyname)\s*\(|curl_' Vendor; then
  echo "FAIL: network call in vendored C"; fail=1
fi

BIN=build/TouchWheel.app/Contents/MacOS/TouchWheel
[ -f "$BIN" ] || BIN="$(swift build -c release --show-bin-path)/TouchWheel"
if [ ! -f "$BIN" ]; then echo "FAIL: no binary; run scripts/build-app.sh first"; exit 1; fi
echo "Linked libraries of $BIN:"
otool -L "$BIN" | tail -n +2
if otool -L "$BIN" | grep -E 'Network\.framework|CFNetwork|WebKit|libcurl'; then
  echo "FAIL: networking framework linked"; fail=1
fi

[ $fail -eq 0 ] && echo "PASS: offline check"
exit $fail
