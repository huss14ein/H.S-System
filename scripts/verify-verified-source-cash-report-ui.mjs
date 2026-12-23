import {createServer} from 'vite';import react from '@vitejs/plugin-react';import {chromium} from 'playwright';import assert from 'node:assert/strict';
const home='http://127.0.0.1:5198/';const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5198,strictPort:true}});await server.listen();let browser;let external=0;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});const page=await browser.newPage();
 await page.route('**/*',r=>{if(r.request().url().startsWith(home))return r.continue();external++;return r.abort();});await page.goto(home+'e2e/fixtures/verified-source-cash-report.html');
 await page.getByText('Verified source cash report (read only)',{exact:true}).click();
 const report={account_id:'00000000-0000-4000-8000-000000000001',as_of_date:'2025-01-02',currency:'SAR',statement_rows:[{source_hash:'a'.repeat(64),date:'2025-01-01',amount:'-10.01',balance:'89.99'}],later_confirmed_notices:[{source_hash:'b'.repeat(64),date:'2025-01-02',amount:'1.01'}],verified_current_balance:'91.00',unresolved_source:2,unresolved_legacy:1};
 const load=async(x)=>page.locator('input[type=file]').setInputFiles({name:'source.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(x))});
 await load({...report,verified_current_balance:'92.00'});await page.getByText(/Derived cash: 91.00 SAR/).waitFor();await page.getByText(/Difference: 1.00 SAR/).waitFor();await page.getByText(/Existing ledger warning unchanged/).waitFor();
 await load(report);await page.getByText(/Difference: 0.00 SAR/).waitFor();await page.getByText(/Economic mapping remains unresolved/).waitFor();assert.equal(external,0);console.log('PASS actual standalone local source-cash report: independent opening/derived balance, positive drift then exact match, explicit unresolved economy and existing warning unchanged, zero external requests.');
}finally{await browser?.close();await server.close();}
