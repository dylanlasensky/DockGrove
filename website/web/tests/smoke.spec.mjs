// Browser smoke test of the static export in website/web/out. Run with `npm run test:smoke`
// after `npm run build`. The name is deliberately not *.test.mjs: `npm test` needs no browser.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import {after,before,test} from 'node:test';
import {fileURLToPath} from 'node:url';
import {createRequire} from 'node:module';
import {chromium, webkit} from 'playwright';

const out=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..','out');
const routes=['/','/privacy','/terms','/purchase','/recover'];
const types={'.html':'text/html; charset=utf-8','.js':'text/javascript','.css':'text/css','.json':'application/json','.txt':'text/plain; charset=utf-8','.png':'image/png','.jpg':'image/jpeg','.mp4':'video/mp4','.webp':'image/webp','.avif':'image/avif','.svg':'image/svg+xml','.ico':'image/x-icon','.woff2':'font/woff2','.xml':'application/xml'};

assert(fs.existsSync(out),`Missing static export at ${out}; run \`npm run build\` in website/web first`);

/** The `/*` block of out/_headers, so a page that breaks the production CSP fails here too. */
function siteHeaders(){
 const lines=fs.readFileSync(path.join(out,'_headers'),'utf8').split('\n');
 const block=lines.slice(lines.indexOf('/*')+1);
 const end=block.findIndex(line=>!line.startsWith(' '));
 return Object.fromEntries(block.slice(0,end).map(line=>line.trim().split(/:\s*(.*)/s).slice(0,2)));
}

/** Clean URLs as in production: exact file, then `x.html`, then `x/index.html`. */
function resolveFile(pathname){
 const clean=decodeURIComponent(pathname).replace(/^\/+|\/+$/g,'');
 const candidates=clean?[clean,`${clean}.html`,`${clean}/index.html`]:['index.html'];
 return candidates.map(c=>path.join(out,c)).find(f=>f.startsWith(out+path.sep)&&fs.statSync(f,{throwIfNoEntry:false})?.isFile());
}

const headers=siteHeaders();
const server=http.createServer((req,res)=>{
 const pathname=new URL(req.url,'http://localhost').pathname;
 // API-enabled builds need a local product endpoint too. Serve the same disabled fixture;
 // this test server never connects to commerce services or enables checkout.
 const file=resolveFile(req.method==='GET'&&pathname==='/api/product'?'/product.json':pathname);
 const served=file??path.join(out,'404.html');
 // Safari requests byte ranges when starting a video, as it does on Cloudflare.
 if(file?.endsWith('.mp4')){
   const size=fs.statSync(file).size;
   const range=/^bytes=(\d+)-(\d*)$/.exec(req.headers.range??'');
   if(range){
     const start=Number(range[1]),end=range[2]?Math.min(Number(range[2]),size-1):size-1;
     if(start>end){res.writeHead(416,{'Content-Range':`bytes */${size}`});res.end();return;}
     res.writeHead(206,{...headers,'Content-Type':'video/mp4','Accept-Ranges':'bytes','Content-Range':`bytes ${start}-${end}/${size}`,'Content-Length':end-start+1});
     fs.createReadStream(file,{start,end}).pipe(res);
     return;
   }
 }
 res.writeHead(file?200:404,{...headers,'Content-Type':types[path.extname(served)]??'application/octet-stream'});
 fs.createReadStream(served).pipe(res);
});

/**
 * Runs in the page: every visible text run must fit the viewport and any box that clips it.
 * aria-hidden subtrees are skipped: the feature cards crop a decorative dock on purpose.
 */
function findTextOverflow(){
 const width=document.documentElement.clientWidth;
 const found=[];
 if(document.documentElement.scrollWidth>width)found.push(`page is ${document.documentElement.scrollWidth}px wide at ${width}px`);
 const walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
 for(let node=walker.nextNode();node;node=walker.nextNode()){
  const text=node.textContent.trim();
  const element=node.parentElement;
  if(!text||['SCRIPT','STYLE'].includes(element.tagName)||element.closest('[aria-hidden="true"]')||!element.checkVisibility({visibilityProperty:true}))continue;
  let left=0,right=width,exempt=false;
  for(let box=element;box&&!exempt;box=box.parentElement){
   const overflow=getComputedStyle(box).overflowX;
   if(overflow==='auto'||overflow==='scroll')exempt=true; // A scroller shows the rest on demand.
   if(overflow==='hidden'||overflow==='clip'){
    const rect=box.getBoundingClientRect();
    if(rect.width<=1)exempt=true; // Screen-reader-only text.
    left=Math.max(left,rect.left);
    right=Math.min(right,rect.right);
   }
  }
  if(exempt)continue;
  const range=document.createRange();
  range.selectNodeContents(node);
  for(const rect of range.getClientRects()){
   if(rect.width>0&&(rect.left<left-1||rect.right>right+1)){
    found.push(`<${element.tagName.toLowerCase()}> "${text.slice(0,50)}" spans ${Math.round(rect.left)}-${Math.round(rect.right)}, allowed ${Math.round(left)}-${Math.round(right)}`);
    break;
   }
  }
 }
 return found;
}

/** Runs in the page: scrolls to the bottom in screens so lazy images and reveals load. */
async function scrollThrough(){
 for(let y=0;y<document.documentElement.scrollHeight;y+=innerHeight){
  scrollTo(0,y);
  await new Promise(resolve=>setTimeout(resolve,30));
 }
 scrollTo(0,0);
}

let browser,origin;

test('every public page has a working keyboard bypass and passes automated accessibility checks', async () => {
  const audit = createRequire(import.meta.url).resolve('axe-core/axe.min.js');
  const pages = ['/', '/support', '/accessibility', '/privacy', '/terms', '/purchase', '/recover', '/not-a-real-page'];
  for (const [colorScheme, width] of [['light', 390], ['dark', 1280]]) {
    const context = await browser.newContext({viewport: {width, height: 844}, colorScheme, reducedMotion: 'reduce'});
    try {
      const page = await context.newPage();
      for (const route of pages) {
        await page.goto(origin + route);
        await page.keyboard.press(process.platform === 'darwin' ? 'Alt+Tab' : 'Tab');
        assert.equal(await page.evaluate(() => document.activeElement.textContent.trim()), 'Skip to content', route);
        const linkVisible = await page.getByRole('link', {name: 'Skip to content', exact: true}).evaluate(link => {
          const box = link.getBoundingClientRect();
          return link.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2));
        });
        assert.ok(linkVisible, route + ' should show the focused skip link');
        await page.keyboard.press('Enter');
        assert.ok(await page.locator('main').evaluate(el => el === document.activeElement), route + ' should move focus into the document');
        await page.addScriptTag({path: audit});
        const violations = await page.evaluate(async () => {
          const result = await window.axe.run(document, {
            runOnly: {type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa']},
          });
          return result.violations.map(rule => ({rule: rule.id, selectors: rule.nodes.map(node => node.target)}));
        });
        assert.deepEqual(violations, [], colorScheme + ' ' + route);
      }
    } finally {
      await context.close();
    }
  }
});

