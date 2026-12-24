import { sign } from 'node:crypto';
const encode = o => Buffer.from(JSON.stringify(o)).toString('base64url');
const now = Math.floor(Date.now()/1000);
const data = encode({alg:'ES256', kid:process.env.KEY_ID, typ:'JWT'}) + '.' +
  encode({iss:process.env.ISSUER, iat:now, exp:now+60, aud:'appstoreconnect-v1'});
const signature = sign('sha256', Buffer.from(data), {
  key: process.env.KEY, dsaEncoding:'ieee-p1363'
}).toString('base64url');
async function get(path) {
  const response = await fetch('https://api.appstoreconnect.apple.com'+path,{headers:{Authorization:'Bearer '+data+'.'+signature},redirect:'error'});
  const result = await response.json();
  if (!response.ok) console.log(response.status, result.errors?.map(e=>[e.code,e.title]));
  return result;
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
  if (state === 'VALID' && ['IN_BETA_TESTING', 'READY_FOR_BETA_TESTING', 'READY_FOR_BETA_SUBMISSION'].includes(beta?.internalBuildState)) process.exit(0);
}
process.exit(2);
