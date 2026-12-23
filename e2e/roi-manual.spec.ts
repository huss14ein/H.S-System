import {test,expect} from '@playwright/test';
test('actual executive ROI cards render manual book mark as estimate, undated mark as unavailable',async({page})=>{
 await page.goto('/e2e/fixtures/roi-manual.html');
 await expect(page.getByTestId('dated')).toContainText('~8.0%');
 await expect(page.getByTestId('unknown')).toContainText('N/A (incomplete)');
});
