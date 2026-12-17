# Container image for the Hugging Face safeagents guard proxy.
# Upstream: https://github.com/huggingface/safeagents
FROM python:3.12-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Upstream publishes no releases, so builds pin a commit. Default is the main
# HEAD verified 2026-12-16. Bump deliberately, e.g.:
#   docker compose build --build-arg SAFEAGENTS_REF=<sha|branch>
# An empty value falls back to the same default.
ARG SAFEAGENTS_REF=fbc06c774bc22c8f0cc2abd463bc07ecda9cd6cc
RUN ref="${SAFEAGENTS_REF:-fbc06c774bc22c8f0cc2abd463bc07ecda9cd6cc}" \
    && pip install --no-cache-dir "safeagents @ git+https://github.com/huggingface/safeagents@${ref}" \
    && python -c "import safeagents, atif_scan" \
    && safeagents --help > /dev/null

# Non-root runtime user. The journal mount must be writable by it:
#   mkdir -p journal && sudo chown 10001:10001 journal
RUN useradd --uid 10001 --create-home --shell /usr/sbin/nologin safeagents \
    && mkdir -p /data \
    && chown 10001:10001 /data

WORKDIR /data
VOLUME ["/data"]
EXPOSE 8787

USER 10001:10001

# Real command is assembled from environment in docker-compose.yml.
CMD ["sh", "-c", "echo 'run via docker compose (command is defined there)' && exit 1"]