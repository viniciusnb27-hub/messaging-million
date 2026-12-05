#!/usr/bin/env bash
# ACTIONS_RUNNER_HOOK_JOB_STARTED: every job starts on an empty CI daemon.
exec /opt/eva-ci/job-cleanup.sh
