// Populate only empty screenshot sets on MovieStream TV's first public version.
// No submissions, replacements, or changes to existing assets.
import { createHash, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { setTimeout as delay } from 'node:timers/promises';
import assert from 'node:assert/strict';

const version = '0.8.1';
const b64 = v => Buffer.from(JSON.stringify(v)).toString('base64url');
function token() {
  const iat = Math.floor(Date.now()/1000);
  const claims = b64({alg:'ES256', kid:process.env.KEY_ID, typ:'JWT'}) + '.' +
    b64({iss:process.env.ISSUER, iat, exp:iat+120, aud:'appstoreconnect-v1'});
  return claims+'.'+sign('sha256',Buffer.from(claims),
    {key:process.env.KEY,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
async function api(path, data) {
  const method = !data ? 'GET' : data.id ? 'PATCH' : 'POST';
  const resp = await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{
    method, redirect:'error', signal:AbortSignal.timeout(25000),
    headers:{Authorization:'Bearer '+token(),'Content-Type':'application/json'},
    body:data ? JSON.stringify({data}) : undefined
  });
  const result = await resp.json();
  if (!resp.ok) throw Error(method+' '+path.split('/')[0]+' '+resp.status+' '+
    result.errors?.map(e=>e.code+' '+e.title).join(', '));
  return result.data;
}
function relationship(type,id) { return {data:{type,id}}; }
async function upload(platform,display,fileName,width,height) {
  const file = await readFile('docs/app-store/'+version+'/'+fileName);
  assert.equal(file.readUInt32BE(16),width);
  assert.equal(file.readUInt32BE(20),height);
  const checksum = createHash('md5').update(file).digest('hex');
  const versions = await api('apps/6846042195/appStoreVersions?filter[platform]='+platform+
    '&filter[versionString]='+version);
  assert.equal(versions.length,1);
  const v=versions[0];
  assert.equal(v.attributes.appStoreState,'PREPARE_FOR_SUBMISSION');
  const locales = await api('appStoreVersions/'+v.id+'/appStoreVersionLocalizations');
  const loc = locales.find(l=>l.attributes.locale==='en-US');
  assert(loc,'Missing en-US');
  let [set] = await api('appStoreVersionLocalizations/'+loc.id+'/appScreenshotSets?filter[screenshotDisplayType]='+display);
  if (!set) set = await api('appScreenshotSets',{
    type:'appScreenshotSets',attributes:{screenshotDisplayType:display},
    relationships:{appStoreVersionLocalization:relationship('appStoreVersionLocalizations',loc.id)}
  });
  const existing = await api('appScreenshotSets/'+set.id+'/appScreenshots');
  if (existing.length) {
    console.log(display,'already populated',existing.map(a=>a.attributes.assetDeliveryState?.state));
    return;
  }
  const asset = await api('appScreenshots',{type:'appScreenshots',attributes:{fileName,fileSize:file.length},
    relationships:{appScreenshotSet:relationship('appScreenshotSets',set.id)}});
  for (const op of asset.attributes.uploadOperations) {
    assert.equal(new URL(op.url).protocol,'https:');
    assert.equal(op.method,'PUT');
    const resp = await fetch(op.url,{method:op.method,redirect:'error',signal:AbortSignal.timeout(30000),
      headers:Object.fromEntries(op.requestHeaders.map(h=>[h.name,h.value])),
      body:file.subarray(op.offset,op.offset+op.length)});
    if (!resp.ok) throw Error('Asset transfer HTTP '+resp.status);
  }
  const path='appScreenshots/'+asset.id;
  await api(path,{type:'appScreenshots',id:asset.id,attributes:{uploaded:true,sourceFileChecksum:checksum}});
  for(let i=0;i<30;i++) {
    await delay(2500);
    const {state,errors}=(await api(path)).attributes.assetDeliveryState;
    if(state==='COMPLETE') {console.log(display,fileName,state);return;}
    if(state==='FAILED') throw Error('Apple rejected screenshot '+errors?.map(e=>e.code).join(','));
  }
  throw Error('Processing timeout');
}
for (const spec of [
  ['TV_OS','APP_APPLE_TV','tv.png',1920,1080],
  ['IOS','APP_IPAD_PRO_3GEN_129','pad.png',2064,2752],
  ['IOS','APP_IPHONE_61','phoneMedium.png',1206,2622],
]) {
  try { await upload(...spec); }
  catch(e) { console.error(spec[1],e.message.replace(/https?:\S+/g,'[url]'));process.exitCode=1; }
}