test('browser toolbar color follows each page and the current appearance', async () => {
  const context = await browser.newContext({viewport: {width: 390, height: 844}});
  try {
    const page = await context.newPage();
    for (const route of ['/support', '/recover', '/']) {
      await page.goto(origin + route);
      for (const colorScheme of ['light', 'dark']) {
        await page.emulateMedia({colorScheme});
        const colors = await page.evaluate(home => {
          const active = [...document.querySelectorAll('meta[name="theme-color"]')]
            .filter(meta => !meta.media || matchMedia(meta.media).matches);
          const probe = document.createElement('span');
          probe.style.color = active[0]?.content;
          document.body.appendChild(probe);
          const requested = getComputedStyle(probe).color;
          probe.remove();
          const surface = home ? document.querySelector('.home-theme') : document.body;
          return {count: active.length, requested, surface: getComputedStyle(surface).backgroundColor};
        }, route === '/');
        assert.equal(colors.count, 1, route + ' should specify one matching toolbar color');
        assert.equal(colors.requested, colors.surface, route + ' ' + colorScheme);
      }
    }
  } finally { await context.close(); }
});

before(async()=>{
 await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
 origin=`http://127.0.0.1:${server.address().port}`;
 browser=process.env.DOCKGROVE_SMOKE_BROWSER === 'chrome' ? await chromium.launch({channel:'chrome'}) : await webkit.launch();
});

after(async()=>{
 await browser?.close();
 server.closeAllConnections();
 await new Promise(resolve=>server.close(resolve));
});

test('the release guide takes keyboard visitors from availability to first setup', async () => {
  for (const width of [320, 1280]) {
    const context = await browser.newContext({viewport: {width, height: 800}, reducedMotion: 'reduce'});
    try {
      const page = await context.newPage();
      await page.goto(origin + '/#download');
      const guide = page.getByRole('link', {name: 'Availability and setup guide'});
      await guide.focus();
      await page.keyboard.press('Enter');
      await page.waitForURL('**/support#release-and-setup');
      await page.waitForFunction(() => document.activeElement?.id === 'release-and-setup');
      const setup = page.locator('#release-and-setup ~ ol').first();
      assert.match(await setup.innerText(), /Quit DockGrove/);
      assert.match(await setup.innerText(), /Move DockGrove\.app into Applications or that folder, then open it from its new location/);
      const alertNote = setup.locator('xpath=following-sibling::*[1]');
      assert.match(await alertNote.innerText(), /Development review builds are unnotarized\. If macOS says it cannot verify DockGrove, close the alert and ask the person who sent the ZIP for a notarized copy\./);
      assert.equal(await alertNote.getByRole('link', {name: 'About Mac app security alerts'}).getAttribute('href'), 'https://support.apple.com/en-us/102445');
      const runningCopy = page.getByText('To check which copy opened', {exact: false});
      assert.match(await runningCopy.innerText(), /menu bar icon and open Help\. Choose About DockGrove to see its version or Show Running Copy in Finder to locate the app you opened\./);
      assert.match(await runningCopy.innerText(), /If About shows a Review revision, include it when reporting a problem\./);
      const access = page.getByText('The Development review build opens', {exact: false});
      assert.match(await access.innerText(), /needs no license key/);
      assert.match(await access.innerText(), /Activate DockGrove.*In Access, paste the key into License key and choose Activate\./s);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      const firstSetup = page.getByRole('link', {name: 'Set up your Dock', exact: true});
      await firstSetup.focus();
      await page.keyboard.press('Enter');
      await page.waitForFunction(() => document.activeElement?.id === 'getting-started');
      await page.getByText(/Calendar offer Set up… for connections, and Voice memo asks for microphone access the first time you choose Record new memo/).waitFor();
    } finally {
      await context.close();
    }
  }
});

test('local product API fixture matches the static policy and keeps checkout disabled',async()=>{
 const response=await fetch(origin+'/api/product');
 assert.equal(response.status,200);
 const product=await response.json();
 assert.deepEqual(product,JSON.parse(fs.readFileSync(path.join(out,'product.json'),'utf8')));
 assert.equal(product.available,false);
});

for(const route of routes){
 test(`${route}: clean console and network, no overflow at 390px`,async()=>{
  const context=await browser.newContext({viewport:{width:390,height:844},reducedMotion:'reduce'});
  const report={consoleErrors:[],failedRequests:[],crossOrigin:[],overflow:[]};
  const sameOrigin=url=>new URL(url).origin===origin;
  await context.route(url=>/^https?:$/.test(url.protocol)&&url.origin!==origin,request=>request.abort()); // Never leave the machine.
  const page=await context.newPage();
  page.on('console',message=>{if(message.type()==='error')report.consoleErrors.push(`${message.text()} (${message.location().url})`);});
  page.on('pageerror',error=>report.consoleErrors.push(`Uncaught ${error.message}`));
  page.on('request',request=>{if(/^https?:/.test(request.url())&&!sameOrigin(request.url()))report.crossOrigin.push(request.url());});
  page.on('requestfailed',request=>{if(sameOrigin(request.url()))report.failedRequests.push(`${request.url()}: ${request.failure()?.errorText}`);});
  page.on('response',response=>{if(sameOrigin(response.url())&&response.status()>=400)report.failedRequests.push(`${response.url()}: ${response.status()}`);});

  const response=await page.goto(origin+route,{waitUntil:'load'});
  assert.equal(response.status(),200,`${route} status`);
  await page.evaluate(scrollThrough);
  await page.waitForLoadState('networkidle');
  await page.evaluate(()=>document.fonts.ready.then(()=>undefined));
  report.overflow=await page.evaluate(findTextOverflow);
  await context.close();

  const local=value=>value.replaceAll(origin,'');
  assert.deepEqual({...report,consoleErrors:report.consoleErrors.map(local),failedRequests:report.failedRequests.map(local)},{consoleErrors:[],failedRequests:[],crossOrigin:[],overflow:[]});
 });
}

