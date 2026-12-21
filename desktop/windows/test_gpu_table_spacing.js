const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const css = fs.readFileSync(path.join(__dirname, 'style.css'), 'utf8');

function rule(selector) {
 const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
 const match = new RegExp(`(?:^|\\})\\s*${escaped}\\s*\\{([^}]*)\\}`).exec(css);
 assert.ok(match, `missing CSS rule: ${selector}`);
 return match[1];
}

test('overview GPU table uses generous gaps, right-aligned numbers, and a wide scrollable grid', () => {
 const gtable = rule('.gtable');
 assert.match(gtable, /gap\s*:\s*12px 24px/);
 assert.match(gtable, /overflow-x\s*:\s*auto/);
 assert.match(gtable, /white-space\s*:\s*nowrap/);
 assert.match(gtable, /grid-template-columns\s*:\s*minmax\(max-content,1\.8fr\) repeat\(7,minmax\(max-content,1fr\)\)/);
 assert.match(rule('.gtable>span'), /padding\s*:\s*3px 0/);
 assert.match(rule('.gtable .n'), /text-align\s*:\s*right/);
});

test('vitals GPU table is wide with padded rows and horizontal scroll on narrow screens', () => {
 const scroll = rule('.vital-devices .scroll');
 assert.match(scroll, /overflow-x\s*:\s*auto/);
 assert.match(scroll, /white-space\s*:\s*nowrap/);
 const table = rule('.vital-devices table');
 assert.match(table, /width\s*:\s*100%/);
 assert.match(table, /min-width\s*:\s*800px/);
 const cells = rule('.vital-devices th,.vital-devices td');
 assert.match(cells, /padding\s*:\s*12px 14px/);
 assert.match(cells, /text-align\s*:\s*right/);
 assert.match(cells, /white-space\s*:\s*nowrap/);
});
