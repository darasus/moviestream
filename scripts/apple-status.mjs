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
const builds = await get('/v1/builds?filter[app]=6846042195&include=preReleaseVersion,buildBetaDetail&sort=-uploadedDate&limit=20');
for (const row of builds.data) {
  function related(key) {
    const link = row.relationships[key]?.data;
    return builds.included.find(x => x.id === link?.id && x.type === link?.type)?.attributes;
  }
  const release = related('preReleaseVersion');
  const beta = related('buildBetaDetail');
  if (release?.version === '0.8.8') {
    console.log('Uploaded build', release.platform, release.version, row.attributes.version,
      row.attributes.processingState, beta?.internalBuildState, beta?.externalBuildState);
  }
}
for(const v of versions.data) {
  const review = (await get('/v1/appStoreVersions/'+v.id+'/appStoreReviewDetail')).data;
  console.log(v.attributes.platform,'Reviewer setup', Boolean(review?.attributes?.contactEmail), 'demo account', review?.attributes?.demoAccountRequired, 'notes length',review?.attributes?.notes?.length,'trial noted',/trial/i.test(review?.attributes?.notes));
  for (const l of (await get('/v1/appStoreVersions/'+v.id+'/appStoreVersionLocalizations')).data) {
    console.log(v.attributes.platform,'Listing', l.attributes.locale,'trial noted',/trial/i.test(l.attributes.description),'free claims',/free/i.test(l.attributes.description));
    for (const set of (await get('/v1/appStoreVersionLocalizations/'+l.id+'/appScreenshotSets')).data) {
      const shots = (await get('/v1/appScreenshotSets/'+set.id+'/appScreenshots')).data;
      console.log('Media',set.attributes.screenshotDisplayType,shots.length, shots.map(s=>s.attributes.assetDeliveryState.state).join(' '));
    }
  }
}
for(const row of (await get('/v1/apps/6846042195/buildUploads?filter[cfBundleShortVersionString]=0.8.8')).data) {
  const {platform,cfBundleVersion,state} = row.attributes;
  console.log('Check result',platform,cfBundleVersion,state.state,state.errors?.map(e=>e.code));
}