/** Opens the home page with reveals settled; `run` gets the page, and the context always closes. */
async function withHome(viewport,run){
 const context=await browser.newContext({viewport,reducedMotion:'reduce'});
 try{
  const page=await context.newPage();
  await page.goto(origin,{waitUntil:'load'});
  await run(page);
 }finally{await context.close();}
}

/** Runs in the page: where the preview Dock sits in its stage, plus the fit of its tiles. */
function measureDock(){
 const dock=document.querySelector('#dock-size [class*="sizeDock"]');
 const stage=dock.parentElement.getBoundingClientRect();
 const box=dock.getBoundingClientRect();
 const tiles=[...dock.querySelectorAll('i')].map(tile=>tile.getBoundingClientRect());
 return {share:box.width/stage.width*100,clear:box.top-stage.bottom,tiles:tiles.length,inside:tiles.every(tile=>tile.left>=box.left&&tile.right<=box.right)};
}

test('mobile menu: Escape closes it wherever focus is and returns focus to the button',async()=>{
 await withHome({width:390,height:844},async page=>{
  const menu=page.getByRole('button',{name:'Toggle navigation'});
  const target=await menu.boundingBox();
  assert.ok(target.width>=44&&target.height>=44,'navigation button has a 44px touch target');
  const onButton=()=>page.evaluate(()=>document.activeElement?.getAttribute('aria-label'));
  await menu.click();
  await page.evaluate(()=>document.activeElement?.blur()); // Safari leaves a clicked button unfocused.
  assert.equal(await menu.getAttribute('aria-expanded'),'true');
  const navLinks=page.locator('#main-navigation-links a');
  assert.equal(await navLinks.count(),4);
  assert(await navLinks.evaluateAll(links=>links.every(link=>link.getBoundingClientRect().height>=44)), 'all navigation links have full-size touch targets');
  await page.keyboard.press('Escape');
  assert.equal(await menu.getAttribute('aria-expanded'),'false');
  assert.equal(await onButton(),'Toggle navigation');

  await page.keyboard.press('Enter');
  // Safari on macOS uses Option-Tab to include links with its default keyboard preference.
  await page.keyboard.press(process.platform==='darwin'?'Alt+Tab':'Tab');
  assert.equal(await page.evaluate(()=>document.activeElement.getAttribute('href')),'#features','keyboard navigation enters the expanded menu');
  await page.keyboard.press('Escape');
  assert.equal(await menu.getAttribute('aria-expanded'),'false');
  assert.equal(await onButton(),'Toggle navigation');

  await page.getByRole('searchbox',{name:'Search applications'}).focus(); // Closed: Escape is not ours.
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(()=>document.activeElement.getAttribute('aria-label')),'Search applications');
 });
});

test('the navigation follows the section in view when scrolling back, jumping or rotating', async () => {
 await withHome({width:1440,height:800}, async page => {
  async function checkSection(id, current) {
   await page.locator('#' + id).evaluate(section => section.scrollIntoView({block:'center', behavior:'instant'}));
   await page.waitForFunction(expected => {
    const links = document.querySelectorAll('nav[aria-label="Main navigation"] a[aria-current="location"]');
    return expected ? links.length > 0 && [...links].every(link => link.hash === expected) : links.length === 0;
   }, current, {timeout: 4000});
  }
  await checkSection('widgets', '#widgets');
  await checkSection('top', '');
  await checkSection('companions', '#companions');
  await checkSection('launcher', '');
  await page.setViewportSize({width:390,height:844});
  await checkSection('features', '#features');
  await checkSection('download', '#download');
  await page.setViewportSize({width:844,height:390});
  await checkSection('questions', '');
  await checkSection('features', '#features');
  await checkSection('top', '');
 });
});

test('Dock size: the slider turns Fit off, as in the app',async()=>{
 await withHome({width:1280,height:844},async page=>{
  const section=page.locator('#dock-size');
  const fit=section.getByRole('switch',{name:'Fit length to content'});
  const slider=section.getByRole('slider',{name:'Dock length'});
  const status=section.getByRole('status');
  assert.deepEqual([await slider.getAttribute('min'),await slider.getAttribute('max')],['35','100']);
  assert.equal(await section.getByText('Moving the Dock length slider turns this off.').count(),0);

  await fit.focus();
  await page.keyboard.press('Space');
  assert.equal(await fit.getAttribute('aria-checked'),'true');
  assert.equal(await section.getByText('Moving the Dock length slider turns this off.').count(),1);
  assert.equal(await status.textContent(),'Fit length to content is on.');

  await slider.focus();
  await page.keyboard.press('ArrowLeft');
  assert.equal(await slider.inputValue(),'84');
  assert.equal(await fit.getAttribute('aria-checked'),'false');
  assert.equal(await section.getByText('84%').count(),1);
  assert.equal(await status.textContent(),'Fit length to content is off.');
  assert.equal(await section.getByText('Moving the Dock length slider turns this off.').count(),0);
 });
});

test('Dock size: presets match Studio and leave Fit off',async()=>{
 await withHome({width:390,height:844},async page=>{
  const section=page.locator('#dock-size');
  const fit=section.getByRole('switch',{name:'Fit length to content'});
  const slider=section.getByRole('slider',{name:'Dock length'});
  for(const [name,length] of [['Compact',65],['Balanced',85],['Spacious',100]]){
   await fit.click();
   const preset=section.getByRole('button',{name});
   await preset.click();
   assert.equal(await slider.inputValue(),String(length),name);
   assert.equal(await preset.getAttribute('aria-pressed'),'true',name);
   assert.equal(await fit.getAttribute('aria-checked'),'false',name);
   assert.ok(Math.abs((await page.evaluate(measureDock)).share-length)<0.5,name);
  }
 });
});

