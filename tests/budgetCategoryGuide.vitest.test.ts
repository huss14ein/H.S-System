import {describe,it,expect} from 'vitest';
import { detailedBudgetCategoryGuide } from '../services/budgetCategoryGuide';
import {readFileSync} from 'node:fs';
describe('Detailed budget classification guidance',()=>{
 it('explains inclusions and exclusions for all agreed labels and historical aliases',()=>{
  for(const label of ['Groceries & Supermarket','Utilities','Transportation','Personal','Dining & Entertainment','Kids Allowance','Wife Allowance','Wife','Shopping','Health','Home Maintenance','Bulk Household Maintenance','Housing Rent','Dependent Fees','Iqama Renewal','Annual Vacation','Education','School & Children','Emergency Fund','House Savings']){
   const guide=detailedBudgetCategoryGuide(label);expect(guide,label).toMatch(/Includes: .+ Excludes: /);
  }
  expect(detailedBudgetCategoryGuide('some new category')).toBeNull();
 });
 it('keeps education reimbursement, personal gifts, and emergency funding distinct',()=>{
  expect(detailedBudgetCategoryGuide('Personal')).toMatch(/voluntary personal gifts to any person/);
  expect(detailedBudgetCategoryGuide('Education')).toMatch(/paid, recovered and open claim/);
  expect(detailedBudgetCategoryGuide('Transportation')).toMatch(/Exceptional essential repairs keep this category/);
  expect(detailedBudgetCategoryGuide('Home Maintenance')).toMatch(/without duplicating the expense/);
 });
 it('uses the new guide through the existing actual card and edit InfoHint surfaces',()=>{
  const page=readFileSync('pages/Budgets.tsx','utf8'), card=readFileSync('components/BudgetOwnPortfolioCard.tsx','utf8');
  expect(page).toContain('detailedBudgetCategoryGuide(category) ?? BUDGET_CATEGORY_HINTS[category]');
  expect(card).toContain('getCategoryHint(budget.category)');
  expect(page).toContain('getCategoryHint={getCategoryHint}');
 });
});
