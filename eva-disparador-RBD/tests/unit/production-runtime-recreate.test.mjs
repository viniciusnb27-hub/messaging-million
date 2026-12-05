import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parsers } from "prettier/plugins/yaml.mjs";
import {
  disabledScopes,
  prepareRuntimeRecreate,
  verifyRuntimeRecreate,
} from "../../scripts/production-runtime-recreate.mjs";

const release = "a".repeat(40);
const spec = {
  actorUserId: "11111111-1111-4111-8111-111111111111",
  authorizationReference: "synthetic-owner-approval",
  reason: "Reload already staged patient configuration",
};
const environment = () => ({
  RELEASE_SHA: release,
  RUNTIME_RECREATE: "true",
  RUNTIME_RECREATE_CONFIRMATION: "RECREATE_EVA_RUNTIME_SAME_SHA",
  RUNTIME_RECREATE_SPEC: JSON.stringify(spec),
  GITHUB_RUN_ID: "123456",
  GITHUB_RUN_ATTEMPT: "2",
  DEPLOY_APPLICATION: "true",
  EDGE_MANIFEST: "pr156_full",
  ...Object.fromEntries(disabledScopes.map((name) => [name.toUpperCase(), "false"])),
});
const encode = (packet) => Buffer.from(JSON.stringify(packet)).toString("base64");

test("validated same-SHA packet is narrow, non-secret and bound to Actions generation", () => {
  const packet = prepareRuntimeRecreate(environment());
  assert.equal(packet.generation, "r123456-2");
  assert.deepEqual(verifyRuntimeRecreate(encode(packet), release, "r123456-2"), packet);
  assert.equal(packet.scope.deploy_application, true);
  for (const name of disabledScopes) assert.equal(packet.scope[name], false);
});

test("all other scopes fail closed before any production operation", () => {
  for (const name of disabledScopes) {
    for (const value of ["true", undefined])
      assert.throws(() =>
        prepareRuntimeRecreate({ ...environment(), [name.toUpperCase()]: value }),
      );
  }
  for (const changes of [
    { DEPLOY_APPLICATION: "false" },
    { EDGE_MANIFEST: "patient_native_auth" },
    { RUNTIME_RECREATE: "false" },
    { RUNTIME_RECREATE_CONFIRMATION: "" },
    { GITHUB_RUN_ID: "$(bad)" },
    { GITHUB_RUN_ATTEMPT: "0" },
    { RELEASE_SHA: "shortsha" },
    { RUNTIME_RECREATE_SPEC: "null" },
    { RUNTIME_RECREATE_SPEC: JSON.stringify({ ...spec, generation: "operator-chosen" }) },
    { RUNTIME_RECREATE_SPEC: JSON.stringify({ ...spec, actorUserId: "" }) },
    { RUNTIME_RECREATE_SPEC: JSON.stringify({ ...spec, reason: "new\nline authority" }) },
  ])
    assert.throws(() => prepareRuntimeRecreate({ ...environment(), ...changes }));
});

test("VPS packet validation independently rejects tampered scope, SHA and generation", () => {
  const packet = prepareRuntimeRecreate(environment());
  for (const bad of [
    { ...packet, scope: { ...packet.scope, apply_migrations: true } },
    { ...packet, confirmation: "" },
    { ...packet, unexpected: true },
    { ...packet, scope: { ...packet.scope, hiddenMutation: true } },
    { ...packet, generation: "r999-1" },
    { ...packet, releaseSha: "b".repeat(40) },
  ])
    assert.throws(() => verifyRuntimeRecreate(encode(bad), release, packet.generation));
  assert.throws(() => verifyRuntimeRecreate("$(injection)", release, packet.generation));
});

test("parsed deployment workflow stays within 25 inputs and preserves protected immutable gates", () => {
  const source = readFileSync(".github/workflows/deploy-production.yml", "utf8");
  const root = parsers.yaml.parse(source);
  const mapping = root.children[0].children.find((n) => n.type === "documentBody").children[0];
  const member = (node, key) =>
    node.children.find((item) => item.children[0].children[0].value === key).children[1]
      .children[0];
  const inputs = member(member(member(mapping, "on"), "workflow_dispatch"), "inputs");
  assert.equal(inputs.children.length, 25);
  assert.equal(member(member(inputs, "runtime_recreate"), "default").value, "false");
  assert.equal(member(member(inputs, "deploy_application"), "default").value, "true");
  for (const name of disabledScopes)
    assert.equal(member(member(inputs, name), "default").value, "false");
  assert.match(source, /environment: production/);
  assert.match(source, /group: eva-production/);
  assert.match(source, /cancel-in-progress: false/);
  const guard = source
    .split(
      "      - name: Authorize exact-SHA app-only runtime recreation before any production mutation",
    )[1]
    .split("      - uses: denoland/setup-deno")[0];
  assert.match(guard, /if: inputs.runtime_recreate/);
  assert.match(guard, /head_sha="\$RELEASE_SHA" -f branch=main -f event=push/);
  assert.match(guard, /\.status == "completed" and \.conclusion == "success"/);
  for (const name of disabledScopes) assert.ok(guard.includes(`inputs.${name}`));
  assert.ok(
    source.indexOf("Authorize exact-SHA app-only runtime recreation") <
      source.indexOf("Reconcile, preview and apply reviewed pending migrations"),
  );
  assert.match(source, /test "\$\(git rev-parse origin\/main\)" = "\$RELEASE_SHA"/);
  assert.match(source, /StrictHostKeyChecking=yes/);
});
