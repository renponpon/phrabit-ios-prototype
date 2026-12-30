import { createHash } from "node:crypto";
import { pathToFileURL } from "node:url";
import { appleReader } from "./offline-owner.mjs";

const bundle = "com.phrabit.check0c618a72";
const owner = "c18e1cd0d4517d376d1b1c2bfb024928ddc660aacdaa14d4c42d1d5904a97d8b";
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function requireOwner(condition) {
  if (!condition) throw new Error("Isolated TestFlight policy mismatch");
}

function only(response, type) {
  requireOwner(Array.isArray(response?.data) && response.data.length === 1 && !response.links?.next);
  requireOwner(response.meta?.paging?.total === undefined || response.meta.paging.total === 1);
  const [item] = response.data;
  requireOwner(item.type === type && typeof item.id === "string" && item.attributes);
  return item;
}

export function audience(app, group, person) {
  return createHash("sha256").update(JSON.stringify([bundle, "43.9", app, group, person])).digest("hex");
}

export async function checkOwner(read, expected) {
  const app = only(await read("/v1/apps?filter[bundleId]=" + bundle + "&fields[apps]=bundleId&limit=2"), "apps");
  requireOwner(/^\d+$/.test(app.id) && app.attributes.bundleId === bundle);
  const path = "/v1/apps/" + app.id;
  const group = only(await read(path + "/betaGroups?limit=2"), "betaGroups");
  const policy = group.attributes;
  requireOwner(uuid.test(group.id) && policy.isInternalGroup === true && policy.hasAccessToAllBuilds === false &&
    [null, false].includes(policy.publicLinkEnabled));
  const member = only(await read("/v1/betaGroups/" + group.id + "/betaTesters?fields[betaTesters]=state&limit=2"), "betaTesters");
  const tester = only(await read("/v1/betaTesters?filter[apps]=" + app.id + "&fields[betaTesters]=state&limit=2"), "betaTesters");
  requireOwner(uuid.test(member.id) && member.id === tester.id && member.attributes.state === "INSTALLED" &&
    tester.attributes.state === "INSTALLED" && audience(app.id, group.id, tester.id) === expected);
  const versions = ["1", "43.1", "43.2", "43.3", "43.4", "43.5", "43.6", "43.7", "43.8"];
  const previous = await read(path + "/builds?fields[builds]=version,buildAudienceType&limit=10");
  requireOwner(Array.isArray(previous?.data) && previous.data.length === versions.length && !previous.links?.next &&
    (previous.meta?.paging?.total === undefined || previous.meta.paging.total === versions.length));
  requireOwner(previous.data.every(item => item?.type === "builds" && typeof item.id === "string" &&
    item.id.length > 0 && item.attributes?.buildAudienceType === "INTERNAL_ONLY") &&
    new Set(previous.data.map(item => item.id)).size === versions.length &&
    versions.every(version => previous.data.some(item => item.attributes.version === version)));
}

export async function verifyDelivery(read) {
  await checkOwner(read, owner);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const env = process.env;
    const repo = "renponpon/phrabit-ios-prototype";
    requireOwner(process.argv.length === 2 && env.GITHUB_ACTIONS === "true" && env.GITHUB_REPOSITORY === repo &&
      env.GITHUB_REF === "refs/heads/main" && env.GITHUB_EVENT_NAME === "workflow_dispatch" &&
      env.GITHUB_WORKFLOW_REF === repo + "/.github/workflows/original-owner-signing.yml@refs/heads/main" &&
      env.GITHUB_JOB === "owner" && env.GITHUB_ACTOR === "renponpon" && env.GITHUB_TRIGGERING_ACTOR === "renponpon" &&
      env.GITHUB_RUN_ATTEMPT === "1" && env.GITHUB_SHA === env.REVIEWED_HEAD && /^[0-9a-f]{40}$/.test(env.GITHUB_SHA));
    await verifyDelivery(appleReader(env));
    console.log("PASS: one installed owner, manual internal group, only previous internal builds 1, 43.1, 43.2, 43.3, 43.4, 43.5, 43.6, 43.7 and 43.8 exist");
  } catch {
    console.error("Cannot confirm the isolated app, owner and unused build. Stop without submitting.");
    process.exitCode = 1;
  }
}
