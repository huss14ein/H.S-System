import {chromium} from 'playwright';
import {createServer} from 'vite';
import react from '@vitejs/plugin-react';
import assert from 'node:assert/strict';
// No production network or financial data. Serve the actual provider and panels.
process.env.VITE_SUPABASE_URL='https://example.invalid';
process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5189,strictPort:true}});
await server.listen();
let browser;
try {
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
 const page=await browser.newPage();
 const snapshot={id:'synthetic-snapshot',account_id:'broker',portfolio_id:'stock',currency:'SAR',as_of_date:'2025-03-31',exact_cutoff_at:'2025-03-31T12:00:00+03:00',equities_value:1234.56,broker_cash:25.33,gross_deposits:1400,gross_withdrawals:100,total_value:1259.89,net_capital:1300,gain_loss:-40.11,roi_percent:-3.085384615384615,mark_source:'official_statement_verified',supersedes_id:null};
 await page.route('**/*',route=>{
  const url=route.request().url();
  if(url.startsWith('http://127.0.0.1:5189'))return route.continue();
  if(url.startsWith('https://example.invalid/rest/v1/broker_statement_snapshots'))return route.fulfill({status:200,headers:{'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,OPTIONS','content-type':'application/json'},body:route.request().method()==='OPTIONS'?'':JSON.stringify([snapshot])});
  return route.abort();
 });
 await page.goto('http://127.0.0.1:5189/e2e/fixtures/canonical-net-worth.html');
 await page.waitForFunction(()=>document.querySelector('[data-testid=summary-headline]')?.textContent==='2125',{},{timeout:60000});
 const mark=page.getByText('Gain/loss -40.11 SAR · ROI -3.09%',{exact:true});
 await mark.waitFor({timeout:20000});
 await page.getByText('Official statement mark independently checked · Capital statement verified · Historical only',{exact:true}).waitFor();
 await page.evaluate(()=>{
  window.netWorthMismatches=[];window.hiddenMarks=[];
  new MutationObserver(()=>{
   const d=document.querySelector('[data-testid=dashboard-headline]')?.textContent,s=document.querySelector('[data-testid=summary-headline]')?.textContent;
   if(d&&s&&s!=='syncing'&&d!==s)window.netWorthMismatches.push(d+' vs '+s);
   if(!document.body.textContent.includes('Gain/loss -40.11 SAR · ROI -3.09%'))window.hiddenMarks.push('dated mark hidden');
  }).observe(document.body,{childList:true,subtree:true,characterData:true});
 });
 await page.getByRole('button',{name:'Change broker balance'}).click();
 await page.waitForFunction(()=>document.querySelector('[data-testid=summary-headline]')?.textContent==='1375',{},{timeout:60000});
 const row=await page.getByText(/Net worth:.*Dashboard.*1,375.00.*Summary.*1,375.00.*delta.*0.00/).textContent({timeout:5000});
 assert.deepEqual(await page.evaluate(()=>window.netWorthMismatches),[]);
 assert.deepEqual(await page.evaluate(()=>window.hiddenMarks),[]);
 await mark.waitFor();
 console.log('PASS: '+row+'; dated mark unchanged throughout; no mixed generation or aggregate addition.');
} finally {
 await browser?.close();
 await server.close();
}
