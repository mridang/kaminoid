# The Rust test environment: make and cmake for native dependencies, rustfmt and clippy, and
# cargo-nextest, the runner that writes the JUnit XML (`cargo test` cannot). nextest is the
# upstream prebuilt binary, which takes seconds, where `cargo install` compiles it.
FROM rust:1.96-slim

RUN set -eux; \
    for i in 1 2 3 4 5; do \
        (apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates make cmake) && break; \
        [ "$i" = 5 ] && exit 1; sleep 3; \
    done; \
    rm -rf /var/lib/apt/lists/*; \
    rustup component add rustfmt clippy; \
    case "$(uname -m)" in aarch64|arm64) flavour=linux-arm ;; *) flavour=linux ;; esac; \
    curl -fLsS --retry 5 --retry-delay 2 --retry-all-errors "https://get.nexte.st/0.9.137/$flavour" \
        | tar zxf - -C /usr/local/cargo/bin
