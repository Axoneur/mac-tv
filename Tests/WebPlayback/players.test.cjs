const assert = require('node:assert/strict');
const { html } = require('./page.cjs');

assert.match(html, /id="open-website"/);
assert.doesNotMatch(html, /page-player|website-player|browser\/preference/);
console.log('website player choices removed; website opener remains');
