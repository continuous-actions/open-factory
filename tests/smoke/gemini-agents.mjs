import { readdirSync } from 'node:fs';
import { join } from 'node:path';
const bundle = process.argv[2], dir = process.argv[3];
const chunk = readdirSync(bundle).filter(f => f.endsWith('.js') && f.startsWith('chunk-'));
let load;
for (const c of chunk) { const m = await import(join(bundle, c)); if (m.loadAgentsFromDirectory) { load = m.loadAgentsFromDirectory; break; } }
if (!load) { console.error('loadAgentsFromDirectory not found'); process.exit(2); }
const r = await load(dir);
console.log(JSON.stringify({ agents: r.agents.map(a => a.name), errors: r.errors.map(e => String(e.message ?? e)) }));
process.exit(r.errors.length || !r.agents.length ? 1 : 0);
