import assert from 'node:assert/strict';
import {mkdtemp, mkdir, rm, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {verifyDeployment} from '../scripts/verify-deployment.mjs';

test('deployment verification distinguishes stale pages and missing assets from CDN additions', async t => {
  const out = await mkdtemp(join(tmpdir(), 'dockgrove-verify-'));
  t.after(() => rm(out, {recursive: true, force: true}));
  const asset = '/_next/static/main.js';
  const document = '<main>DockGrove</main><script src="' + asset + '"></script>';
  await mkdir(join(out, '_next/static'), {recursive: true});
  await writeFile(join(out, asset), 'export {}');
  for (const page of ['index', 'purchase', 'recover']) await writeFile(join(out, page + '.html'), document);

  let liveHtml = document + '<script src="/cdn-cgi/example.js"></script>';
  let liveAsset = 'export {}';
  const read = async url => new Response(url.pathname === asset ? liveAsset : liveHtml);
  const verify = () => verifyDeployment('https://example.test', out, read);
  await verify();
  liveHtml = document.replace('DockGrove', 'Old page');
  await assert.rejects(verify(), /different page content/);
  liveHtml = document.replace('main.js', 'old.js');
  await assert.rejects(verify(), /different build/);
  liveHtml = document;
  liveAsset = '<html>Not found</html>';
  await assert.rejects(verify(), /asset differs/);
});
