// Run explicitly with npm run audit:dependencies. No environment values or personal data are logged.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const pkg=JSON.parse(readFileSync('package.json','utf8')),lock=JSON.parse(readFileSync('package-lock.json','utf8'));
assert.equal(lock.lockfileVersion,3);assert.equal(lock.version,pkg.version);
for(const [name,version] of Object.entries({...pkg.dependencies,...pkg.devDependencies})){assert.equal(lock.packages['node_modules/'+name]?.version,version)}
for(const p of Object.values(lock.packages)){assert.ok(!p.link);if(p.resolved)assert.ok(p.resolved.startsWith('https://registry.npmjs.org/'))}
console.log('Lockfile and exact package pins verified.');
