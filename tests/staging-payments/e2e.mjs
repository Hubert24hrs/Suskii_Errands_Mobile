// End-to-end money test against a deployed Supabase environment (staging), one run per country.
// It drives the real deployed RPCs and Edge Functions: request → offer → accept → start_payment →
// payments-client checkout → a signed gateway webhook → held → job done → confirmed → earnings
// recognised → payout to the provider's account, then a second job that is cancelled and refunded.
//
// With PROVIDER=console (default) the gateway is the built-in test provider and the "customer paid"
// webhook is signed here; with PROVIDER=flutterwave the run stops at the checkout link, which a
// person pays with Flutterwave's test card.
//
// Env: SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (never printed),
//      CONSOLE_WEBHOOK_SECRET (default "console-secret"), COUNTRIES (default "NG,RW").
// The SQL steps it cannot do over PostgREST (moving the dispute window, running a sweep now
// rather than waiting for cron) go through SQL_RUNNER, a command that takes one SQL string.
// Run it with the wrapper that fetches the keys (never commit them): see tests/staging-payments/README.md.

import { createClient } from '@supabase/supabase-js';
import { createHmac, randomUUID } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const URL_ = process.env.SUPABASE_URL;
const ANON = process.env.SUPABASE_ANON_KEY;
const SERVICE = process.env.SUPABASE_SERVICE_ROLE_KEY;
const WEBHOOK_SECRET = process.env.CONSOLE_WEBHOOK_SECRET ?? 'console-secret';
const SQL_RUNNER = process.env.SQL_RUNNER;
const COUNTRIES = (process.env.COUNTRIES ?? 'NG,RW').split(',');
const GATEWAY = process.env.PROVIDER ?? 'console';
// Flutterwave mode: the checkout link is written here for a person to pay in a browser.
const LINK_FILE = process.env.CHECKOUT_LINK_FILE;
if (!URL_ || !ANON || !SERVICE) throw new Error('SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are required');

const PASSWORD = `E2e-${randomUUID()}`;
const run = Date.now().toString(36);
const key = () => randomUUID();
const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const service = createClient(URL_, SERVICE, opts);

const COUNTRY = {
  NG: { currency: 'NGN', exp: 2, lat: 6.5095, lng: 3.3711, place: 'Yaba market', price: 500000,
        account: { rail: 'bank', code: '058', name: 'GTBank', number: '0123456781' } },
  RW: { currency: 'RWF', exp: 0, lat: -1.9441, lng: 30.0619, place: 'Kimironko market', price: 5000,
        account: { rail: 'mobile_money', code: 'MTN', name: 'MTN MoMo', number: '0788123456' } },
};

