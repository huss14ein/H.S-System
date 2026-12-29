type Guide = { includes: string; excludes: string; cadence: string };
const guide = (includes:string,excludes:string,cadence:string):Guide=>({includes,excludes,cadence});
/** Category guidance is descriptive only, never a classification rule or automatic budget write. */
const byCategory: Record<string,Guide> = {
 'groceries & supermarket':guide('Household food, supermarket supplies, toiletries and ordinary personal-care products.','Restaurant outings, clothing and elective gifts.','Monthly'),
 'utilities':guide('Electricity, water, internet, mobile and household utility bills.','Vehicle running costs and personal entertainment subscriptions.','Monthly'),
 'transportation':guide('Fuel, routine service, insurance, inspection, ride-sharing and vehicle running costs.','School transport eligible for employer reimbursement. Exceptional essential repairs keep this category but may use emergency funding.','Monthly, with separately tracked exceptional repairs'),
 'personal':guide('Your own clothing, hobbies, games, subscriptions, outings with friends, and voluntary personal gifts to any person.','Routine supermarket toiletries, household needs, family outings and family shopping.','Monthly; flexible target'),
 'dining & entertainment':guide('Family meals outside the home, food delivery, leisure and family outings.','Personal outings with friends and annual holiday travel.','Monthly'),
 'kids allowance':guide('Children’s school-break pocket money and ordinary small allowance.','Tuition, uniform, school transport, clothing, birthday gifts and toys.','Monthly; spending follows actual need'),
 'wife allowance':guide('Regular personal allowance for your spouse.','Optional year-end gifts, family expenses and school costs.','Monthly'),
 'shopping':guide('Family shopping, children’s clothing and shoes including Eid, birthday gifts, toys and optional family purchases.','Your own purchases and voluntary personal gifts, groceries, school reimbursement and essential household repairs.','Annual envelope'),
 'health':guide('Medication, clinic charges and necessary medical costs not covered by insurance.','Ordinary supermarket toiletries and personal hobbies.','Annual envelope; never delay necessary treatment just to meet a cap'),
 'home maintenance':guide('Routine household repairs and essential small replacement purchases.','Rent, elective décor and major optional upgrades. Essential overruns may be funded from an available emergency reserve without duplicating the expense.','Annual envelope'),
 'housing rent':guide('Rent due under the tenancy. Track earmarked cash and invested funding separately; payment is recorded once.','Utilities, home maintenance and unverified investment proceeds.','Annual commitment, with actual due dates'),
 'dependent fees':guide('Government dependent fees for the applicable family members.','Iqama renewal fees and optional visa/travel charges.','Annual commitment, funds available before the renewal deadline'),
 'iqama renewal':guide('Residence renewal charges actually payable by the household.','Dependent fees, employer-paid renewal and unverified charges.','Annual commitment, actual SADAD amount to verify'),
 'annual vacation':guide('Holiday travel, flights, hotels, domestic trips and trip-related costs within one shared annual ceiling.','Routine family outings; unused allocation is not required spending.','Annual envelope'),
 'education':guide('School fees, uniforms and school transport eligible for employer reimbursement. Track paid, recovered and open claim amounts.','Children’s pocket money and unsupported claims. Confirmed excess allowance is separate income.','Reimbursement; actual payer, date and claim status'),
 'school & children':guide('Legacy combined school and child category. For a new plan, separate reimbursable education from pocket money and family shopping.','Do not reclassify historical transactions without supporting evidence.','Legacy; use the actual saved period'),
 'emergency fund':guide('Funding reserved for urgent necessary unplanned costs, after other commitments.','Discretionary purchases or house-target funding. A transfer to reserve is not a new expense.','Monthly reserve contribution, distinct from actual expense'),
 'house savings':guide('Protected funds reserved for the house goal; investment and cash allocations retain the same purpose.','Ordinary spending, emergency funding or duplicated investment transfers.','Monthly savings target'),
};
const aliases:Record<string,string> = {'groceries':'groceries & supermarket','wife':'wife allowance','bulk household maintenance':'home maintenance','family shopping':'shopping','kid allowance':'kids allowance','school reimbursement':'education','rent':'housing rent','vacation':'annual vacation'};
export function detailedBudgetCategoryGuide(category:string):string|null {
 const key=category.trim().toLowerCase(),g=byCategory[aliases[key]??key];
 return g? `${g.cadence}. Includes: ${g.includes} Excludes: ${g.excludes}`:null;
}
