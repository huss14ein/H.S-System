// Synthetic browser UAT only. Build with VITE_SUPABASE_URL=http://127.0.0.1:5498 VITE_SUPABASE_ANON_KEY=synthetic-key vite build --outDir /tmp/finova-pf-actual-dist.
// Run with FINOVA_CHROMIUM_PATH pointing to an installed headless browser. No provider or real account access.
import {chromium} from 'playwright';
import assert from 'node:assert/strict';
import {existsSync,statSync,readFileSync} from 'node:fs';
import {join,extname} from 'node:path';
const base=process.argv[2]??'http://127.0.0.1:5498',dist=process.argv[3]??'/tmp/finova-pf-actual-dist',owner='00000000-0000-4000-a000-000000000001',restricted='00000000-0000-4000-a000-000000000002',p='00000000-0000-4000-a000-000000000011',q='00000000-0000-4000-a000-000000000012',a='00000000-0000-4000-a000-000000000021',b='00000000-0000-4000-a000-000000000022';
const mk=(id,date,value,deposits,withdrawals)=>({id,user_id:owner,as_of_date:date,exact_cutoff_at:date+'T23:59:59+03:00',portfolio_id:p,account_id:a,currency:'SAR',total_value:value,equities_value:value,broker_cash:0,gross_deposits:deposits,gross_withdrawals:withdrawals,net_capital:deposits-withdrawals,gain_loss:value-deposits+withdrawals,roi_percent:null,mark_source:'official_statement_verified',supersedes_id:null});
const marks=[mk('x','2025-12-27',100,80,0),mk('y','2026-01-27',150,100,5)];
const browser=await chromium.launch({executablePath:process.env.FINOVA_CHROMIUM_PATH||'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
const jwt=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
try{
for(const [mode,id,width] of [['owner',owner,390],['owner',owner,1280],['restricted',restricted,390],['restricted',restricted,1280],['privacy',owner,390]]){
 const page=await browser.newPage({viewport:{width,height:900},acceptDownloads:true}),exp=Math.floor(Date.now()/1000)+3600,role=id===owner?'Admin':'Restricted';
 if(mode==='privacy')await page.addInitScript(()=>localStorage.setItem('finova_mask_sensitive_v1','1'));
 const user={id,aud:'authenticated',role:'authenticated',email:'synthetic-portfolio@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'};
 const token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:id,aud:'authenticated',role:'authenticated',exp,aal:'aal1'})+'.c3ludGhldGlj';
 const profile={id,role,approved:true,signup_rejected:false,email:user.email};
 let writes=0,reportReads=0;
 page.on('pageerror',x=>console.log('page error',mode,x.message));
 await page.route('**/*',route=>{
  const req=route.request(),url=new URL(req.url()),path=url.pathname;
  if(url.origin!==base)return route.abort();
  const json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
  if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'synthetic-refresh',user});
  if(path==='/auth/v1/user')return json(user);
  if(path==='/rest/v1/rpc/ensure_own_user_profile')return json(profile);
  if(path==='/rest/v1/rpc/read_my_cross_refund_hold')return json({held:false,categories:[]});
  if(path.startsWith('/rest/v1/rpc/'))return json([]);
  if(path.startsWith('/rest/v1/')){
   if(!['GET','HEAD'].includes(req.method())){writes++;return json({message:'read-only fixture'},403)}
   let rows=[];
   if(path==='/rest/v1/users')rows=[profile];
   if(path==='/rest/v1/settings')rows=id===owner?[{user_id:owner,month_start_day:28,budget_threshold:90}]:[];
   if(path==='/rest/v1/accounts')rows=id===owner?[{id:a,user_id:owner,type:'Investment',currency:'SAR',name:'Synthetic broker',balance:0,owner:null},{id:b,user_id:owner,type:'Investment',currency:'SAR',name:'Synthetic fund',balance:0,owner:null}]:[];
   if(path==='/rest/v1/investment_portfolios')rows=id===owner?[{id:p,user_id:owner,account_id:a,name:'Synthetic Brokerage',currency:'SAR',owner:null,holdings:[]},{id:q,user_id:owner,account_id:b,name:'صندوق تجريبي',currency:'SAR',owner:null,holdings:[]}]:[];
   if(path==='/rest/v1/broker_statement_snapshots'){
    if(url.searchParams.get('order')?.startsWith('id')){reportReads++;assert.equal(url.searchParams.get('user_id'),'eq.'+owner)}
    rows=id===owner?marks:[];
   }
   if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});
   return json(req.headers().accept?.includes('application/vnd.pgrst.object')?(rows[0]??null):rows);
  }
  if(path.startsWith('/functions/'))return json({},403);
  const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');
  return route.fulfill({status:200,contentType:({'.js':'application/javascript','.css':'text/css','.html':'text/html','.svg':'image/svg+xml','.json':'application/json','.png':'image/png'}[extname(f)]??'application/octet-stream'),body:readFileSync(f)});
 });
 await page.goto(base+'/#Investments',{waitUntil:'domcontentloaded'});
 await page.locator('input[type=email]').fill(user.email,{timeout:60000});await page.locator('input[type=password]').fill('synthetic-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
 await page.getByRole('heading',{name:'Investments',exact:true}).waitFor({timeout:60000});
 const panel=page.getByRole('region',{name:'Portfolio performance report',exact:true});
 if(mode==='restricted'){assert.equal(await panel.count(),0);assert.equal(reportReads,0)}
 else{
  await page.waitForTimeout(1300);await panel.getByRole('button',{name:'Open report'}).click({timeout:10000});
  if(mode==='privacy'){await panel.getByText('Disable privacy mask',{exact:false}).waitFor();assert.equal(await panel.getByRole('button',{name:'Download PDF'}).count(),0);assert.equal(reportReads,0)}
  else{
   await panel.getByLabel('Period',{exact:true}).selectOption('month');await panel.getByLabel('Financial year').fill('2026');await panel.getByLabel('Ending month').selectOption('1');await panel.getByText('Complete boundary evidence: 1 of 2',{exact:false}).waitFor({timeout:30000});await panel.getByText('Period gain/loss: 35.00 SAR',{exact:true}).waitFor();
   const dl=page.waitForEvent('download');await panel.getByRole('button',{name:'Download PDF',exact:true}).click();const file=await dl;await file.saveAs('/tmp/finova-performance-actual-'+width+'.pdf');assert.equal(readFileSync('/tmp/finova-performance-actual-'+width+'.pdf').subarray(0,5).toString(),'%PDF-');
   const cp=page.waitForEvent('download');await panel.getByRole('button',{name:'Download CSV'}).click();const csv=await cp;await csv.saveAs('/tmp/finova-performance-actual-'+width+'.csv');assert.ok(readFileSync('/tmp/finova-performance-actual-'+width+'.csv','utf8').includes('35.00'));
   await panel.screenshot({path:'/tmp/finova-performance-actual-'+width+'.png'});assert.equal(reportReads,1);
   const fits=await panel.evaluate(el=>el.scrollWidth<=el.clientWidth+2);assert.equal(fits,true);
  }
 }
 assert.equal(writes,0);console.log(JSON.stringify({route:page.url(),mode,width,writes,reportReads,pdf:mode==='owner',csv:mode==='owner'}));await page.close();
}
}finally{await browser.close()}
