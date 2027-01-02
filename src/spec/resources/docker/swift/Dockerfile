# The Swift test environment: make for the SDK's Makefile, pinned to the version the image's
# distribution ships.
FROM swift:6.2@sha256:4e50a9e711e8682a8c42bacfeed204568adfd6985a63b3789a165f28d296a28a

RUN set -eux; \
    command -v make > /dev/null || for i in 1 2 3 4 5; do \
        (apt-get update -qq && apt-get install -y -qq make=4.3-4.1build2) && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done; \
    rm -rf /var/lib/apt/lists/*
