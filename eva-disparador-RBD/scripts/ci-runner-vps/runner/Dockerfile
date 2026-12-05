# GitHub Actions runner for EVA CI jobs (labels: self-hosted, eva-ci).
# Built and run only inside the CI Docker daemon (dind), never on the host's.
ARG RUNNER_VERSION=2.338.1
FROM ghcr.io/actions/actions-runner:${RUNNER_VERSION}

USER root
# Tools the hosted ubuntu-24.04 image has and the EVA jobs expect on PATH.
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl git jq postgresql-client procps \
    python3 unzip xz-utils zip zstd \
  && rm -rf /var/lib/apt/lists/*

COPY --chmod=755 entrypoint.sh job-started.sh job-completed.sh job-cleanup.sh /opt/eva-ci/

USER runner
ENTRYPOINT ["/opt/eva-ci/entrypoint.sh"]
CMD ["run"]
