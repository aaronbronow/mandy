FROM ghcr.io/aaronbronow/mandy:latest AS mandy
FROM ghcr.io/open-webui/open-terminal:latest

USER root
COPY --from=mandy /mandy /usr/local/bin/mandy
COPY --from=mandy /adapters/bash/mandy-cnf.sh /etc/profile.d/mandy-cnf.sh
RUN chmod 0755 /usr/local/bin/mandy \
    && chmod 0644 /etc/profile.d/mandy-cnf.sh \
    && uv pip install --system --no-cache mcp-proxy \
    && printf '\n[ -r /etc/profile.d/mandy-cnf.sh ] && . /etc/profile.d/mandy-cnf.sh\n' >> /etc/bash.bashrc

USER user
ENV BASH_ENV=/etc/profile.d/mandy-cnf.sh
