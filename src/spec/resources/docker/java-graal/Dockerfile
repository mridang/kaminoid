# The GraalVM native-image check. The image is Oracle Linux with no Maven, so Maven comes from the
# distribution.
FROM container-registry.oracle.com/graalvm/native-image:25

RUN set -eux; \
    for i in 1 2 3 4 5; do microdnf -y install maven && break; [ "$i" = 5 ] && exit 1; sleep 3; done; \
    microdnf clean all