let failures = 0;
const results = [];
function check(label, ok, detail = '') {
  results.push({ label, ok });
  if (!ok) failures += 1;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}${detail ? `  (${detail})` : ''}`);
}
async function must(label, p) {
  const { data, error } = await p;
  if (error) throw new Error(`${label}: ${JSON.stringify(error)}`);
  return data;
}
const fmt = (minor, c) => (minor / 10 ** COUNTRY[c].exp).toFixed(COUNTRY[c].exp) + ' ' + COUNTRY[c].currency;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
function sql(statement) {
  if (!SQL_RUNNER) throw new Error('SQL_RUNNER is required for this step');
  return execFileSync('bash', [SQL_RUNNER, '--rw', statement], { encoding: 'utf8' });
}

async function user(cc, role) {
  const email = `e2e-flw-${cc.toLowerCase()}-${role}-${run}@suskii.test`;
  const created = await service.auth.admin.createUser({
    email, password: PASSWORD, email_confirm: true,
    user_metadata: { country_code: cc, language: 'en' },
  });
  if (created.error) throw new Error(`createUser ${email}: ${created.error.message}`);
  const id = created.data.user.id;
  await must('profile', service.from('profiles').update({
    display_name: `${role} ${cc} ${run}`, country_code: cc,
    customer_verification: 'verified', ...(role === 'provider' ? { provider_verification: 'verified' } : {}),
  }).eq('user_id', id));
  if (role === 'provider') await must('provider_profiles', service.from('provider_profiles').insert({ user_id: id }));
  const c = createClient(URL_, ANON, opts);
  await must('signIn', c.auth.signInWithPassword({ email, password: PASSWORD }));
  return { id, c };
}

async function callClient(c, body) {
  const { data: s } = await c.auth.getSession();
  const res = await fetch(`${URL_}/functions/v1/payments-client`, {
    method: 'POST',
    headers: { authorization: `Bearer ${s.session.access_token}`, apikey: ANON, 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

async function webhook(payload) {
  const raw = JSON.stringify(payload);
  const sig = createHmac('sha256', WEBHOOK_SECRET).update(raw).digest('hex');
  const res = await fetch(`${URL_}/functions/v1/payments-webhook/console`, {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-console-signature': sig }, body: raw,
  });
  return res.status;
}

async function agreedJob(cc, customer, provider, tag) {
  const k = COUNTRY[cc];
  const requestId = String(await must('create_request', customer.c.rpc('create_request', {
    p_idempotency_key: key(), p_category_key: 'personal_assistance',
    p_description: `E2E ${cc} ${tag} ${run}`, p_pickup_label: k.place, p_pickup_lat: k.lat, p_pickup_lng: k.lng,
  })));
  await must('publish', customer.c.rpc('publish_request', { p_request_id: requestId, p_idempotency_key: key() }));
  const offerId = String(await must('offer', provider.c.rpc('create_offer', {
    p_idempotency_key: key(), p_request_id: requestId, p_amount_minor: k.price,
  })));
  await must('accept', customer.c.rpc('accept_offer', { p_idempotency_key: key(), p_offer_id: offerId }));
  const started = await must('start_payment', customer.c.rpc('start_payment', {
    p_idempotency_key: key(), p_request_id: requestId,
  }));
  return { requestId, paymentId: started[0].payment_id };
}

async function pay(cc, customer, job) {
  const k = COUNTRY[cc];
  const checkout = await callClient(customer.c, { action: 'checkout', payment_id: job.paymentId });
  check(`${cc}: payments-client returns a checkout link`, checkout.status === 200 && !!checkout.body?.checkout_url,
    `HTTP ${checkout.status} ${checkout.body?.error?.code ?? ''}`);
  const pay = await must('payment', service.from('payments')
    .select('status, amount_minor, currency, gateway, gateway_reference').eq('id', job.paymentId).single());
  // The agreed price plus the customer's 5% service charge (20261208120100).
  const charge = k.price + Math.round((k.price * 500) / 10000);
  check(`${cc}: the charge is in ${k.currency} for the agreed price plus the 5% service charge`,
    pay.amount_minor === charge && pay.currency === k.currency,
    `${fmt(pay.amount_minor, cc)} via ${pay.gateway}`);

  if (GATEWAY === 'flutterwave') return await payByHand(cc, customer, job, checkout.body?.checkout_url);

  // A forged webhook is refused.
  const forged = JSON.stringify({ event_id: `forged-${run}`, kind: 'charge.succeeded', reference: pay.gateway_reference,
    amount_minor: pay.amount_minor, currency: k.currency });
  const forgedRes = await fetch(`${URL_}/functions/v1/payments-webhook/console`, {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-console-signature': 'deadbeef' }, body: forged,
  });
  // Acknowledged (so the sender stops retrying) but acted on in no way: the payment stays unpaid.
  const afterForged = await must('payment', service.from('payments').select('status').eq('id', job.paymentId).single());
  check(`${cc}: a webhook with a bad signature changes nothing`, afterForged.status === 'pending',
    `HTTP ${forgedRes.status}, payment ${afterForged.status}`);

  const fee = Math.round(k.price * 0.014);
  const status = await webhook({ event_id: `evt-${job.paymentId}`, kind: 'charge.succeeded',
    reference: pay.gateway_reference, amount_minor: pay.amount_minor, currency: k.currency, fee_minor: fee });
  check(`${cc}: the signed "customer paid" webhook is accepted`, status === 200, `HTTP ${status}`);
  const again = await webhook({ event_id: `evt-${job.paymentId}`, kind: 'charge.succeeded',
    reference: pay.gateway_reference, amount_minor: pay.amount_minor, currency: k.currency, fee_minor: fee });
  check(`${cc}: the same webhook delivered twice is harmless`, again === 200, `HTTP ${again}`);

  const after = await must('payment', service.from('payments').select('status').eq('id', job.paymentId).single());
  check(`${cc}: the payment is held`, after.status === 'held', after.status);
  const verify = await callClient(customer.c, { action: 'verify', payment_id: job.paymentId });
  check(`${cc}: the customer's return-from-checkout check says held`, verify.body?.status === 'held',
    `HTTP ${verify.status} ${JSON.stringify(verify.body)}`);
  return fee;
}

