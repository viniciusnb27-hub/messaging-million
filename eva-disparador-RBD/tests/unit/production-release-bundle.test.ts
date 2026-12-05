// @vitest-environment node
import { afterEach, describe as vitestDescribe, expect, it } from "vitest";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { skipWithoutGit } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutGit());

const roots: string[] = [];
const workflow = path.resolve(".github/workflows/deploy-production.yml");
const deployScript = path.resolve("scripts/deploy-production-vps.sh");
const staleOrigin = "https://github.com/yattatecnologia-stack/eva-disparador.git";

function fixtureRoot() {
  const root = mkdtempSync(path.join(tmpdir(), "eva-release-bundle-test-"));
  roots.push(root);
  return root;
}

function git(cwd: string, args: string[], ok = true) {
  const result = spawnSync("git", ["-C", cwd, ...args], {
    encoding: "utf8",
    timeout: 10_000,
  });
  expect(result.error).toBeUndefined();
  if (ok) expect(result.status, result.stderr).toBe(0);
  return result;
}

function initializeRepository(directory: string) {
  mkdirSync(directory, { recursive: true });
  git(directory, ["init", "-q", "-b", "main"]);
  git(directory, ["config", "user.name", "Synthetic EVA fixture"]);
  git(directory, ["config", "user.email", "fixture@example.invalid"]);
}

function commitFixture(directory: string, name: string, content: string) {
  writeFileSync(path.join(directory, name), content);
  git(directory, ["add", name]);
  git(directory, ["commit", "-q", "-m", `fixture ${content}`]);
  return git(directory, ["rev-parse", "HEAD"]).stdout.trim();
}

function makeBundle(directory: string, ref = "refs/heads/main") {
  const bundle = path.join(directory, "source.bundle");
  git(directory, ["bundle", "create", bundle, ref]);
  return bundle;
}

function sha256(file: string) {
  return createHash("sha256").update(readFileSync(file)).digest("hex");
}

function assertBundleDigest(bundle: string, expectedDigest: string) {
  if (sha256(bundle) !== expectedDigest) throw new Error("Release bundle SHA256 mismatch.");
}

function verifyAndFetchBundle(
  repo: string,
  bundle: string,
  expectedSha: string,
  expectedDigest: string,
) {
  assertBundleDigest(bundle, expectedDigest);
  git(repo, ["bundle", "verify", bundle]);
  const heads = git(repo, ["bundle", "list-heads", bundle]).stdout.trim();
  if (heads !== `${expectedSha} refs/heads/main`) {
    throw new Error("Release bundle does not contain the requested main SHA.");
  }
  git(repo, ["fetch", "--no-tags", bundle, "refs/heads/main:refs/remotes/origin/main"]);
  const fetchedSha = git(repo, ["rev-parse", "refs/remotes/origin/main"]).stdout.trim();
  if (fetchedSha !== expectedSha) throw new Error("Fetched main does not match the requested SHA.");
  return fetchedSha;
}

function assertForwardAncestor(repo: string, currentSha: string, requestedSha: string) {
  return git(repo, ["merge-base", "--is-ancestor", currentSha, requestedSha], false).status === 0;
}

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

