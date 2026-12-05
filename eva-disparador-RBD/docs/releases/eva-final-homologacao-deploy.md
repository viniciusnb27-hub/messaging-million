# EVA Final Homologação

## Purpose

`EVA Final Homologação` is the technical release channel name for the final EVA validation phase.

It is a versioned release-evidence label. It does not change the deployed application, authentication, SSO, domain, containers, aliases, deployment workflows, or external feature flags.

The immutable identity of every release remains its full 40-character Git SHA.

## Canonical metadata

- Display name: `EVA Final Homologação`
- Technical ID: `eva-final-homologacao`
- Source branch: `codex/eva-final-homologacao`
- Manifest: [eva-final-homologacao-manifest.json](./eva-final-homologacao-manifest.json)
- Existing production procedure: [production release runbook](../production-release-runbook.md)

The technical ID is documentation metadata only. Do not substitute it for `disparador_freemobi`, the EVA domain, SSO product identifiers, Docker names, image tags, OCI revision labels, or release SHAs.

## Promotion evidence

Before promoting an EVA Final Homologação build, record the following against the release run:

1. Full validated Git SHA from the source branch.
2. Quality validation reference for that exact SHA.
3. Matching frontend and scheduler image tags and OCI revision labels.
4. Healthy web and scheduler verification.
5. Public `X-EVA-Release` header equal to the deployed SHA.
6. Confirmation that no migration or Edge Function deployment was requested unless explicitly reviewed.

## Deployment procedure

Use the existing **Deploy EVA production release** workflow and pass the validated 40-character SHA.

For a documentation-only release such as this one:

- Leave `apply_migrations` set to `false`.
- Leave `deploy_edge_functions` set to `false`.
- Do not change login, session, SSO, domain, container, alias, workflow, or external-flag configuration.
- Verify the published SHA using the existing production runbook.

This document does not authorize a deployment. It only defines the evidence required when a reviewed build is later promoted.