test('Dock size: hiding takes the Dock out of the stage and is keyboard operable',async()=>{
 await withHome({width:390,height:844},async page=>{
  const section=page.locator('#dock-size');
  await section.getByRole('button',{name:'Spacious'}).focus(); // The tallest Dock has the furthest to go.
  await page.keyboard.press('Enter');
  // Safari's Tab skips buttons and sliders by default; Option-Tab reaches every control.
  await page.keyboard.press('Alt+Tab');
  assert.equal(await page.evaluate(()=>document.activeElement.id),'dock-length');
  await page.keyboard.press('Alt+Tab');
  assert.equal(await page.evaluate(()=>document.activeElement.getAttribute('role')),'switch');
  await page.keyboard.press('Alt+Tab');
  assert.match(await page.evaluate(()=>document.activeElement.textContent),/^Turn Hiding On/);
  await page.keyboard.press('Enter');
  assert.ok((await page.evaluate(measureDock)).clear>=0,'the hidden Dock is below the stage');
  assert.equal(await section.getByRole('status').textContent(),'Hiding is on. The Dock is out of sight.');
  await section.getByRole('button',{name:/Turn Hiding Off/}).click();
  assert.ok((await page.evaluate(measureDock)).clear<0,'the Dock is back');
 });
});

for(const width of [320,390,768,1280]){
 test(`Dock size at ${width}px: 44px targets, tiles stay inside the Dock, no overflow`,async()=>{
  await withHome({width,height:844},async page=>{
   await page.evaluate(scrollThrough);
   const section=page.locator('#dock-size');
   const small=await section.evaluate(root=>[...root.querySelectorAll('button,input')].map(el=>[el.textContent||el.id,el.getBoundingClientRect().height]).filter(([,height])=>height<44));
   assert.deepEqual(small,[]);
   const slider=section.getByRole('slider',{name:'Dock length'});
   for(const value of ['35','100']){
    await slider.fill(value);
    const dock=await page.evaluate(measureDock);
    assert.ok(dock.inside,`${dock.tiles} tiles at ${value}%`);
   }
   assert.deepEqual(await page.evaluate(findTextOverflow),[]);
  });
 });
}

for(const width of [320,390]){
 test(`Launcher at ${width}px: 44px controls and a menu that clears its choices`,async()=>{
  await withHome({width,height:844},async page=>{
   const launcher=page.locator('#launcher');
   const small=await launcher.evaluate(root=>[...root.querySelectorAll('button,input')].map(el=>[el.textContent||el.getAttribute('aria-label'),el.getBoundingClientRect().height]).filter(([,height])=>height<44));
   assert.deepEqual(small,[]);
   for(const name of ['App','Option key','Dock']){
    await launcher.getByRole('button',{name,exact:true}).click();
    const clear=await launcher.evaluate(root=>{
     const stage=root.querySelector('[class*="menuStage"]');
     const edge=rect=>rect.getBoundingClientRect();
     const menu=stage.querySelector(':scope > [class*="menu"][aria-hidden]');
     const anchor=stage.querySelector('img,[class*="miniDock"]');
     const choices=stage.querySelector('[role="group"]');
     return edge(menu).bottom<=edge(anchor).top&&edge(anchor).bottom<=edge(choices).top&&edge(choices).right<=edge(stage).right;
    });
    assert.ok(clear,name);
   }
  });
 });
}
/** The notch section at `viewport`, scrolled into view, with its state read from the Closed button. */
async function openNotchSection(viewport,options={}){
 const context=await browser.newContext({viewport,reducedMotion:'reduce',...options});
 await context.route(url=>/^https?:$/.test(url.protocol)&&url.origin!==origin,request=>request.abort());
 const page=await context.newPage();
 await page.goto(origin+'/',{waitUntil:'load'});
 const button=name=>page.locator('#notch').getByRole('button',{name,exact:true});
 await button('Home').scrollIntoViewIfNeeded();
 await page.locator('#notch-desktop-preview').scrollIntoViewIfNeeded();
 const shelf=page.locator('#notch [class*="shelfHeader"]');
 const shelfOpen=()=>shelf.count().then(Boolean);
 const until=expected=>shelf.waitFor({state:expected?'attached':'detached',timeout:3000});
 const box=await page.locator('#notch [class*="cameraHousing"]').boundingBox();
 const point={x:box.x+box.width/2,y:box.y+box.height/2};
 const desktop=await page.locator('#notch-desktop-preview').boundingBox();
 const away={x:desktop.x+desktop.width/2,y:desktop.y+desktop.height*0.75};
 return {context,page,button,shelfOpen,until,point,away};
}

test('notch preview: hover opens and closes, a click keeps it open',async()=>{
 const {context,page,button,shelfOpen,until,point,away}=await openNotchSection({width:1280,height:800});
 const {mouse}=page;

 // A shelf opened by a button ignores the pointer leaving.
 assert.equal(await shelfOpen(),true,'starts open on Home');
 const miniature = page.locator('#notch-desktop-preview');
 assert.equal(await miniature.locator('button,input,[tabindex]').count(),0,'the illustration adds no duplicate controls');
 await miniature.locator('label', {hasText:'Files'}).click();
 assert.equal(await button('Files').getAttribute('aria-pressed'),'true');
 await miniature.locator('label', {hasText:'Home'}).click();
 assert.equal(await button('Home').getAttribute('aria-pressed'),'true');
 await mouse.move(point.x,point.y);
 await mouse.move(away.x,away.y);
 await page.waitForTimeout(900);
 assert.equal(await shelfOpen(),true,'button-opened shelf stays open');

 // Hover opens after a pause and closes after the grace period; the shelf itself counts as inside.
 await button('Closed').click();
 assert.equal(await shelfOpen(),false);
 await mouse.move(point.x,point.y);
 await until(true);
 await mouse.move(point.x,point.y+(await page.locator('#notch [class*="shelfHeader"]').boundingBox()).height);
 await page.waitForTimeout(900);
 assert.equal(await shelfOpen(),true,'pointer inside the shelf keeps it open');
 await mouse.move(away.x,away.y);
 await until(false);

 // Esc closes a hover-opened shelf, and hover cannot reopen it until the pointer leaves and returns.
 await mouse.move(point.x,point.y);
 await until(true);
 await page.keyboard.press('Escape');
 await until(false);
 await page.waitForTimeout(400);
 assert.equal(await shelfOpen(),false,'no reopen while the pointer rests on the notch');
 await mouse.move(away.x,away.y);

 // As in the app, clicking the housing of an open shelf closes it, even one hover opened.
 await mouse.move(point.x,point.y);
 await until(true);
 await mouse.click(point.x,point.y);
 assert.equal(await shelfOpen(),false,'click closes a hover-opened shelf');

 // Clicking the resting notch keeps it open past the grace period, until something closes it.
 await mouse.click(point.x,point.y);
 assert.equal(await shelfOpen(),true,'click opens');
 await mouse.move(away.x,away.y);
 await page.waitForTimeout(900);
 assert.equal(await shelfOpen(),true,'clicked-open shelf stays open');
 await mouse.click(away.x,away.y);
 assert.equal(await shelfOpen(),false,'click outside closes');

 await mouse.click(point.x,point.y);
 await mouse.move(away.x,away.y);
 await page.keyboard.press('Escape');
 await until(false);
 await context.close();
});