// The customer pays on Flutterwave's own page (test mode); Flutterwave's signed webhook, not this
// script, moves the payment to held. Waits up to 15 minutes.
async function payByHand(cc, customer, job, url) {
  check(`${cc}: the checkout is Flutterwave's`, /flutterwave/i.test(url ?? ''), (url ?? '').split('?')[0]);
  if (LINK_FILE) writeFileSync(LINK_FILE, url ?? '');
  console.log(`      waiting for the payment on Flutterwave's page${LINK_FILE ? ' (link written to CHECKOUT_LINK_FILE)' : ''}`);
  let status = 'pending';
  for (let i = 0; i < 90 && status !== 'held'; i++) {
    await sleep(10000);
    status = (await must('payment', service.from('payments').select('status').eq('id', job.paymentId).single())).status;
  }
  check(`${cc}: Flutterwave's webhook moved the payment to held`, status === 'held', status);
  const verify = await callClient(customer.c, { action: 'verify', payment_id: job.paymentId });
  check(`${cc}: the customer's return-from-checkout check says held`, verify.body?.status === 'held',
    `HTTP ${verify.status} ${JSON.stringify(verify.body)}`);
  const row = await must('payment', service.from('payments').select('amount_minor, currency, gateway, method').eq('id', job.paymentId).single());
  check(`${cc}: charged ${fmt(row.amount_minor, cc)} via ${row.gateway}`, row.gateway === 'flutterwave', row.method ?? '');
  return null;
}

