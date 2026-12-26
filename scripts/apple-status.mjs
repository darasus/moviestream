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
const versions = await get('/v1/apps/6846042195/appStoreVersions?limit=10');
for (const {attributes: v} of versions.data) {
  console.log('Store version', v.platform, v.versionString, v.appStoreState, v.appVersionState, v.releaseType);
}
const submissions = await get('/v1/apps/6846042195/reviewSubmissions?limit=10');
for (const {attributes: s} of submissions.data) {
  console.log('Review status', s.platform, s.state, s.submittedDate);
}
