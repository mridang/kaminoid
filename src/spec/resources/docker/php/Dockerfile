# The PHP test environment. pcov is the coverage driver; brotli and zstd are the optional
# extensions the SDK decodes those content encodings with, so their tests run instead of skipping.
# `yes ''` accepts the default (bundled library) answer to each extension's prompt. phpDocumentor
# is pinned and checked against the SHA-256 digest GitHub publishes for that release asset.
FROM composer:2@sha256:1b73755de4f19775ba6087fd5313664493e06fab72b6fc27dc2044e87bb7c4c3

RUN set -eux; \
    for i in 1 2 3 4 5; do \
        apk add --no-cache $PHPIZE_DEPS \
            && (yes '' | pecl install pcov brotli zstd) \
            && docker-php-ext-enable pcov brotli zstd && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done; \
    for ext in pcov brotli zstd; do php -m | grep -qi "^$ext$"; done; \
    mkdir -p /opt/phpdoc; \
    curl -fsSL --retry 3 -o /opt/phpdoc/phpDocumentor.phar \
        https://github.com/phpDocumentor/phpDocumentor/releases/download/v3.10.0/phpDocumentor.phar; \
    echo "fe1e7c23ba3329aa6f19ac3c807446159a431a195ec5d9163b0c281a15105207  /opt/phpdoc/phpDocumentor.phar" | sha256sum -c -
