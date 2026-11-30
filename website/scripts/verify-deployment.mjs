// The CDN can inject its own scripts, so compare the exported Next assets, not raw HTML.
import {readFile, readdir} from 'node:fs/promises';
import {join, relative, sep} from 'node:path';
import {pathToFileURL} from 'node:url';

function pageAssets(html) {
  return [...new Set([...html.matchAll(/(?:src|href)="(\/_next\/static\/[^"]+\.(?:js|css))"/g)]
    .map(match => match[1]))].sort();
}

export async function verifyDeployment(origin, out, fetchPage = fetch) {
  const assets = new Set();
  for (const route of ['/', '/purchase', '/recover', '/support', '/accessibility', '/privacy', '/terms']) {
    const file = route === '/' ? 'index.html' : route.slice(1) + '.html';
    const exported = await readFile(join(out, file), 'utf8');
    const expected = pageAssets(exported);
    const response = await fetchPage(new URL(route, origin), {cache: 'no-store', signal: AbortSignal.timeout(15000)});
    if (!response.ok) throw new Error(`${route} returned HTTP ${response.status}`);
    const live = await response.text();
    const main = exported.match(/<main\b[\s\S]*?<\/main>/)?.[0];
    if (!main || !live.includes(main)) throw new Error(`${route} serves different page content`);
    const actual = pageAssets(live);
    if (!expected.length || JSON.stringify(actual) !== JSON.stringify(expected)) {
      throw new Error(`${route} references a different build`);
    }
    for (const asset of expected) assets.add(asset);
  }
  // On-demand artwork and the playroom movie do not appear in the first page's HTML.
  const entries = await readdir(out, {recursive: true, withFileTypes: true});
  for (const entry of entries) {
    if (!entry.isFile()) continue;
    const path = relative(out, join(entry.parentPath, entry.name)).split(sep).join('/');
    if (path.startsWith('assets/') || (!path.includes('/') && /\.(?:ico|png|svg|webp)$/i.test(path))) {
      assets.add('/' + path);
    }
  }
  // Missing assets can return a branded HTML fallback with status 200.
  for (const asset of assets) {
    const resource = await fetchPage(new URL(asset, origin), {signal: AbortSignal.timeout(15000)});
    if (!resource.ok || !(await readFile(join(out, asset))).equals(Buffer.from(await resource.arrayBuffer()))) {
      throw new Error(`Published asset differs from export: ${asset}`);
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await verifyDeployment(process.argv[2], process.argv[3]);
  console.log('Published pages, scripts, styles and product artwork match the website export.');
}
