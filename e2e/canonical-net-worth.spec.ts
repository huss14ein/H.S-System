import {test,expect} from '@playwright/test';
test('Dashboard/Summary reconciliation waits for a single financial snapshot',async({page})=>{
 // Synthetic UI test must never contact a configured external backend.
 await page.route('**/*',route=>route.request().url().startsWith('http://127.0.0.1:5173')?route.continue():route.abort());
 await page.goto('/e2e/fixtures/canonical-net-worth.html');
 await expect(page.getByTestId('dashboard-headline')).toHaveText('2125');
 await expect(page.getByTestId('summary-headline')).toHaveText('2125');
 await page.evaluate(()=>{
  const mismatches: string[]=[];
  (window as unknown as {netWorthMismatches:string[]}).netWorthMismatches=mismatches;
  new MutationObserver(()=>{
   const d=document.querySelector('[data-testid=dashboard-headline]')?.textContent;
   const s=document.querySelector('[data-testid=summary-headline]')?.textContent;
   if(d&&s&&s!=='syncing'&&d!==s)mismatches.push(d+' vs '+s);
  }).observe(document.body,{childList:true,subtree:true,characterData:true});
 });
 await page.getByRole('button',{name:'Change broker balance'}).click();
 await expect(page.getByTestId('dashboard-headline')).toHaveText('1375');
 await expect(page.getByTestId('summary-headline')).toHaveText('1375');
 await expect(page.getByText(/Net worth:.*Dashboard.*1,375.00.*Summary.*1,375.00.*delta.*0.00/)).toBeVisible();
 expect(await page.evaluate(()=>(window as unknown as {netWorthMismatches:string[]}).netWorthMismatches)).toEqual([]);
});
