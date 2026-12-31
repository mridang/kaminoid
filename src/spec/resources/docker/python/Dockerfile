# The Python test environment: make for the SDK's own docs target. pip installs the SDK's
# dependencies at run time into the cached folder.
FROM python:3.14-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done