test('Escape cancels the notch hover delay and the first visible shelf', async () => {
 const {context, page, button, shelfOpen, until, point, away} = await openNotchSection({width:1280, height:800});
 try {
  await button('Closed').click();
  await until(false);
  await page.mouse.move(point.x, point.y);
  await page.keyboard.press('Escape');
  await page.waitForTimeout(400); // The 180ms hover timer would have opened the shelf.
  assert.equal(await shelfOpen(), false, 'Escape cancels the pending hover while the pointer stays put');

  await page.mouse.move(away.x, away.y);
  // Deliver Escape on the first DOM turn with an open shelf. Waiting for a locator
  // here can let React install a late listener and mask a missed first keypress.
  await page.evaluate(() => {
   const desktop = document.getElementById('notch-desktop-preview');
   const observer = new MutationObserver(() => {
    if (!desktop.querySelector('[class*="shelfHeader"]')) return;
    observer.disconnect();
    document.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape', bubbles:true, cancelable:true}));
    desktop.dataset.testEscapeDelivered = 'true';
   });
   observer.observe(desktop, {childList:true, subtree:true});
  });
  await page.mouse.move(point.x, point.y);
  await page.waitForFunction(() => document.getElementById('notch-desktop-preview').dataset.testEscapeDelivered === 'true');
  await until(false);
  await page.waitForTimeout(400);
  assert.equal(await shelfOpen(), false, 'closing on the first visible turn stays closed');
  await page.mouse.move(away.x, away.y);
  await page.mouse.move(point.x, point.y);
  await until(true);
 } finally {
  await context.close();
 }
});

test('notch preview: the buttons work by keyboard and touch, without hover',async()=>{
 const keyboard=await openNotchSection({width:1280,height:800});
 await keyboard.button('Files').focus();
 await keyboard.page.keyboard.press('Enter');
 const zones=keyboard.page.locator('#notch [class*="dropZone"]');
 assert.deepEqual(await zones.locator('b').allTextContents(),['File tray','AirDrop']);
 const [tray,airDrop]=await zones.evaluateAll(all=>all.map(zone=>zone.getBoundingClientRect().width));
 const scale=await keyboard.page.locator('#notch [class*="shelfHeader"]').evaluate(header=>header.getBoundingClientRect().width/760);
 assert(Math.abs(tray-359*scale)<1&&Math.abs(airDrop-359*scale)<1,`half-width drop zones at ${scale}`);
 assert.match(await keyboard.page.locator('#notch-desktop-preview').getAttribute('aria-label'),/^Notch shelf preview: open on Files.*Sample data\.$/);
 await keyboard.button('Closed').focus();
 await keyboard.page.keyboard.press('Space');
 assert.equal(await keyboard.shelfOpen(),false);
 assert.match(await keyboard.page.locator('#notch-desktop-preview').getAttribute('aria-label'),/^Notch shelf preview: closed.*Sample data\.$/);
 await keyboard.context.close();

 const touch=await openNotchSection({width:390,height:844},{hasTouch:true});
 await touch.button('Closed').tap();
 assert.equal(await touch.shelfOpen(),false);
 await touch.button('Files').tap();
 assert.equal(await touch.shelfOpen(),true);
 await touch.page.waitForTimeout(900);
 assert.equal(await touch.shelfOpen(),true,'stays open without a pointer');
 const desktop=await touch.page.locator('#notch-desktop-preview').boundingBox(); // Tapping may have scrolled.
 await touch.page.touchscreen.tap(desktop.x+desktop.width/2,desktop.y+desktop.height*0.75);
 assert.equal(await touch.shelfOpen(),false,'a tap outside closes');
 await touch.context.close();
});

test('commerce links respect the service configuration across visits', async () => {
  const context = await browser.newContext();
  try {
    const page = await context.newPage();
    const redemptions = [];
    const apiPaths = [];
    await page.route('**/api/**', async route => {
      const pathname = new URL(route.request().url()).pathname;
      apiPaths.push(pathname);
      if (pathname === '/api/recover/complete') {
        const {token} = route.request().postDataJSON();
        redemptions.push(token);
        return route.fulfill({json: {licenseKey: 'restored-' + token}});
      }
      return route.fulfill({json: pathname === '/api/product'
        ? JSON.parse(fs.readFileSync(path.join(out, 'product.json'), 'utf8'))
        : {status: 'pending'}});
    });
    await page.goto(origin + '/recover#token=fixture-one');
    await page.waitForFunction(() => location.hash === '');
    if (process.env.NEXT_PUBLIC_API_ENABLED === 'true') {
      await page.getByText('restored-fixture-one', {exact: true}).waitFor();
      await page.evaluate(() => { location.hash = 'token=fixture-two'; });
      await page.getByText('restored-fixture-two', {exact: true}).waitFor();
      assert.deepEqual(redemptions, ['fixture-one', 'fixture-two']);
    } else {
      assert.equal(await page.getByRole('textbox').count(), 0);
      await page.getByRole('link', {name: 'Purchase support'}).waitFor();
      await page.goto(origin + '/purchase?status=success');
      await page.getByRole('link', {name: 'View release details'}).waitFor();
      assert.deepEqual(apiPaths, [], 'static site never requests an unavailable service');
    }
  } finally {
    await context.close();
  }
});

test('launcher search can pin and replace apps without duplicate pins', async () => {
  await withHome({width:390,height:844}, async page => {
    const demo = page.locator('#launcher');
    await demo.getByRole('button', {name:'+ Add', exact:true}).click();
    const search = demo.getByRole('searchbox', {name:'Search applications'});
    await search.fill('Messages');
    await search.press('Enter');
    assert.match(await demo.getByRole('status').innerText(), /Messages added/);
    await demo.getByRole('option', {name:'Messages, already pinned'}).click();
    assert.match(await demo.getByRole('status').innerText(), /already in/);
    await demo.getByRole('button', {name:'Replace', exact:true}).click();
    await demo.getByRole('option', {name:'Replace Safari with Maps',exact:true}).click();
    assert.match(await demo.getByRole('status').innerText(), /Maps replaced Safari/);
    await demo.getByRole('button', {name:'+ Add', exact:true}).click();
    assert.equal(await demo.getByRole('option', {name:'Maps, already pinned'}).count(), 1);
    assert.equal(await demo.getByRole('option', {name:'Pin Safari',exact:true}).count(), 1);
  });
});

