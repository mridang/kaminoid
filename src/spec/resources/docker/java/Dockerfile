# The Java test environment: make for the SDK's Makefile. Maven dependencies are resolved at run
# time into the cached folder.
FROM maven:3.9-eclipse-temurin-25-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done
