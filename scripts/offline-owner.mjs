import { createHash, createPrivateKey, sign } from "node:crypto";
import { pathToFileURL } from "node:url";

const pilot = "com.phrabit.accounts";
const teamGroup = "Accounts Pilot Owner";
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function requireMatch(accepted) {
  if (!accepted) throw new Error("Pilot audience mismatch");
}

function only(response) {
  requireMatch(response?.data?.length === 1 && !response.links?.next);
  requireMatch(response.meta?.paging?.total === undefined || response.meta.paging.total === 1);
  return response.data[0];
}

export function audienceStamp(commit, appId, groupId, memberId) {
  requireMatch(/^[a-f0-9]{40}$/.test(commit) && /^\d+$/.test(appId) && uuid.test(groupId) && uuid.test(memberId));
  return createHash("sha256").update(JSON.stringify([commit, appId, groupId, memberId])).digest("hex");
}

export async function verifyAudience(read, commit, expected) {
  requireMatch(/^[a-f0-9]{64}$/.test(expected));
  const app = only(await read("/v1/apps?filter[bundleId]=" + pilot + "&fields[apps]=bundleId,name&limit=2"));
  requireMatch(/^\d+$/.test(app.id) && app.attributes.bundleId === pilot && app.attributes.name === "Phrabit Accounts Pilot");
  const group = only(await read("/v1/apps/" + app.id + "/betaGroups?limit=2"));
  const settings = group.attributes;
  requireMatch(uuid.test(group.id) && settings.name === teamGroup && settings.isInternalGroup === true);
  requireMatch(settings.hasAccessToAllBuilds === false && [null, false].includes(settings.publicLinkEnabled));
  const member = only(await read("/v1/betaGroups/" + group.id + "/betaTesters?fields[betaTesters]=state&limit=2"));
  const tester = only(await read("/v1/betaTesters?filter[apps]=" + app.id + "&fields[betaTesters]=state&limit=2"));
  requireMatch(member.id === tester.id && member.attributes.state === "INSTALLED");
  requireMatch(audienceStamp(commit, app.id, group.id, member.id) === expected);
}

export function appleReader(env) {
  const keyId = env.ASC_KEY_ID;
  const issuer = env.ASC_ISSUER_ID;
  requireMatch(/^[A-Z0-9]{10}$/.test(keyId) && uuid.test(issuer));
  const bytes = Buffer.from(env.ASC_PRIVATE_KEY_BASE64, "base64");
  let privateKey;
  try {
    privateKey = createPrivateKey(bytes);
  } finally {
    bytes.fill(0);
  }
  requireMatch(privateKey.asymmetricKeyDetails.namedCurve === "prime256v1");
  const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");
  const header = encode({ alg: "ES256", kid: keyId, typ: "JWT" });
  return async path => {
    requireMatch(/^\/v1\/(apps|betaGroups|betaTesters)[/?]/.test(path) && !path.includes(".."));
    const now = Math.floor(Date.now() / 1000);
    const claims = encode({ iss: issuer, iat: now, exp: now + 90, aud: "appstoreconnect-v1", scope: ["GET " + path] });
    const message = header + "." + claims;
    const signature = sign("sha256", Buffer.from(message), { key: privateKey, dsaEncoding: "ieee-p1363" });
    const response = await fetch("https://api.appstoreconnect.apple.com" + path, {
      headers: { Authorization: "Bearer " + message + "." + signature.toString("base64url"), Accept: "application/json" },
      method: "GET", redirect: "error", signal: AbortSignal.timeout(15000),
    });
    requireMatch(response.ok);
    return response.json();
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const env = process.env;
    requireMatch(env.GITHUB_REPOSITORY === "renponpon/phrabit-ios-prototype" && env.GITHUB_REF === "refs/heads/main");
    requireMatch(env.GITHUB_EVENT_NAME === "workflow_dispatch" && env.OWNER_ONLY === "true" &&
      env.GITHUB_SHA === env.REVIEWED_SHA && /^[a-f0-9]{40}$/.test(env.GITHUB_SHA));
    await verifyAudience(appleReader(env), env.GITHUB_SHA, env.OWNER_STAMP);
    process.stdout.write(env.GITHUB_SHA);
  } catch {
    console.error("Pilot audience could not be confirmed. No upload.");
    process.exitCode = 1;
  }
}
