# Academy backup restore drill

This drill validates and restores an Academy backup only into an isolated,
disposable PostgreSQL 16 instance. It must never target a VPS, production
database, Supabase project, shared network, or persistent operational volume.

## Evidence source

- GitHub artifact ID: `9126446830`
- Artifact ZIP SHA-256 observed on download:
  `5be91f403cdd7fa075f1d74d3cd86d622b547aa98455fc0ca51d184eceabd89a`
- Logical dump SHA-256:
  `514288424df5da0260cf3059fc2fdd2d2949e4d12a435ad7652cd9021451b47d`
- Physical snapshot SHA-256:
  `a46c5a3a02d137850294f8ea99de876d2d3a844e2794349bc55ee4b1ec73b4ef`
- Source base SHA recorded by the artifact:
  `2d224b99e3e0eefdde2e208a19fc2542b7ec72cb`

## Phase 1 — offline integrity validation

Run:

```bash
bash scripts/verify-academy-backup.sh \
  academy-backup-9126446830.zip \
  5be91f403cdd7fa075f1d74d3cd86d622b547aa98455fc0ca51d184eceabd89a
```

The script is fail-closed. It permits exactly four expected files, rejects
unsafe archive paths, verifies the internal checksum manifest, validates the
logical dump format, validates gzip integrity, and requires a PostgreSQL 16
physical data directory structure. It does not connect to any database.

## Phase 2 — disposable logical restore

Prerequisites:

- a runner dedicated to the drill;
- a locally cached, digest-pinned PostgreSQL 16 container image;
- Docker or Podman configured with no network;
- no production, VPS, Supabase, provider, or deployment credentials;
- disposable tmpfs or encrypted scratch storage;
- CPU, memory, and process limits;
- automatic cleanup on every exit path.

Required procedure:

1. Verify the image digest against the approved release manifest.
2. Create an isolated network namespace with network disabled.
3. Start PostgreSQL 16 with a new empty disposable data volume.
4. Create a database named `academy_restore_drill`.
5. Run `pg_restore --exit-on-error --clean --if-exists --no-owner --no-acl`
   against only the disposable database.
6. Run read-only inventory queries for schemas, tables, constraints, and row
   counts. Compare them with the backup manifest without emitting row data.
7. Stop the database and securely discard the volume.
8. Record the image digest, backup digests, start/end UTC, exit statuses, and
   sanitized inventory hashes in a drill report.

The current execution environment does not contain Docker, Podman, `psql`, or
`pg_restore`, so Phase 2 was not executed here. Installing a database runtime or
using the VPS would violate the isolation requirement.

## Physical snapshot limitation

The physical snapshot has a recognizable PostgreSQL 16 layout and passed gzip
and SHA-256 validation. Starting it is not required for the first restore drill:
the logical dump is the portable recovery source. A physical-start drill must
use a PostgreSQL binary compatible with the precise source build and extension
set, on a separately approved offline runner.