test('the launcher preview finds a Mac app from partial words in either order', async () => {
  await withHome({width: 390, height: 844}, async page => {
    const launcher = page.getByRole('group', {name: 'App launcher preview with sample apps'});
    const search = launcher.getByRole('searchbox');
    for (const query of ['vis cod', 'code vis', 'VS Code']) {
      await search.fill(query);
      assert.equal(await launcher.getByRole('option', {name: 'Pin Visual Studio Code', exact: true}).count(), 1, query);
    }
    await search.fill('vis vis');
    assert.equal(await launcher.getByText('No applications match “vis vis”.').count(), 1);
    await search.fill('code vis');
    await search.press('Enter');
    assert.match(await launcher.getByRole('status').innerText(), /Visual Studio Code added/);
  });
});

test('launcher arrows and Return act on the chosen app in the sample Dock', async () => {
  await withHome({width: 390, height: 844}, async page => {
    const launcher = page.getByRole('group', {name: 'App launcher preview with sample apps'});
    const search = launcher.getByLabel('Search applications', {exact: true});
    const status = launcher.getByRole('status');
    await search.fill('ma');
    await search.press('ArrowDown');
    assert.equal(await launcher.getByRole('option', {selected: true}).getAttribute('aria-label'), 'Pin Maps');
    await search.press('Enter');
    assert.match(await status.innerText(), /Maps added/);
    assert.equal(await search.evaluate(el => document.activeElement === el), true);
    await search.press('ArrowUp');
    await search.press('Enter');
    assert.match(await status.innerText(), /Mail added/);
    await launcher.getByRole('button', {name: 'Replace Safari', exact: true}).click();
    await search.fill('mu');
    await search.press('Enter');
    assert.match(await status.innerText(), /Music replaced Safari/);
    await launcher.getByRole('button', {name: 'Open', exact: true}).click();
    await search.fill('ma');
    await search.press('Shift+ArrowDown');
    await search.press('Enter');
    assert.match(await status.innerText(), /Mail opened/);
    await search.press('ArrowDown');
    await search.fill('no such app');
    await search.press('Enter');
    assert.equal(await search.getAttribute('aria-activedescendant'), null);
    assert.match(await launcher.innerText(), /No applications match/);
    await search.fill('ma');
    await search.dispatchEvent('keydown', {key: 'Enter', bubbles: true, isComposing: true});
    assert.doesNotMatch(await status.innerText(), /opened/);
    await search.fill('');
    for (let step = 0; step < 16; step++) await search.press('ArrowDown');
    const last = launcher.getByRole('option', {name: 'Open Xcode', selected: true});
    const bounds = await launcher.getByRole('listbox').boundingBox();
    const row = await last.boundingBox();
    assert.ok(row.y >= bounds.y - 1 && row.y + row.height <= bounds.y + bounds.height + 1);
  });
});

test('the launcher keeps a search entered before its scripts finish loading', async () => {
  const context = await browser.newContext({viewport: {width: 390, height: 844}, reducedMotion: 'reduce'});
  let releaseScripts;
  const gate = new Promise(resolve => { releaseScripts = resolve; });
  try {
    await context.route('**/_next/**/*.js', async route => { await gate; await route.continue(); });
    const page = await context.newPage();
    await page.goto(origin + '/#launcher', {waitUntil: 'commit'});
    const launcher = page.getByRole('group', {name: 'App launcher preview with sample apps'});
    const search = launcher.getByRole('searchbox');
    await search.fill('ma');
    releaseScripts();
    await page.waitForLoadState('load');
    await launcher.getByRole('option', {name: 'Pin Mail', selected: true}).waitFor({timeout: 5000});
    await search.press('ArrowDown');
    await search.press('Enter');
    assert.match(await launcher.getByRole('status').innerText(), /Maps added/);
  } finally {
    releaseScripts();
    await context.close();
  }
});

test('larger text keeps the launcher search and pin choices readable', async () => {
  await withHome({width: 320, height: 640}, async page => {
    const launcher = page.getByRole('group', {name: 'App launcher preview with sample apps'});
    const search = launcher.getByRole('searchbox');
    const name = launcher.getByText('Visual Studio Code', {exact: true});
    const options = launcher.getByRole('group', {name: 'Launcher modes'}).getByRole('button');
    const status = launcher.getByRole('status');
    const fontSizes = () => Promise.all([search, name, options.first(), status].map(
      locator => locator.evaluate(el => parseFloat(getComputedStyle(el).fontSize))));
    const standard = await fontSizes();
    await page.addStyleTag({content: 'html { font-size: 200% !important; }'});
    assert.deepEqual(await fontSizes(), standard.map(size => size * 2));
    assert.equal(await name.evaluate(el => el.scrollWidth <= el.clientWidth + 1), true);
    assert.equal(await options.evaluateAll(buttons => buttons.every(button => {
      const rect = button.getBoundingClientRect();
      return rect.left >= 0 && rect.right <= innerWidth && rect.height >= 44;
    })), true);
    await search.fill('VS Code');
    await search.press('Enter');
    assert.match(await status.innerText(), /Visual Studio Code added/);
    await launcher.getByRole('button', {name: 'Replace Visual Studio Code', exact: true}).focus();
    await page.keyboard.press('Enter');
    await search.fill('Discord');
    await search.press('Enter');
    assert.match(await status.innerText(), /Discord replaced Visual Studio Code/);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  });
});

