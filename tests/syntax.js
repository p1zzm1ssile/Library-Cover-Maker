// Checks the page's own scripts and the encoder helper parse, without running them.
const fs = require('fs'), path = require('path'), web = path.join(__dirname, '..', 'web');
const html = fs.readFileSync(path.join(web, 'index.html'), 'utf8');
const inline = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
let bad = 0;
const check = (name, code) => { try { new Function(code); console.log('ok  ', name); } catch (e) { bad++; console.log('FAIL', name, e.message); } };
inline.forEach((code, i) => check(`index.html script ${i + 1}`, code));
for (const f of ['encode-worker.js', 'gifenc.js']) check(f, fs.readFileSync(path.join(web, f), 'utf8'));
// Every element the script looks up by id has to be on the page.
const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map(m => m[1]));
const used = new Set(inline.flatMap(c => [...c.matchAll(/\$\('([A-Za-z][\w-]*)'\)/g)].map(m => m[1])));
for (const id of used) if (!ids.has(id)) { bad++; console.log('FAIL missing element #' + id); }
process.exit(bad ? 1 : 0);
