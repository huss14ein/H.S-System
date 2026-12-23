import { chromium } from '@playwright/test';
import { createServer } from 'vite';
import react from '@vitejs/plugin-react';
import { PGlite } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';

const db = new PGlite();
const owner = '11111111-1111-4111-8111-111111111111';
const other = '22222222-2222-4222-8222-222222222222';
const foreignId = '33333333-3333-4333-8333-333333333333';
await db.exec(`
  CREATE ROLE authenticated;
  CREATE SCHEMA auth;
  CREATE TABLE auth.users(id uuid PRIMARY KEY);
  INSERT INTO auth.users VALUES ('${owner}'), ('${other}');
  CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$select nullif(current_setting('app.uid',true),'')::uuid$$;
  GRANT USAGE ON SCHEMA auth TO authenticated;
  GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
`);
await db.exec(readFileSync('./supabase/migrations/20260726200000_period_locks_and_foundations.sql', 'utf8'));
await db.query('INSERT INTO subscriptions(id,user_id,name,amount) VALUES ($1,$2,$3,123.45)', [foreignId, other, 'Other owner']);
await db.exec(`GRANT SELECT,INSERT,UPDATE ON public.subscriptions TO authenticated; SET ROLE authenticated; SET app.uid='${owner}'`);

process.env.VITE_SUPABASE_URL = 'http://127.0.0.1:54321';
process.env.VITE_SUPABASE_ANON_KEY = 'synthetic-key-no-production';
const server = await createServer({ configFile: false, plugins: [react()], server: { host: '127.0.0.1', port: 5191, strictPort: true } });
await server.listen();
let browser;
let failWrite = true, returnEmpty = false;
try {
  browser = await chromium.launch({ executablePath: process.env.FINOVA_TEST_CHROMIUM || undefined, headless: true, args: ['--no-sandbox'] });
  const page = await browser.newPage();
  await page.route('http://127.0.0.1:54321/**', async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    const headers = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': 'GET,POST,PATCH,OPTIONS', 'content-type': 'application/json' };
    if (req.method() === 'OPTIONS') return route.fulfill({ status: 204, headers });
    if (!url.pathname.endsWith('/subscriptions')) return route.fulfill({ status: 404, headers, body: '{"message":"Unsupported fixture route"}' });
    if (failWrite) return route.fulfill({ status: 403, headers, body: '{"message":"Synthetic denied"}' });
    if (returnEmpty) return route.fulfill({ status: 200, headers, body: 'null' });
    try {
      const body = req.postDataJSON();
      let rows;
      if (req.method() === 'POST') {
        rows = (await db.query('INSERT INTO subscriptions(id,user_id,name,amount,currency,cadence,status,next_renewal_date) VALUES($1,$2,$3,$4,$5,$6,$7,$8) returning id,status', [
          body.id, body.user_id, body.name, body.amount, body.currency, body.cadence, body.status, body.next_renewal_date,
        ])).rows;
      } else if (req.method() === 'PATCH') {
        const fromEq = (key) => url.searchParams.get(key)?.slice(3);
        rows = (await db.query('UPDATE subscriptions SET status=$1 WHERE id=$2 AND user_id=$3 returning id,status', [body.status, fromEq('id'), fromEq('user_id')])).rows;
      } else return route.fulfill({ status: 404, headers, body: '{"message":"Unsupported fixture method"}' });
      return route.fulfill({ status: rows.length === 1 ? 200 : 406, headers, body: JSON.stringify(rows.length === 1 ? rows[0] : { message: 'Expected one row' }) });
    } catch (e) {
      return route.fulfill({ status: 400, headers, body: JSON.stringify({ message: String(e.message) }) });
    }
  });
  await page.goto('http://127.0.0.1:5191/e2e/fixtures/subscription-lifecycle.html');
  await page.getByPlaceholder('Service name').fill('Fixture internet');
  await page.getByPlaceholder('Amount').fill('29.99');
  await page.getByLabel('Subscription currency').selectOption('USD');
  await page.getByLabel('Next renewal (optional)').fill('2027-01-23');
  await page.getByRole('button', { name: 'Add subscription' }).click();
  await page.getByText('Could not save: Synthetic denied', { exact: true }).waitFor();
  assert.equal(await page.getByText('Fixture internet', { exact: true }).count(), 0);
  assert.equal((await db.query('SELECT id FROM subscriptions')).rows.length, 0);
  assert.equal(await page.getByPlaceholder('Amount').inputValue(), '29.99');
  failWrite = false;
  await page.getByRole('button', { name: 'Add subscription' }).click();
  await page.getByText('Subscription added', { exact: true }).waitFor();
  let row = (await db.query('SELECT id,amount,currency,status,next_renewal_date::text AS renewal FROM subscriptions')).rows[0];
  assert.equal(Number(row.amount), 29.99);
  assert.equal(row.currency, 'USD');
  assert.equal(row.renewal, '2027-01-23');
  const tr = page.getByRole('row').filter({ hasText: 'Fixture internet' });
  await tr.getByText('2027-01-23').waitFor();
  await tr.getByText('SAR 112.46', { exact: true }).waitFor();
  failWrite = true;
  await tr.getByRole('button', { name: 'Pause', exact: true }).click();
  await page.getByText('Could not update: Synthetic denied', { exact: true }).waitFor();
  await tr.getByText('active', { exact: true }).waitFor();
  assert.equal((await db.query('SELECT status FROM subscriptions')).rows[0].status, 'active');
  failWrite = false;
  returnEmpty = true;
  await tr.getByRole('button', { name: 'Cancel', exact: true }).click();
  await page.getByText('Could not update: Subscription write could not be verified', { exact: true }).waitFor();
  await tr.getByText('active', { exact: true }).waitFor();
  returnEmpty = false;
  await tr.getByRole('button', { name: 'Pause', exact: true }).click();
  await tr.getByText('paused', { exact: true }).waitFor();
  assert.equal((await db.query('SELECT status FROM subscriptions')).rows[0].status, 'paused');
  await tr.getByRole('button', { name: 'Cancel', exact: true }).click();
  await tr.getByText('cancelled', { exact: true }).waitFor();
  assert.equal((await db.query('SELECT status FROM subscriptions')).rows[0].status, 'cancelled');
  // The table policy must not permit mutating another owner's subscription.
  assert.equal((await db.query('UPDATE subscriptions SET status=$1 WHERE id=$2 RETURNING id', ['cancelled', foreignId])).rows.length, 0);
  await page.getByText('Switch fixture to restricted').click();
  assert.equal(await page.getByRole('button', { name: 'Add subscription' }).count(), 0);
  assert.equal(await tr.getByRole('button', { name: 'Activate' }).count(), 0);
  console.log('PASS: real subscription UI + local SQL RLS; failed insert/update and no-row acknowledgement do not change local data, exact amount/currency/renewal persisted, pause/cancel confirmed, restricted and cross-owner blocked.');
} finally {
  await browser?.close();
  await server.close();
  await db.close();
}
