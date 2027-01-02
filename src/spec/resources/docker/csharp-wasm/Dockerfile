# The C# WebAssembly check: make for the SDK's Makefile, and the .NET workloads for browser and
# WASI builds, which are large.
FROM mcr.microsoft.com/dotnet/sdk:10.0-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done; \
    dotnet workload install wasm-tools wasi-experimental
