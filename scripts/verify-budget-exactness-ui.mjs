import { createServer } from 'vite';
import react from '@vitejs/plugin-react';
import { chromium } from 'playwright';
import assert from 'node:assert/strict';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5194,strictPort:true}});
await server.listen();
let browser;
try {
  browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
  const page=await browser.newPage();
  // Synthetic-only smoke: every external request is denied, never touch a real ledger.
  await page.route('**/*',r=>r.request().url().startsWith('http://127.0.0.1:5194/')?r.continue():r.abort());
  await page.goto('http://127.0.0.1:5194/e2e/fixtures/budget-exactness.html');
  await page.locator('#own-projection').getByText('Projection only:',{exact:false}).waitFor();
  assert.match(await page.locator('#own-projection').innerText(),/Not verified/);
  assert.match(await page.locator('#own-projection').innerText(),/4800\.00/);
  assert.match(await page.locator('#shared-owner-a').innerText(),/not approved/);
  assert.doesNotMatch(await page.locator('#shared-owner-a').innerText(),/12000\.00/);
  assert.match(await page.locator('#shared-owner-b').innerText(),/Approved annual cap/);
  assert.match(await page.locator('#strict-over').innerText(),/Approved budget exceeded/);
  assert.match(await page.locator('#strict-unverified').innerText(),/Budget not verified/);
  console.log('PASS: actual own card, shared metrics owner scope, and actual strict transaction coverage model rendered in synthetic isolated Chromium.');
} finally { await browser?.close();await server.close(); }
