# The Ruby test environment. The compiler toolchain is installed without build-base: build-base also
# pulls in fortify-headers, whose realpath wrapper aborts the zstd-ruby build on musl ("PATH_MAX
# unset"). gcc, g++, make, musl-dev and linux-headers build every native gem, the dev toolchain's
# (rbs/prism/strscan via steep) and the :optional codec group's (brotli, zstd-ruby).
FROM ruby:4.0-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do \
        apk add --no-cache gcc g++ make musl-dev linux-headers && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done
