# The Node test environment: make for the SDK's Makefile, and Chromium for the browser suite. The
# wrapper starts Chromium without its sandbox and without the background update and sync traffic.
FROM node:26-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make chromium && break; [ "$i" = 5 ] && exit 1; sleep 3; done; \
    printf '#!/bin/sh\nexec /usr/lib/chromium/chromium --no-sandbox --disable-background-networking --disable-component-update --disable-sync "$@"\n' \
        > /usr/local/bin/chrome-no-sandbox; \
    chmod +x /usr/local/bin/chrome-no-sandbox