async function runCountry(cc) {
  const k = COUNTRY[cc];
  console.log(`\n=== ${cc} (${k.currency}) ===`);
  const customer = await user(cc, 'customer');
  const provider = await user(cc, 'provider');

  // The provider's payout account, typed in plain and sealed by the database.
  const inst = await callClient(provider.c, { action: 'institutions', country_code: cc });
  check(`${cc}: payout institutions listed`, inst.status === 200 && Array.isArray(inst.body?.institutions) && inst.body.institutions.length > 0,
    `HTTP ${inst.status}, ${inst.body?.institutions?.length ?? 0} institutions`);
  const accountId = await must('add_payout_account', provider.c.rpc('add_payout_account', {
    p_idempotency_key: key(), p_rail: k.account.rail, p_institution_code: k.account.code,
    p_institution_name: k.account.name, p_account_number: k.account.number,
    p_holder_name: `Provider ${cc} ${run}`, p_make_default: true,
  }));
  const acct = await must('payout_accounts', provider.c.from('payout_accounts')
    .select('id, account_masked, is_default').eq('id', accountId).single());
  check(`${cc}: the account is stored masked`, !!acct.account_masked && !acct.account_masked.includes(k.account.number.slice(0, 6)),
    acct.account_masked);
  const leak = await provider.c.from('payout_accounts').select('account_ciphertext').eq('id', accountId);
  check(`${cc}: the sealed number is not readable by its owner`, !!leak.error, leak.error?.code ?? 'readable!');

  // Job 1: paid, done, confirmed, settled, paid out.
  const job = await agreedJob(cc, customer, provider, 'job');
  const jobRow = await must('job', service.from('jobs').select('commission_minor, net_minor').eq('request_id', job.requestId).single());
  check(`${cc}: commission is exactly 10%`, jobRow.commission_minor === k.price / 10, fmt(jobRow.commission_minor, cc));
  check(`${cc}: the provider's share is exactly 90%`, jobRow.net_minor === (k.price * 9) / 10, fmt(jobRow.net_minor, cc));
  const fee = await pay(cc, customer, job);
  const feeRow = await must('job', service.from('jobs').select('actual_gateway_fee_minor').eq('request_id', job.requestId).single());
  check(`${cc}: the gateway fee is not taken from the provider`, feeRow.actual_gateway_fee_minor === 0,
    `fee ${fmt(fee, cc)} carried by Suskii`);

  for (const target of ['en_route', 'arrived', 'in_progress', 'completed_by_provider']) {
    if (target === 'in_progress') {
      // The customer reads the pickup PIN to the provider, who enters it.
      const pin = await must('reveal_job_pin', customer.c.rpc('reveal_job_pin', { p_request_id: job.requestId, p_kind: 'pickup' }));
      const v = await provider.c.rpc('verify_pin', { p_idempotency_key: key(), p_request_id: job.requestId, p_pin: pin, p_kind: 'pickup' });
      // A verified pickup PIN is what starts the job: in_progress is not one of set_job_status's targets.
      check(`${cc}: the customer's pickup PIN starts the job`, !v.error && v.data?.status === 'in_progress',
        v.error ? JSON.stringify(v.error) : JSON.stringify(v.data));
      continue;
    }
    const r = await provider.c.rpc('set_job_status', { p_idempotency_key: key(), p_request_id: job.requestId,
      p_target: target, p_reason_code: null, p_lat: k.lat, p_lng: k.lng });
    if (r.error) { check(`${cc}: provider moves the job to ${target}`, false, JSON.stringify(r.error)); break; }
  }
  const confirm = await customer.c.rpc('confirm_completion', { p_idempotency_key: key(), p_request_id: job.requestId });
  check(`${cc}: the customer confirms completion`, !confirm.error, confirm.error ? JSON.stringify(confirm.error) : '');

  // The dispute window is days long; move this job's confirmation back and run the sweeps now.
  sql(`UPDATE public.jobs SET confirmed_at = now() - interval '30 days' WHERE request_id = '${job.requestId}'`);
  console.log('      recognise_due_earnings:', sql('SELECT private.recognise_due_earnings() AS n').replace(/\s+/g, ' ').slice(0, 60));
  sql(`SELECT private.record_payout_account_check('${accountId}', true, 'PROVIDER ${cc}', '${cc === 'NG' ? 'matched' : 'not_available'}')`);
  console.log('      pay_out_settled_jobs:', sql('SELECT private.pay_out_settled_jobs() AS n').replace(/\s+/g, ' ').slice(0, 60));
  const payout = await must('payouts', service.from('payouts').select('id, amount_minor, currency, status, gateway')
    .eq('request_id', job.requestId).maybeSingle());
  check(`${cc}: a payout of exactly 90% is created`, payout?.amount_minor === (k.price * 9) / 10,
    payout ? `${fmt(payout.amount_minor, cc)} ${payout.status} via ${payout.gateway}` : 'none');

  // The payments worker sends it (console provider) and records the result.
  if (payout) {
    let status = payout.status;
    for (let i = 0; i < 12 && !['succeeded', 'failed', 'reversed'].includes(status); i += 1) {
      await sleep(10000);
      status = (await must('payout', service.from('payouts').select('status').eq('id', payout.id).single())).status;
    }
    check(`${cc}: the transfer to the provider succeeds`, status === 'succeeded', status);
  }

  // Job 2: paid, then cancelled by the customer before the provider set out: the price comes
  // back and the 5% service charge is kept (ADR-0054).
  // The refund half pays a second job; by hand on Flutterwave that is a second checkout, so skip it.
  if (GATEWAY === 'flutterwave') return;
  const job2 = await agreedJob(cc, customer, provider, 'refund');
  await pay(cc, customer, job2);
  const cancel = await customer.c.rpc('cancel_job', { p_idempotency_key: key(), p_request_id: job2.requestId,
    p_reason_code: 'changed_mind' });
  check(`${cc}: the customer cancels the paid job`, !cancel.error, cancel.error ? JSON.stringify(cancel.error) : '');
  let refund = null;
  for (let i = 0; i < 12; i += 1) {
    refund = await must('refunds', service.from('refunds').select('amount_minor, status').eq('payment_id', job2.paymentId).maybeSingle());
    if (refund && ['succeeded', 'failed'].includes(refund.status)) break;
    await sleep(10000);
  }
  check(`${cc}: the customer is refunded the price`, refund?.amount_minor === k.price && refund?.status === 'succeeded',
    refund ? `${fmt(refund.amount_minor, cc)} ${refund.status}` : 'none');

  const unbalanced = sql('SELECT count(*) AS n FROM ledger.unbalanced_transactions()');
  check(`${cc}: the ledger balances`, /"n":\s*0\b/.test(unbalanced), unbalanced.replace(/\s+/g, ' ').slice(0, 80));
}

for (const cc of COUNTRIES) {
  try { await runCountry(cc); } catch (e) { check(`${cc}: run completed`, false, e.message); }
}
console.log(`\n${results.length - failures} passed, ${failures} failed`);
process.exit(failures ? 1 : 0);
