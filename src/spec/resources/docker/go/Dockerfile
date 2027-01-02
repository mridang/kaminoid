# The Go test environment: make for the SDK's Makefile, and gomarkdoc, which the docs target runs
# by name. Dependencies are installed at run time into the cached folder, not here.
FROM golang:1.26-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done; \
    for i in 1 2 3 4 5; do \
        GOBIN=/usr/local/bin go install github.com/princjef/gomarkdoc/cmd/gomarkdoc@v1.1.0 && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done; \
    go clean -cache -modcache
