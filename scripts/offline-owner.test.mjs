import assert from "node:assert/strict";
import { generateKeyPairSync, verify } from "node:crypto";
import { test } from "node:test";

import { appleReader, audienceStamp, verifyAudience } from "./offline-owner.mjs";

const commit = "a".repeat(40);
const groupId = "a0000000-1000-4000-8000-000000000001";
const memberId = "a0000000-1000-4000-8000-000000000002";
const stamp = audienceStamp(commit, "100", groupId, memberId);

function fixture() {
  return [
    { id: "100", attributes: { name: "Phrabit Accounts Pilot", bundleId: "com.phrabit.accounts" } },
    { id: groupId, attributes: { name: "Accounts Pilot Owner", isInternalGroup: true,
      hasAccessToAllBuilds: false, publicLinkEnabled: null } },
    { id: memberId, attributes: { state: "INSTALLED" } },
    { id: memberId, attributes: { state: "INSTALLED" } },
  ].map(item => ({ data: [item], links: {}, meta: { paging: { total: 1 } } }));
}

function mockReader(responses, paths = []) {
  return async path => {
    paths.push(path);
    return responses.shift();
  };
}

test("manual internal pilot, exact app and tester, digest bound to this commit", async () => {
  const paths = [];
  await verifyAudience(mockReader(fixture(), paths), commit, stamp);
  assert.deepEqual(paths, [
    "/v1/apps?filter[bundleId]=com.phrabit.accounts&fields[apps]=bundleId,name&limit=2",
    "/v1/apps/100/betaGroups?limit=2",
    "/v1/betaGroups/" + groupId + "/betaTesters?fields[betaTesters]=state&limit=2",
    "/v1/betaTesters?filter[apps]=100&fields[betaTesters]=state&limit=2",
  ]);
  await assert.rejects(verifyAudience(mockReader(fixture()), "b".repeat(40), stamp));
  await assert.rejects(verifyAudience(mockReader(fixture()), commit, ""));
  await assert.rejects(verifyAudience(async () => { throw new Error("denied"); }, commit, stamp));
});

test("no submission on changed identities, public or automatic distribution, pending tester or partial lists", async () => {
  for (const mutate of [
    rows => { rows[0].data[0].attributes.bundleId = "com.phrabit.app"; },
    rows => { rows[0].data[0].id = "101"; },
    rows => { rows[1].data[0].id = memberId; },
    rows => { rows[1].data[0].attributes.isInternalGroup = false; },
    rows => { rows[1].data[0].attributes.hasAccessToAllBuilds = true; },
    rows => { rows[1].data[0].attributes.publicLinkEnabled = true; },
    rows => { delete rows[1].data[0].attributes.publicLinkEnabled; },
    rows => { rows[2].data[0].attributes.state = "INVITED"; },
    rows => { rows[3].data[0].id = groupId; },
    rows => { rows[2].data[0].id = rows[3].data[0].id = groupId; },
  ]) {
    const rows = fixture();
    mutate(rows);
    await assert.rejects(verifyAudience(mockReader(rows), commit, stamp));
  }
  for (let index = 0; index < 4; index++) {
    for (const mutate of [
      row => { row.links.next = "more"; },
      row => { row.meta.paging.total = 2; },
      row => { row.data.push(row.data[0]); },
      row => { row.data = []; },
    ]) {
      const rows = fixture();
      mutate(rows[index]);
      await assert.rejects(verifyAudience(mockReader(rows), commit, stamp));
    }
  }
});

test("the Apple check only authorizes one GET per short-lived request, using a simulated API", async context => {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const read = appleReader({
    ASC_KEY_ID: "EXAMPLE123", ASC_ISSUER_ID: groupId,
    ASC_PRIVATE_KEY_BASE64: Buffer.from(privateKey.export({ type: "pkcs8", format: "pem" })).toString("base64"),
  });
  const responses = fixture();
  const simulated = context.mock.method(globalThis, "fetch", async (url, options) => {
    const prefix = "https://api.appstoreconnect.apple.com";
    assert.ok(url.startsWith(prefix + "/v1/"));
    assert.equal(options.method, "GET");
    assert.equal(options.redirect, "error");
    const [header, payload, signature] = options.headers.Authorization.slice(7).split(".");
    const claims = JSON.parse(Buffer.from(payload, "base64url"));
    assert.deepEqual(claims.scope, ["GET " + url.slice(prefix.length)]);
    assert.equal(claims.exp - claims.iat, 90);
    assert.ok(verify("sha256", Buffer.from(header + "." + payload),
      { key: publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url")));
    return { ok: true, json: async () => responses.shift() };
  });
  await verifyAudience(read, commit, stamp);
  await assert.rejects(read("/v1/apps/../users"));
  await assert.rejects(read("/v1/builds"));
  assert.equal(simulated.mock.callCount(), 4);
  simulated.mock.mockImplementation(async () => ({ ok: false }));
  await assert.rejects(read("/v1/apps?limit=2"));
});
