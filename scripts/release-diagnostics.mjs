// Build-time diagnostics. Only dependency metadata, never credentials or application data.
import {readFileSync,existsSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
if(!existsSync('package-lock.json')||JSON.parse(readFileSync('package-lock.json','utf8')).packages?.['']?.dependencies?.['@supabase/supabase-js']!==JSON.parse(readFileSync('package.json','utf8')).dependencies['@supabase/supabase-js']){const r=spawnSync('npm',['install','--package-lock-only','--ignore-scripts','--no-audit','--no-fund'],{stdio:'inherit',timeout:60000});if(r.status!==0)throw Error('Lockfile generation failed')}
const lock=JSON.parse(readFileSync('package-lock.json','utf8'));
for(const v of Object.values(lock.packages??{})){if(v.resolved&&!/^https:\/\/registry\.npmjs\.org\/[A-Za-z0-9@%._+\/-]+$/.test(v.resolved))throw Error('Unexpected registry in lockfile');if(v.link)throw Error('Unexpected local link')}
const serialized=JSON.stringify(lock);const chunks=serialized.match(/.{1,1600}/gs)??[];console.log('LOCK_COUNT '+chunks.length);chunks.forEach((s,i)=>console.log('LOCK_PART '+i+' '+s));
const result=spawnSync('npm',['audit','--json'],{encoding:'utf8',timeout:60000,maxBuffer:4*1024*1024});
try{const a=JSON.parse(result.stdout??'');if(a.metadata?.vulnerabilities){console.log('AUDIT_SUMMARY '+JSON.stringify(a.metadata.vulnerabilities));console.log('AUDIT_FINDINGS '+JSON.stringify(Object.entries(a.vulnerabilities??{}).map(([name,v])=>({name,severity:v.severity,range:v.range,fixAvailable:v.fixAvailable,via:v.via?.map(x=>typeof x==='string'?x:{title:x.title,url:x.url,range:x.range})}))))}else console.log('AUDIT_UNAVAILABLE '+(result.status??'timeout'))}catch{console.log('AUDIT_UNAVAILABLE '+(result.status??'timeout'))}
