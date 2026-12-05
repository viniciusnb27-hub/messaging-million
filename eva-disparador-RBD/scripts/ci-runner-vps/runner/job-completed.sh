#!/usr/bin/env bash
# ACTIONS_RUNNER_HOOK_JOB_COMPLETED: clean up and tell the entrypoint this
# container is done (one job per container).
/opt/eva-ci/job-cleanup.sh
touch /tmp/eva-ci-job-done
