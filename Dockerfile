FROM scratch

ARG TARGETARCH
ARG BIN_DIR=dist

LABEL org.opencontainers.image.title="mandy" \
      org.opencontainers.image.description="Zero-JVM Universal POSIX CLI Discovery, Guardrail & MCP Server" \
      org.opencontainers.image.source="https://github.com/aaronbronow/mandy"

COPY ${BIN_DIR}/${TARGETARCH}/mandy /mandy
COPY adapters/bash/mandy-cnf.sh /adapters/bash/mandy-cnf.sh

ENTRYPOINT ["/mandy"]
