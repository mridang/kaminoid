# The Elixir test environment: make for the SDK's Makefile. Hex, rebar and the dependencies are
# fetched at run time into the cached folders.
FROM elixir:1.19-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done