test('the customization link opens the launcher and any visible pin can be replaced', async () => {
  await withHome({width: 320, height: 640}, async page => {
    await page.getByRole('link', {name: 'Customize the Dock'}).click();
    assert.equal(new URL(page.url()).hash, '#launcher');
    const demo = page.locator('#launcher');
    const pins = demo.getByRole('group', {name: 'Your preview Dock'});
    const names = () => pins.getByRole('button').evaluateAll(buttons => buttons.map(button => button.getAttribute('aria-label')));
    assert.deepEqual(await names(), ['Replace Finder', 'Replace Safari', 'Replace Notes', 'Replace Calendar']);
    await pins.getByRole('button', {name: 'Replace Calendar', exact: true}).focus();
    await page.keyboard.press('Enter');
    const search = demo.getByRole('searchbox', {name: 'Search applications'});
    await search.fill('Messages');
    await search.press('Enter');
    assert.deepEqual(await names(), ['Replace Finder', 'Replace Safari', 'Replace Notes', 'Replace Messages']);
    assert.match(await demo.getByRole('status').innerText(), /Messages replaced Calendar/);
    await demo.getByRole('button', {name: '+ Add', exact: true}).click();
    await search.fill('Mail');
    await search.press('Enter');
    await search.press('Enter');
    assert.deepEqual(await names(), ['Replace Finder', 'Replace Safari', 'Replace Notes', 'Replace Messages', 'Replace Mail']);
    await pins.getByRole('button', {name: 'Replace Mail', exact: true}).click();
    await search.fill('Photos');
    await search.press('Enter');
    assert.deepEqual(await names(), ['Replace Finder', 'Replace Safari', 'Replace Notes', 'Replace Messages', 'Replace Photos']);
    await demo.getByRole('button', {name: '+ Add', exact: true}).click();
    await search.fill('VS Code');
    await search.press('Enter');
    assert.equal(await pins.getByRole('button', {name: 'Replace Visual Studio Code', exact: true}).count(), 1);
    const modeButton = demo.getByRole('button', {name: '+ Add', exact: true});
    assert.notEqual(await modeButton.evaluate(el => getComputedStyle(el).backgroundColor),
      await demo.getByRole('button', {name: 'Open', exact: true}).evaluate(el => getComputedStyle(el).backgroundColor));
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  });
});

test('individual accent choices update the Dock by mouse and keyboard', async () => {
  await withHome({width: 390, height: 844}, async page => {
    const studio = page.getByRole('group', {name: 'Preview Dock appearance'});
    const colors = studio.getByRole('radiogroup', {name: 'Accent color'});
    const preview = page.locator('#widgets').getByText(/Sample data\./);
    const mint = colors.getByRole('radio', {name: 'Mint', exact: true});
    const target = await mint.boundingBox();
    assert.ok(target.width >= 44 && target.height >= 44);
    await mint.check();
    assert.match(await preview.innerText(), /Mint/);
    await mint.press('ArrowRight');
    assert.ok(await colors.getByRole('radio', {name: 'Blue', exact: true}).isChecked());
    assert.match(await preview.innerText(), /Blue/);
    await studio.getByLabel('Accent collection').selectOption('1');
    assert.equal(await colors.locator('input:checked').count(), 1);
    const sand = colors.getByRole('radio', {name: 'Coastal Sand'});
    await sand.check();
    await studio.getByRole('button', {name: 'Pearl'}).click();
    assert.ok(await sand.isChecked());
    assert.match(await preview.innerText(), /Pearl.*Coastal Sand/);
    const dock = page.getByRole('group', {name: 'Customized Dock preview'});
    assert.equal(await dock.evaluate(el => el.style.getPropertyValue('--accent')), '#A16A21');
  });
});

test('window preview accepts a keyboard choice while search keeps focus', async () => {
  await withHome({width: 1024, height: 800}, async page => {
    const trigger = page.locator('#top').getByRole('button', {name: 'Show open and minimized sample windows'});
    await trigger.click();
    const dialog = page.getByRole('dialog', {name: 'Sample window shelf'});
    const field = dialog.getByLabel('Search sample windows');
    const activeTitle = () => field.evaluate(input =>
      document.getElementById(input.getAttribute('aria-activedescendant'))?.querySelector('b')?.textContent);
    assert.equal(await activeTitle(), 'Current project');
    await field.press('Shift+ArrowDown');
    assert.equal(await activeTitle(), 'Current project');
    await field.dispatchEvent('keydown', {key: 'Enter', isComposing: true});
    assert.match(await dialog.getByRole('status').innerText(), /Select a window/);
    await field.press('ArrowDown');
    assert.equal(await activeTitle(), 'A good idea');
    await field.press('Enter');
    assert.match(await dialog.getByRole('status').innerText(), /Notes window restored/);
    assert.ok(await field.evaluate(input => input === document.activeElement));
    await field.fill('safari');
    assert.equal(await activeTitle(), 'Research');
    await field.press('ArrowUp');
    await field.press('Enter');
    assert.match(await dialog.getByRole('status').innerText(), /Safari window brought forward/);
    await field.fill('no such window');
    await field.press('Enter');
    assert.equal(await field.getAttribute('aria-activedescendant'), null);
    assert.ok(await dialog.getByText('No matching windows.').isVisible());
    await field.press('Escape');
    assert.ok(await trigger.evaluate(button => button === document.activeElement));
    assert.equal(await page.locator('#preview-notch-Home').getAttribute('aria-pressed'), 'true',
      'the window picker owns its Escape; the separate notch preview should stay open');
  });
});

test('phone Dock stays in one row and its windows can be searched, filtered and restored', async () => {
  for (const width of [320,390,768]) await withHome({width,height:844}, async page => {
    const hero = page.locator('#top');
    const shelfButton = hero.getByRole('button',{name:'Show open and minimized sample windows'});
    const shelfButtonSize = await shelfButton.boundingBox();
    assert.ok(shelfButtonSize.width >= 44 && shelfButtonSize.height >= 44, 'window shelf has a full-size touch target at '+width);
    const bar = shelfButton.locator('../..');
    const geometry = await bar.evaluate(dock => {
      const rect = dock.getBoundingClientRect();
      const children = Array.from(dock.children, el => el.getBoundingClientRect()).filter(r=>r.width);
      return children.every(r=>r.left>=rect.left && r.right<=rect.right+1 && r.top<=rect.top+rect.height/2 && r.bottom>=rect.top+rect.height/2);
    });
    assert.ok(geometry, 'all visible tiles fit a single row at '+width);
    await shelfButton.click();
    const dialog = hero.getByRole('dialog', {name:'Sample window shelf'});
    const box = await dialog.boundingBox();
    assert.ok(box.x >= 0 && box.x+box.width <= width, 'window shelf is inside the viewport');
    const search = dialog.getByRole('combobox', {name:'Search sample windows'});
    assert.equal(await search.evaluate(el=>document.activeElement===el),true);
    await search.fill('notes');
    await dialog.getByRole('button',{name:'Open',exact:true}).click();
    assert.equal(await dialog.getByText('No matching windows.').count(),1);
    await dialog.getByRole('button',{name:'Minimized',exact:true}).click();
    await dialog.getByRole('option',{name:/A good idea/}).click();
    await dialog.getByRole('button',{name:'Open',exact:true}).click();
    assert.equal(await dialog.getByRole('option',{name:/A good idea/}).count(),1);
    await page.keyboard.press('Escape');
    assert.equal(await shelfButton.evaluate(el=>document.activeElement===el),true);
  });
});