describe("private production release bundle", { timeout: 30_000 }, () => {
  it("fetches the exact main ref from a full bundle without changing the stale origin URL", () => {
    const root = fixtureRoot();
    const source = path.join(root, "source");
    const target = path.join(root, "release-source");
    initializeRepository(source);
    const previousSha = commitFixture(source, "base.txt", "previous release");

    git(root, ["clone", "-q", source, target]);
    git(target, ["remote", "set-url", "origin", staleOrigin]);
    const advancedSha = commitFixture(source, "release.txt", "advanced main");

    const bundle = makeBundle(source);
    const listedHeads = git(source, ["bundle", "list-heads", bundle]).stdout.trim();

    expect(listedHeads).toBe(`${advancedSha} refs/heads/main`);
    expect(verifyAndFetchBundle(target, bundle, advancedSha, sha256(bundle))).toBe(advancedSha);
    expect(git(target, ["remote", "get-url", "origin"]).stdout.trim()).toBe(staleOrigin);
    expect(assertForwardAncestor(target, previousSha, advancedSha)).toBe(true);
    expect(assertForwardAncestor(target, advancedSha, previousSha)).toBe(false);
    expect(git(target, ["rev-parse", "origin/main"]).stdout.trim()).toBe(advancedSha);
  });

  it("rejects a valid bundle when its main SHA differs from the release SHA", () => {
    const root = fixtureRoot();
    const source = path.join(root, "source");
    const target = path.join(root, "target");
    initializeRepository(source);
    const actualSha = commitFixture(source, "main.txt", "actual main");
    git(root, ["clone", "-q", source, target]);
    const bundle = makeBundle(source);
    const previousMain = git(target, ["rev-parse", "refs/remotes/origin/main"]).stdout.trim();

    expect(() => verifyAndFetchBundle(target, bundle, "f".repeat(40), sha256(bundle))).toThrow(
      "Release bundle does not contain the requested main SHA.",
    );
    expect(git(target, ["rev-parse", "refs/remotes/origin/main"]).stdout.trim()).toBe(previousMain);
    expect(previousMain).toBe(actualSha);
  });

  it("rejects a bundle whose advertised branch is not refs/heads/main", () => {
    const root = fixtureRoot();
    const source = path.join(root, "source");
    const target = path.join(root, "target");
    initializeRepository(source);
    const releaseSha = commitFixture(source, "release.txt", "release branch fixture");
    git(source, ["branch", "release"]);
    git(root, ["clone", "-q", source, target]);
    const bundle = makeBundle(source, "refs/heads/release");

    expect(git(source, ["bundle", "list-heads", bundle]).stdout.trim()).toBe(
      `${releaseSha} refs/heads/release`,
    );
    expect(() => verifyAndFetchBundle(target, bundle, releaseSha, sha256(bundle))).toThrow(
      "Release bundle does not contain the requested main SHA.",
    );
  });

  it("rejects a bundle whose bytes no longer match its sealed digest", () => {
    const root = fixtureRoot();
    const source = path.join(root, "source");
    initializeRepository(source);
    commitFixture(source, "main.txt", "sealed bundle fixture");
    const bundle = makeBundle(source);
    const sealedDigest = sha256(bundle);
    const corruptedBundle = path.join(root, "corrupted.bundle");
    const bytes = readFileSync(bundle);
    const lastIndex = bytes.length - 1;
    bytes[lastIndex] = (bytes[lastIndex] ?? 0) ^ 0xff;
    writeFileSync(corruptedBundle, bytes);

    expect(sha256(corruptedBundle)).not.toBe(sealedDigest);
    expect(() => assertBundleDigest(corruptedBundle, sealedDigest)).toThrow(
      "Release bundle SHA256 mismatch.",
    );
  });

  it("rejects a main commit that is divergent from the active production release", () => {
    const root = fixtureRoot();
    const source = path.join(root, "source");
    initializeRepository(source);
    const activeRelease = commitFixture(source, "active.txt", "active release");
    git(source, ["branch", "active-release"]);
    git(source, ["checkout", "-q", "--orphan", "divergent"]);
    const divergentMain = commitFixture(source, "divergent.txt", "divergent main");
    git(source, ["branch", "-M", "main"]);
    const repo = path.join(root, "checked-out-release");
    git(root, ["clone", "-q", source, repo]);

    expect(assertForwardAncestor(repo, activeRelease, divergentMain)).toBe(false);
  });

  it("keeps SHA, digest, pinned-host, bundle cleanup, and forward-only guards in the release code", () => {
    const workflowSource = readFileSync(workflow, "utf8");
    const deploySource = readFileSync(deployScript, "utf8");
    const deployStep = workflowSource
      .split("      - name: Deploy immutable frontend and matching scheduler")[1]
      ?.split("      - name: Capture failed candidate metadata")[0];

    expect(deployStep).toBeTruthy();
    expect(workflowSource).toContain('test "$(git rev-parse origin/main)" = "$RELEASE_SHA"');
    expect(workflowSource).toContain('test "$(git rev-parse refs/heads/main)" = "$RELEASE_SHA"');
    expect(workflowSource).toContain('git bundle create "$bundle" refs/heads/main');
    expect(workflowSource).toContain(
      'test "$(git bundle list-heads "$bundle")" = "$RELEASE_SHA refs/heads/main"',
    );
    expect(workflowSource).toContain('bundle_sha256="$(sha256sum "$bundle" | cut -d \' \' -f 1)"');
    expect(deployStep).toContain("HostKeyAlias=eva-production");
    expect(deployStep).toContain("StrictHostKeyChecking=yes");
    expect(deployStep).toContain('rm -f -- "$bundle"');
    expect(deployStep).toContain("rm -f -- '$bundle_dir/source.bundle'");
    expect(deployStep).toContain(
      'test "$(sha256sum "$bundle" | cut -d \' \' -f 1)" = "$bundle_sha256"',
    );
    expect(deployStep).not.toMatch(/GITHUB_TOKEN|github\.token|secrets\.GITHUB_TOKEN/);

    expect(deploySource).toContain(
      '[[ "$(git -C "$repo_dir" bundle list-heads "$EVA_RELEASE_BUNDLE")" == "$release_sha refs/heads/main" ]]',
    );
    expect(deploySource).toContain(
      'git -C "$repo_dir" fetch --no-tags "$EVA_RELEASE_BUNDLE" refs/heads/main:refs/remotes/origin/main',
    );
    expect(deploySource).toContain('[[ "$remote_main_sha" == "$release_sha" ]]');
    expect(deploySource).toContain(
      'git -C "$repo_dir" merge-base --is-ancestor "$current_release" "$release_sha"',
    );
    expect(deploySource).toContain(
      '[[ -f "$EVA_RELEASE_BUNDLE" && ! -L "$EVA_RELEASE_BUNDLE" && -O "$EVA_RELEASE_BUNDLE" ]]',
    );
    expect(deploySource).not.toContain("GIT_CONFIG_COUNT");
  });
});
