# syntax=docker/dockerfile:1
# miniswift images: the pruned official Swift toolchain on a plain Ubuntu, installed from the .deb packages that
# make-packages.sh builds, so the image and the packages cannot drift apart.
#
# Build context: the directory that holds the .deb files (packages/deb). Use build-images.sh, which sets the arguments.
#
#   VARIANT=format     swift format lint | format only                                       (the smallest)
#   VARIANT=toolchain  build, test, coverage, format, publish                                 (default)
#   VARIANT=docs       toolchain + DocC (swift package generate-documentation)
#   VARIANT=full       docs + the real clang, for packages with C or C++ dependencies
# 24.04 is what the official swift images use by default; the packages also run on 22.04 (build with --build-arg BASE=ubuntu:22.04).
ARG BASE=ubuntu:24.04
FROM ${BASE}

ARG TARGETARCH
ARG VARIANT=toolchain
ARG VERSION=unknown

# The .deb files are bind-mounted for this one step instead of copied, so they are not left in an image layer.
RUN --mount=type=bind,source=.,target=/debs \
    set -eux; \
    case "${VARIANT}" in \
      format)    pkgs="miniswift-runtime miniswift-format";; \
      toolchain) pkgs="miniswift-runtime miniswift-format miniswift";; \
      docs)      pkgs="miniswift-runtime miniswift-format miniswift miniswift-docs";; \
      full)      pkgs="miniswift-runtime miniswift-format miniswift miniswift-docs miniswift-clang";; \
      *) echo "unknown VARIANT ${VARIANT}" >&2; exit 2;; \
    esac; \
    files=""; \
    for p in ${pkgs}; do \
      f="$(ls /debs/${p}_*_${TARGETARCH}.deb)"; \
      files="${files} ${f}"; \
    done; \
    export DEBIAN_FRONTEND=noninteractive; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates ${files}; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

LABEL org.opencontainers.image.title="miniswift" \
      org.opencontainers.image.description="The official Swift toolchain, pruned (variant: ${VARIANT})" \
      org.opencontainers.image.version="${VERSION}"

CMD ["bash"]
