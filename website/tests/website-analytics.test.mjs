import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import assert from 'node:assert/strict';
import test from 'node:test';

const script = readFileSync(new URL('../public/website-analytics.js', import.meta.url), 'utf8');
const origin = 'https://threadboard-mac.vercel.app';
function load({ preference, path = '/', host = origin, gpc = false, referrer } = {}) {
  const appended = [];
  const win = {};
  const prefs = new Map();
  if (preference) prefs.set('threadboard-website-analytics', preference);
  runInNewContext(script, {
    URL, location: { origin: host, pathname: path },
    navigator: { globalPrivacyControl: gpc }, window: win,
    localStorage: { getItem: (key) => prefs.get(key) },
    document: {
      referrer,
      querySelector: (selector) => selector.includes('canonical') ? { href: origin } : null,
      createElement: () => ({}),
      head: { append: (value) => appended.push(value) },
    },
  });
  return { appended, win, prefs };
}
test('defaults off and respects denial, privacy signals and host/path boundaries', () => {
  for (const options of [{}, { preference: 'deny' },
    { preference: 'allow', host: 'https://preview.example' },
    { preference: 'allow', path: '/404' }, { preference: 'allow', referrer: origin + '/?private=1' }, { preference: 'allow', gpc: true }]) {
    assert.equal(load(options).appended.length, 0);
  }
});
test('opt-in tracks canonical public paths without query or fragment; denies other events and rechecks consent', () => {
  const { appended, win, prefs } = load({ preference: 'allow', path: '/guide' });
  assert.equal(appended[0].src, '/_vercel/insights/script.js');
  const handle = win.vaq[0][1];
  assert.equal(handle({ type: 'pageview', url: origin + '/guide?secret=1#demo' }).url, origin + '/guide');
  assert.equal(handle({ type: 'event', url: origin }), null);
  prefs.set('threadboard-website-analytics', 'deny');
  assert.equal(handle({ type: 'pageview', url: origin }), null);
});
