# The Dart test environment: make for the SDK's Makefile, and Chromium for `dart test -p chrome`.
# The wrapper starts Chromium without its sandbox and without the background update and sync traffic.
FROM dart:stable@sha256:6440c7d5fd8713b0706d0b6190eb2be7ad896101e225fc9d7657034b23ab0592

RUN set -eux; \
    for i in 1 2 3 4 5; do \
        (apt-get update -qq && apt-get install -y -qq make chromium) && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done; \
    rm -rf /var/lib/apt/lists/*; \
    chrome=/usr/lib/chromium/chromium; \
    [ -x "$chrome" ] || chrome="$(readlink -f "$(command -v chromium || command -v chromium-browser)")"; \
    printf '#!/bin/sh\nexec %s --no-sandbox --disable-background-networking --disable-component-update --disable-sync "$@"\n' "$chrome" \
        > /usr/local/bin/chrome-no-sandbox; \
    chmod +x /usr/local/bin/chrome-no-sandbox
