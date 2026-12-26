import { createHash, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { setTimeout as delay } from 'node:timers/promises';
import assert from 'node:assert/strict';

const version = '0.8.8';
const b64 = v => Buffer.from(JSON.stringify(v)).toString('base64url');
function token() {
  const iat = Math.floor(Date.now()/1000);
  const claims = b64({alg:'ES256', kid:process.env.KEY_ID, typ:'JWT'}) + '.' +
    b64({iss:process.env.ISSUER, iat, exp:iat+120, aud:'appstoreconnect-v1'});
  return claims+'.'+sign('sha256',Buffer.from(claims),
    {key:process.env.KEY,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
const app='6846042195', number='77.1';
const link=(type,id)=>({data:{type,id}});
const stage=(...items)=>console.log('Stage',...items);
async function request(path,method='GET',data) {
  const r=await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{
    method, redirect:'error',signal:AbortSignal.timeout(30000),
    headers:{Authorization:'Bearer '+token(),'Content-Type':'application/json'},
    body:data===undefined?undefined:JSON.stringify({data})
  });
  if(r.status===204) return;
  const res=await r.json();
  if(!r.ok) throw Error(method+' '+path.split('/')[0]+' '+r.status+' '+res.errors?.map(e=>[e.code,e.title,e.source?.pointer,e.detail?.replace(/https?:\S+|\S+@\S+|[\da-f-]{20,}/gi,'[redacted]').slice(0,240)].join(' ')).join(', '));
  return res.data;
}
const patch=(type,id,attributes,relationships)=>request(type+'/'+id,'PATCH',{type,id,attributes,relationships});
const create=(type,relationships,attributes)=>request(type,'POST',{type,relationships,attributes});
function one(items,label) {
  if(items.length!==1) throw Error(label+' count: '+items.length);
  return items[0];
}
const specs={
 IOS:[['APP_IPHONE_67','phone.png',1320,2868],['APP_IPHONE_61','phoneMedium.png',1206,2622],['APP_IPAD_PRO_3GEN_129','pad.png',2064,2752]],
 TV_OS:[['APP_APPLE_TV','tv.png',1920,1080]]
};
async function artifact([display,fileName,width,height]) {
  const file=await readFile('docs/app-store/'+version+'/'+fileName);
  assert.equal(file.readUInt32BE(16),width);
  assert.equal(file.readUInt32BE(20),height);
  const md5=bytes=>createHash('md5').update(bytes).digest('hex');
  const old=await readFile('docs/app-store/0.8.1/'+fileName).catch(()=>null);
  return {file,fileName,display,checksum:md5(file),old:old&&md5(old)};
}
async function media(loc,{file,fileName,display,checksum,old}) {
  const sets=await request('appStoreVersionLocalizations/'+loc+'/appScreenshotSets');
  const set=sets.find(x=>x.attributes.screenshotDisplayType===display)||
    await create('appScreenshotSets',{appStoreVersionLocalization:link('appStoreVersionLocalizations',loc)},{screenshotDisplayType:display});
  const path='appScreenshotSets/'+set.id+'/appScreenshots';
  const shots=await request(path);
  const existing=shots.find(x=>x.attributes.sourceFileChecksum===checksum);
  let asset=existing;
  if (!asset) {
    asset=await create('appScreenshots',{appScreenshotSet:link('appScreenshotSets',set.id)},{fileName,fileSize:file.length});
    for(const op of asset.attributes.uploadOperations) {
      assert.equal(new URL(op.url).protocol,'https:');
      assert.equal(op.method,'PUT');
      const resp=await fetch(op.url,{method:'PUT',redirect:'error',signal:AbortSignal.timeout(60000),
        headers:Object.fromEntries(op.requestHeaders.map(h=>[h.name,h.value])),
        body:file.subarray(op.offset,op.offset+op.length)});
      if(!resp.ok) throw Error('Asset transfer HTTP '+resp.status);
    }
    await patch('appScreenshots',asset.id,{uploaded:true,sourceFileChecksum:checksum});
  }
  for(let i=0;i<36;i++) {
    const status=(await request('appScreenshots/'+asset.id)).attributes.assetDeliveryState;
    if(status.state==='FAILED') throw Error('Asset rejected '+status.errors?.map(e=>e.code));
    if(status.state==='COMPLETE'){
      // Only replace the previous screenshot if we have its exact bytes tracked in Git.
      for(const x of shots) if(old && x.attributes.sourceFileChecksum===old && x.id!==asset.id)
        await request('appScreenshots/'+x.id,'DELETE');
      const saved=await request(path);
      if(!saved.some(x=>x.id===asset.id)) throw Error('Missing completed screenshot');
      if(saved[0].id!==asset.id) await request('appScreenshotSets/'+set.id+'/relationships/appScreenshots','PATCH',
        [asset,...saved.filter(x=>x.id!==asset.id)].map(x=>({type:'appScreenshots',id:x.id})));
      stage(display,'complete',saved.length);
      return;
    }
    await delay(2500);
  }
  throw Error('Asset processing timeout');
}
const states=['IN_REVIEW','WAITING_FOR_REVIEW'];
const versions=platform=>request('apps/'+app+'/appStoreVersions?filter[platform]='+platform);
const reviews=async platform=>(await request('apps/'+app+'/reviewSubmissions?limit=50')).filter(x=>x.attributes.platform===platform&&!['COMPLETE','COMPLETING'].includes(x.attributes.state));
const items=id=>request('reviewSubmissions/'+id+'/items?include=appStoreVersion');
async function checkItem(review,id) {
  const item=one(await items(review.id),'submission items');
  if(item.relationships.appStoreVersion?.data?.id!==id) throw Error('Unexpected submission content');
}
async function preflight(platform) {
  const builds=await request('builds?filter[app]='+app+'&filter[preReleaseVersion.platform]='+platform+'&filter[preReleaseVersion.version]='+version+'&filter[version]='+number);
  const build=one(builds,'matching '+platform+' builds');
  if(build.attributes.expired || build.attributes.processingState!=='VALID') throw Error('Build unavailable '+platform);
  const v=one((await versions(platform)).filter(x=>['0.8.1',version].includes(x.attributes.versionString)),platform+' target');
  if(v.attributes.releaseType!=='AFTER_APPROVAL') throw Error('Release setting changed');
  const review=one(await request('appStoreVersions/'+v.id+'/appStoreVersionLocalizations').then(ls=>ls.filter(l=>l.attributes.locale==='en-US')),'English listing');
  const detail=await request('appStoreVersions/'+v.id+'/appStoreReviewDetail');
  if(!detail?.attributes?.contactEmail || detail.attributes.demoAccountRequired) throw Error('Check reviewer access');
  const assets=await Promise.all(specs[platform].map(artifact));
  const open=await reviews(platform);
  if(open.length>1) throw Error('Unexpected open submissions');
  if(open[0]&&states.includes(open[0].attributes.state)) await checkItem(open[0],v.id);
  stage(platform,'validated',version,number,v.attributes.versionString,v.attributes.appStoreState,open[0]?.attributes.state);
  return {platform,build,v,loc:review,detail,assets,active:open[0]};
}
async function replace({platform,build,v,loc,detail,assets,active}) {
  const path='appStoreVersions/'+v.id;
  const state=v.attributes.appStoreState;
  if (v.attributes.versionString==='0.8.1' && states.includes(state) && active && states.includes(active.attributes.state)) {
    await checkItem(active,v.id);
    await patch('reviewSubmissions',active.id,{canceled:true});
    stage(platform,'withdrew 0.8.1');
  } else if (v.attributes.versionString===version && states.includes(state)) {
    if((await request(path+'/build')).id!==build.id) throw Error('Different version in review');
    stage(platform,'already submitted',state);
    return;
  }
  for(let n=0;n<45;n++){
    const current=await request(path);
    if(['DEVELOPER_REJECTED','PREPARE_FOR_SUBMISSION','READY_FOR_REVIEW'].includes(current.attributes.appStoreState)
        && !(await reviews(platform)).some(r=>r.attributes.state==='CANCELING')) break;
    if(n===44) throw Error('State still '+current.attributes.appStoreState);
    await delay(4000);
  }
  if(v.attributes.versionString!==version){
    await request(path+'/relationships/build','PATCH',null);
    await patch('appStoreVersions',v.id,{versionString:version});
  }
  await request(path+'/relationships/build','PATCH',{type:'builds',id:build.id});
  if((await request(path+'/build')).id!==build.id) throw Error('Build selection failed');
  stage(platform,'selected 0.8.8 (77.1)');
  const disclosure='Playback requires the MovieStream desktop app on a Mac or Windows PC on the same local network. The desktop app includes a 14-day trial. A desktop license is required after the trial. MovieStream does not provide movies or streaming channels.';
  if(!/14.day trial/i.test(loc.attributes.description)){
    const description=loc.attributes.description.trim()+'\n\n'+disclosure;
    if(description.length>4000) throw Error('Listing length');
    await patch('appStoreVersionLocalizations',loc.id,{description});
  }
  if(!/14.day trial/i.test(detail.attributes.notes)){
    const notes=detail.attributes.notes.trim()+'\n\nDesktop version 0.8.4 and later includes a 14-day trial that starts on first sharing. No account or license key is needed during the trial. Use a fresh desktop environment if a prior trial has ended. Setup instructions are at https://getmoviestream.com/support.html and a silent sample video is available at https://getmoviestream.com/sample.mp4.';
    if(notes.length>4000) throw Error('Notes length');
    await patch('appStoreReviewDetails',detail.id,{notes});
  }
  for(const a of assets) await media(loc.id,a);
  const updated=await request(path);
  if(updated.attributes.versionString!==version || updated.attributes.releaseType!=='AFTER_APPROVAL' ||
    (await request(path+'/build')).id!==build.id) throw Error('Unexpected release configuration');
  const current=await reviews(platform);
  if(current.length>1 || current.some(x=>x.attributes.state!=='READY_FOR_REVIEW')) throw Error('Unexpected submission state');
  const draft=current[0]||await create('reviewSubmissions',{app:link('apps',app)},{platform});
  if(!(await items(draft.id)).length)
    await create('reviewSubmissionItems',{reviewSubmission:link('reviewSubmissions',draft.id),appStoreVersion:link('appStoreVersions',v.id)});
  await checkItem(draft,v.id);
  const sent=await patch('reviewSubmissions',draft.id,{submitted:true});
  stage(platform,'Submission',sent.attributes.state);
  for(let i=0;i<12;i++){
    const stored=await request(path);
    if(states.includes(stored.attributes.appStoreState)){
      stage(platform,'verified',stored.attributes.versionString,number,stored.attributes.appStoreState,stored.attributes.releaseType);
      return;
    }
    await delay(3000);
  }
  throw Error('Submission status pending');
}
try {
  const validated=await Promise.all(['IOS','TV_OS'].map(preflight));
  if(process.argv[2]==='submit-0.8.8-77.1'){
    const results=await Promise.allSettled(validated.map(replace));
    for(const [i,result] of results.entries()) if(result.status==='rejected'){
      stage(validated[i].platform,'stopped',result.reason.message);process.exitCode=1;
    }
  }
} catch(e){ stage('preflight stopped',e.message);process.exitCode=1; }
