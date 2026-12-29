import {createServer} from 'vite';
import react from '@vitejs/plugin-react';
import {chromium} from 'playwright';
import assert from 'node:assert/strict';
const port=5209,home='http://127.0.0.1:'+port+'/';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port,strictPort:true}});
await server.listen();let browser;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
 const h=c=>c.repeat(64);
 const input={version:1,accountKind:'credit',currency:'SAR',statementHash:h('a'),from:'2026-01-01',through:'2026-01-31',opening:'-80.00',closing:'-110.00',
 rows:[{ordinal:1,sourceHash:h('b'),printedDate:'2026-01-14',effectiveDate:'2026-01-15',movement:'-30.00',balance:'-110.00',linkState:'held'}],
 anchors:[{anchorHash:h('c'),observedDate:'2026-01-18',sourceOrdinal:1,sourceCutoffDate:'2026-01-15',observedBalance:'-110.00',generatedLink:'missing'},{anchorHash:h('d'),observedDate:'2026-01-19',sourceOrdinal:0,sourceCutoffDate:'2026-01-01',observedBalance:'-80.00',generatedLink:'linked'}],
 mark:{observedDate:'2026-01-31',sourceOrdinal:1,postedBalance:null,pendingMovement:'-30.00',inclusiveBalance:'-140.00'}};
 for(const width of [375,390,1280]){
  const page=await browser.newPage({viewport:{width,height:850}});let external=0,mutations=0;
  await page.route('**/*',r=>{if(r.request().method()!=='GET')mutations++;if(!r.request().url().startsWith(home)){external++;return r.abort();}return r.continue();});
  await page.goto(home+'e2e/fixtures/historical-account-source-replay.html');
  await page.getByText('Historical bank and card source replay',{exact:true}).click();
  const upload=async(obj)=>page.locator('input[type=file]').setInputFiles({name:'synthetic.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(obj))});
  await upload(input);
  await page.getByText(/Exact source arithmetic passed: 1 rows/).waitFor();
  await page.getByText(/Held transfer links: 1/).waitFor();
  await page.getByText(/Overlapping or out-of-order source anchor/).waitFor();
  assert.equal(await page.getByText('Reported posted balance').locator('..').getByText('Unavailable',{exact:true}).count(),2);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
  await upload({...input,closing:'-109.00'});
  await page.getByRole('alert').waitFor();
  assert.equal(await page.getByLabel('Source replay result').count(),0);
  await upload(input);await page.getByLabel('Source replay result').waitFor();
  await page.getByRole('button',{name:'Clear local review'}).click();
  assert.equal(await page.getByLabel('Source replay result').count(),0);
  await page.getByRole('button',{name:'Switch role'}).click();
  assert.equal(await page.getByText('Historical bank and card source replay',{exact:true}).count(),0);
  assert.equal(external,0);assert.equal(mutations,0);
  await page.close();console.log('PASS actual local-only source replay UI '+width);
 }
}finally{await browser?.close();await server.close();}
