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
  for (const page of ['index', 'purchase', 'recover', 'support', 'accessibility', 'privacy', 'terms']) {
    await writeFile(join(out, page + '.html'), document);
  }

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

test('publication checks support pages, browser icons and on-demand companion artwork', async t => {
  const out = await mkdtemp(join(tmpdir(), 'dockgrove-content-'));
  t.after(() => rm(out, {recursive: true, force: true}));
  await mkdir(join(out, '_next/static'), {recursive: true});
  await mkdir(join(out, 'assets/pets'), {recursive: true});
  const documents = new Map();
  for (const route of ['/', '/purchase', '/recover', '/support', '/accessibility', '/privacy', '/terms']) {
    const html = '<main>' + route + '</main><script src="/_next/static/main.js"></script>';
    documents.set(route, html);
    await writeFile(join(out, route === '/' ? 'index.html' : route.slice(1) + '.html'), html);
  }
  const artwork = ['/favicon.ico', '/apple-touch-icon.png', '/assets/pets/miso.webp', '/assets/companion-room.mp4'];
  for (const resource of ['/_next/static/main.js', ...artwork]) {
    documents.set(resource, resource);
    await writeFile(join(out, resource), resource);
  }
  const verifyWithStale = route => verifyDeployment('https://example.test', out, async url =>
    new Response(url.pathname === route ? '<main>Previous version</main>' : documents.get(url.pathname)));
  await verifyWithStale(null);
  for (const page of ['/support', '/accessibility', '/privacy', '/terms']) {
    await assert.rejects(verifyWithStale(page), /different page content/);
  }
  for (const item of artwork) await assert.rejects(verifyWithStale(item), /asset differs/);
});