test('the open window shelf stays usable when rotating a phone', async () => {
  await withHome({width: 390, height: 844}, async page => {
    const trigger = page.locator('#top').getByRole('button', {name: 'Show open and minimized sample windows'});
    await trigger.click();
    const dialog = page.getByRole('dialog', {name: 'Sample window shelf'});
    const search = dialog.getByRole('combobox');
    await search.fill('notes');
    await page.setViewportSize({width: 844, height: 390});
    await page.waitForFunction(() => document.querySelector('[role="dialog"]:popover-open'));
    const rect = await dialog.boundingBox();
    assert.ok(rect.y >= 0 && rect.y + rect.height <= 390);
    const option = dialog.getByRole('option', {name: /A good idea/});
    assert.ok(await option.evaluate(el => {
      const r = el.getBoundingClientRect();
      return el.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
    }));
    await option.click();
    assert.match(await dialog.getByRole('status').innerText(), /Notes window restored/);
    await page.setViewportSize({width: 620, height: 280});
    await search.fill('');
    await search.press('ArrowDown');
    await search.press('ArrowDown');
    await page.waitForFunction(() => {
      const active = document.querySelector('[role="dialog"] [role="option"][aria-selected="true"]');
      if (!active?.textContent.includes('Research')) return false;
      const r = active.getBoundingClientRect();
      return active.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
    }, undefined, {timeout: 3000});
    assert.ok(await search.evaluate(el => document.activeElement === el));
    await search.fill('notes');
    await page.setViewportSize({width: 390, height: 844});
    await page.waitForFunction(() => !document.querySelector('[role="dialog"][popover]'));
    assert.equal(await search.inputValue(), 'notes');
    assert.ok(await search.evaluate(el => document.activeElement === el), 'search keeps focus when the picker returns to its anchor');
    await dialog.getByRole('button', {name: 'Close sample window shelf'}).click();
    assert.ok(await trigger.evaluate(el => document.activeElement === el));
  });
});

test('companion choices keep square artwork and usable targets as gallery space changes', async () => {
  for (const width of [320, 768, 1180]) await withHome({width, height: 800}, async page => {
    const gallery = page.getByRole('group', {name: 'Choose a companion'});
    const buttons = gallery.getByRole('button');
    assert.equal(await buttons.count(), 9);
    await gallery.scrollIntoViewIfNeeded();
    await page.waitForFunction(() => [...document.querySelectorAll('#companion-choices img')].every(img => img.naturalWidth > 0));
    for (const button of await buttons.all()) {
      const name = await button.getAttribute('aria-label');
      const image = await button.locator('img').boundingBox();
      const target = await button.boundingBox();
      assert.ok(Math.abs(image.width - image.height) < 0.1, `${name} thumbnail is square at ${width}px`);
      assert.ok(target.width >= 44 && target.height >= 44, `${name} has a 44px target at ${width}px`);
      assert.ok(target.x >= 0 && target.x + target.width <= width + 1);
    }
    const siamese = gallery.getByRole('button', {name: 'Show Siamese cat'});
    await siamese.focus();
    await page.keyboard.press('Enter');
    assert.equal(await siamese.getAttribute('aria-current'), 'true');
    assert.equal(await gallery.locator('[aria-live] b').innerText(), 'Siamese cat');
  });
});

test('the real playroom recording loads on request and returns keyboard focus on close', async () => {
  for (const width of [320, 1024]) await withHome({width, height: 800}, async page => {
    await page.emulateMedia({colorScheme: width === 320 ? 'light' : 'dark'});
    const trigger = page.getByRole('button', {name: 'See inside the playroom'});
    assert.equal(await page.locator('video').count(), 0);
    assert.equal(await page.evaluate(() => performance.getEntriesByType('resource').some(r => r.name.includes('companion-room.'))), false);
    await trigger.click();
    const dialog = page.getByRole('dialog', {name: 'Inside the playroom'});
    const video = dialog.locator('video');
    const bounds = await dialog.boundingBox();
    assert.ok(bounds.x >= 0 && bounds.x + bounds.width <= width + 1);
    const contrast = await dialog.evaluate(el => {
      const luminance = color => {
        const [r,g,b] = color.match(/[\d.]+/g).slice(0,3).map(Number).map(v => v/255)
          .map(v => v <= 0.04045 ? v/12.92 : ((v+0.055)/1.055)**2.4);
        return r*0.2126 + g*0.7152 + b*0.0722;
      };
      const a = luminance(getComputedStyle(el).backgroundColor);
      const b = luminance(getComputedStyle(el.querySelector('p')).color);
      return (Math.max(a,b)+0.05)/(Math.min(a,b)+0.05);
    });
    assert.ok(contrast >= 4.5, 'the video description has readable contrast in each appearance');
    assert.equal(await video.evaluate(v => v.paused && v.controls && !v.autoplay), true);
    await video.evaluate(async v => { v.muted = true; await v.play(); });
    await page.waitForFunction(() => document.querySelector('video')?.currentTime > 0.1);
    assert.equal(await video.evaluate(v => Math.round(v.duration)), 17);
    if (width === 320) await dialog.getByRole('button', {name: 'Close'}).click();
    else await page.keyboard.press('Escape');
    await dialog.waitFor({state: 'hidden'});
    assert.equal(await page.locator('video').count(), 0);
    assert.equal(await trigger.evaluate(el => document.activeElement === el), true);
    // Reopening in the same turn as a close must create a fresh, paused recording.
    await trigger.click();
    const fresh = await dialog.evaluate(async el => {
      const previous = el.querySelector('video');
      previous.muted = true;
      await previous.play();
      el.querySelector('button').click();
      document.activeElement.click();
      await new Promise(requestAnimationFrame);
      return previous.paused && previous !== el.querySelector('video');
    });
    assert.equal(fresh, true);
    await dialog.waitFor({state: 'visible'});
    assert.equal(await video.evaluate(v => v.paused && v.currentTime === 0), true);
    await page.keyboard.press('Escape');
    await dialog.waitFor({state: 'hidden'});
  });
});
