FROM scratch

ARG MANDY_BIN=mandy

LABEL org.opencontainers.image.title="mandy" \
      org.opencontainers.image.description="Zero-JVM Universal POSIX CLI Discovery, Guardrail & MCP Server" \
      org.opencontainers.image.source="https://github.com/aaronbronow/mandy"

COPY ${MANDY_BIN} /mandy
COPY adapters/bash/mandy-cnf.sh /adapters/bash/mandy-cnf.sh

ENTRYPOINT ["/mandy"]
