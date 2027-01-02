# The C# test environment: make for the SDK's Makefile. NuGet packages and dotnet tools are
# restored at run time into the cached folder.
FROM mcr.microsoft.com/dotnet/sdk:10.0-alpine

RUN set -eux; \
    for i in 1 2 3 4 5; do apk add --no-cache make && break; [ "$i" = 5 ] && exit 1; sleep 3; done
