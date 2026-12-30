import assert from "node:assert/strict";
import { test } from "node:test";
import { audience, checkOwner, verifyDelivery } from "./owner_internal.mjs";

const group = "deadbeef-0000-0000-0000-000000000001";
const person = "deadbeef-0000-0000-0000-000000000002";
const expected = audience("123", group, person);

function entries() {
  const rows = [
    {type:"apps", id:"123", attributes:{bundleId:"com.phrabit.check0c618a72"}},
    {type:"betaGroups", id:group, attributes:{isInternalGroup:true, hasAccessToAllBuilds:false, publicLinkEnabled:null}},
    {type:"betaTesters", id:person, attributes:{state:"INSTALLED"}},
    {type:"betaTesters", id:person, attributes:{state:"INSTALLED"}},
    {type:"builds", id:"456", attributes:{version:"1", buildAudienceType:"INTERNAL_ONLY"}},
  ].map(item => ({data:[item]}));
  rows[4].data.push({type:"builds", id:"457", attributes:{version:"43.1", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"458", attributes:{version:"43.2", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"459", attributes:{version:"43.3", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"460", attributes:{version:"43.4", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"461", attributes:{version:"43.5", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"462", attributes:{version:"43.6", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"463", attributes:{version:"43.7", buildAudienceType:"INTERNAL_ONLY"}});
  rows[4].data.push({type:"builds", id:"464", attributes:{version:"43.8", buildAudienceType:"INTERNAL_ONLY"}});
  return rows;
}

function mock(rows) {
  const paths = [
    "/v1/apps?filter[bundleId]=com.phrabit.check0c618a72&fields[apps]=bundleId&limit=2",
    "/v1/apps/123/betaGroups?limit=2",
    "/v1/betaGroups/" + group + "/betaTesters?fields[betaTesters]=state&limit=2",
    "/v1/betaTesters?filter[apps]=123&fields[betaTesters]=state&limit=2",
    "/v1/apps/123/builds?fields[builds]=version,buildAudienceType&limit=10",
  ];
  return async path => {
    assert.equal(path, paths.shift());
    return rows.shift();
  };
}

test("only the pinned manual internal audience is accepted", async () => {
  const rows = entries();
  assert.equal(expected, "26859dcf2a02125387433639df34d76b8ec77930b7ca28989319fa645f3f6a1f");
  rows[4].data.reverse();
  await checkOwner(mock(rows), expected);
  assert.equal(rows.length, 0);
  await assert.rejects(verifyDelivery(mock(entries())), /mismatch/);
});

test("reject missing, multiple or paginated records at every stage", async () => {
  for (const index of entries().keys()) {
    for (const change of [{data:[]}, {data:[{}, {}]}, {links:{next:"more"}}, {meta:{paging:{total:7}}}, {meta:{paging:{total:8}}}, {meta:{paging:{total:10}}}]) {
      const rows = entries();
      Object.assign(rows[index], change);
      await assert.rejects(checkOwner(mock(rows), expected), /mismatch/);
    }
  }
});

test("reject changed app, public or automatic groups, other people and repeat uploads", async () => {
  for (const [index, change] of [
    [0, {bundleId:"com.phrabit.app"}], [0, {bundleId:"com.phrabit.accounts"}],
    [1, {isInternalGroup:false}], [1, {hasAccessToAllBuilds:true}], [1, {publicLinkEnabled:true}],
    [2, {state:"INVITED"}], [3, {state:"INVITED"}], [4, {version:"43.9"}], [4, {version:"43.8"}], [4, {buildAudienceType:"APP_STORE_ELIGIBLE"}],
  ]) {
    const rows = entries();
    Object.assign(rows[index].data[0].attributes, change);
    await assert.rejects(checkOwner(mock(rows), expected), /mismatch/);
  }
  const rows = entries();
  rows[2].data[0].id = rows[3].data[0].id = group;
  await assert.rejects(checkOwner(mock(rows), expected), /mismatch/);
});

test("require exactly the nine distinct previous internal builds, never the pending build", async () => {
  for (const edit of [
    builds => builds.pop(),
    builds => { builds[2].id = builds[1].id; },
    builds => { builds[2].attributes.version = "43.1"; },
    builds => { builds[3].id = builds[2].id; },
    builds => { builds[3].attributes.version = "43.2"; },
    builds => { builds[4].id = builds[3].id; },
    builds => { builds[4].attributes.version = "43.3"; },
    builds => { builds[4].attributes.version = "43.5"; },
    builds => { builds[4].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    builds => { builds[5].id = builds[4].id; },
    builds => { builds[5].attributes.version = "43.4"; },
    builds => { builds[5].attributes.version = "43.6"; },
    builds => { builds[5].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    builds => { builds[6].id = builds[5].id; },
    builds => { builds[6].attributes.version = "43.5"; },
    builds => { builds[6].attributes.version = "43.7"; },
    builds => { builds[6].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    builds => { builds[7].id = builds[6].id; },
    builds => { builds[7].attributes.version = "43.6"; },
    builds => { builds[7].attributes.version = "43.8"; },
    builds => { builds[7].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    builds => { builds[8].id = builds[7].id; },
    builds => { builds[8].attributes.version = "43.7"; },
    builds => { builds[8].attributes.version = "43.9"; },
    builds => { builds[8].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
    builds => builds.push({type:"builds", id:"465", attributes:{version:"43.9", buildAudienceType:"INTERNAL_ONLY"}}),
    builds => { builds[1].id = builds[0].id; },
    builds => { builds[1].attributes.version = "1"; },
    builds => { builds[1].attributes.version = "43.4"; },
    builds => { builds[1].attributes.buildAudienceType = "APP_STORE_ELIGIBLE"; },
  ]) {
    const rows = entries();
    edit(rows[4].data);
    await assert.rejects(checkOwner(mock(rows), expected), /mismatch/);
  }
});
