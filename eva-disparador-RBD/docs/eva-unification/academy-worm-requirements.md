# Independent immutable Academy backup requirements

The GitHub artifact provides encrypted-at-rest storage and 90-day retention,
but it is not sufficient evidence of an independent WORM copy.

## Required target

Provision a storage account controlled separately from GitHub and the
production runtime with:

- object versioning enabled;
- compliance-mode object lock or an equivalently locked retention policy;
- minimum retention of 90 days, subject to the organization's legal policy;
- server-side encryption with a separately controlled key;
- least-privilege uploader that can create objects but cannot delete, shorten
  retention, bypass governance, or administer keys;
- a separate read-only auditor identity;
- recorded object version ID, ETag/provider checksum, SHA-256, retention-until
  UTC, region, encryption key ID, and upload audit event;
- periodic download and offline checksum verification;
- restore drills from the immutable copy, not from GitHub.

## Acceptance gate

The WORM gate passes only when all of the following are independently observed:

1. The uploaded ZIP SHA-256 equals
   `5be91f403cdd7fa075f1d74d3cd86d622b547aa98455fc0ca51d184eceabd89a`.
2. The provider reports a locked compliance retention deadline.
3. A delete/overwrite attempt by the uploader is denied.
4. A fresh download from the immutable provider passes
   `scripts/verify-academy-backup.sh`.
5. A logical restore succeeds in an offline disposable PostgreSQL 16 runner.

No provider was selected and no account, bucket, cost, retention lock, or upload
was created by this change. Locking a retention policy can be irreversible and
must be approved against the organization's retention obligations before use.
