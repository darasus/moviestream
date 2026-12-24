import { sign } from 'node:crypto';
const encode = o => Buffer.from(JSON.stringify(o)).toString('base64url');
const now = Math.floor(Date.now()/1000);
const data = encode({alg:'ES256', kid:process.env.KEY_ID, typ:'JWT'}) + '.' +
  encode({iss:process.env.ISSUER, iat:now, exp:now+60, aud:'appstoreconnect-v1'});
const signature = sign('sha256', Buffer.from(data), {
  key: process.env.KEY, dsaEncoding:'ieee-p1363'
}).toString('base64url');
// The workflow polls again on exit 2 with a fresh short-lived token.
// Authentication, configuration and rejected builds must fail immediately.
async function get(path) {
  try {
    const response = await fetch('https://api.appstoreconnect.apple.com' + path, {
      headers: { Authorization: 'Bearer ' + data + '.' + signature },
      redirect: 'error',
      signal: AbortSignal.timeout(25000)
    });
    if (!response.ok) {
      console.error("App Store Connect returned HTTP", response.status);
      process.exit([408, 429].includes(response.status) || response.status >= 500 ? 2 : 1);
    }
    return await response.json();
  } catch (error) {
    console.error("Retrying App Store Connect status after", error.cause?.code || error.name);
    process.exit(2);
  }
}
const [platform, version, build] = process.argv.slice(2);
const result = await get('/v1/builds?filter[app]=6846042195&include=preReleaseVersion,buildBetaDetail&sort=-uploadedDate&limit=20');
if (!result.data) process.exit(1);
for (const row of result.data) {
  function related(key) {
    const link = row.relationships[key]?.data;
    return result.included.find(x => x.id === link?.id && x.type === link?.type)?.attributes;
  }
  const release = related('preReleaseVersion');
  if (release?.platform !== platform || release.version !== version || row.attributes.version !== build) continue;
  const state = row.attributes.processingState;
  const beta = related('buildBetaDetail');
  console.log(platform, version, build, state, beta?.internalBuildState, beta?.externalBuildState);
  if (row.attributes.expired || ['INVALID', 'FAILED'].includes(state)) process.exit(1);
  if (state === 'VALID' && beta?.internalBuildState === 'IN_BETA_TESTING') process.exit(0);
}
process.exit(2);
