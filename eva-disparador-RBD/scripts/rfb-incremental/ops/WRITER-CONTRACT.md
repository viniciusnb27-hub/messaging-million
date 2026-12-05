# Cofre writer contract

The immutable writer binary is the only component allowed to map staged RFB data into the existing Cofre authority. Its absolute path and SHA-256 are mandatory.

It must accept exactly one mode (`--preflight`, `--dry-run`, or `--apply`) plus `--run-id`, `--source-url`, and `--lock-key`. It reads the DSN from `RFB_COFRE_DSN`, never from argv or stdout. It must acquire a PostgreSQL advisory lock derived from the lock key, use one transaction per release, never hard-delete a company solely because it is absent, and preserve immutable receipts/change events.

Stdout must contain one JSON receipt only, with `schema_version=1`, the supplied UUID/mode, status, timestamps and non-negative redacted counts. Raw rows, DSNs, credentials, CPF/QSA and source payloads are forbidden. `apply` must be idempotent by source version and file digest.

This repository does not contain the current Cofre canonical table mapping. The deploy preflight must remain blocked until the Cofre owner supplies and signs this writer artifact.
