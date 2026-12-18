"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { provider } = require("./provider.cjs");
const ref = "hw-55e8ac62-47fb-404b-8225-42ef837c1de3";
const id = "32562a5a-4054-40d2-8ea4-b5a038ed1113";
const tx = "58ff2477-2e88-4c88-bbc1-4ad06772e1fa";
const attempt = { reference: ref, amountCents: 1650, currency: "EUR" };
const config = { enabled: true, apiKey: "test-placeholder", merchantCode: "TESTMERCHANT",
  callbackOrigin: "https://preview.example.test" };
const base = { id, checkout_reference: ref, merchant_code: config.merchantCode,
  amount: 16.50, currency: "EUR", status: "PENDING",
  hosted_checkout_url: "https://checkout.sumup.com/pay/" + id };
const successful = { ...base, status: "PAID", transaction_id: tx, transaction_code: "TESTTX",
  transactions: [{ id: tx, transaction_code: "TESTTX", merchant_code: config.merchantCode,
    amount: 16.50, currency: "EUR", status: "SUCCESSFUL" }] };
const build = (payload, inspect = () => {}) => provider({ ...config, fetchImpl: async (url, opts) => {
  inspect(url, opts); return { ok: true, json: async () => payload };
}});
test("feature disabled by default", () => assert.throws(() => provider({ ...config, enabled: false }), /SUMUP_DISABLED/));
test("create via server takes trusted cents, fixed merchant and trusted callback", async () => {
  const p = build(base, (url, opts) => {
    assert.equal(url, "https://api.sumup.com/v0.1/checkouts");
    const body = JSON.parse(opts.body);
    assert.deepEqual(body, { checkout_reference: ref, amount: 16.5, currency: "EUR",
      merchant_code: "TESTMERCHANT", description: "Homelywood",
      hosted_checkout: { enabled: true }, redirect_url: "https://preview.example.test/payment-return.html",
      return_url: "https://preview.example.test/api/sumup-webhook" });
    assert.equal(opts.redirect, "error");
  });
  const result = await p.create({ ...attempt, merchantCode: "attacker", redirect_url: "https://evil.test" });
  assert.equal(result.state, "PENDING");
  assert.equal(result.hostedUrl, base.hosted_checkout_url);
});
test("rejects fractional and invalid cents", async () => {
  for (const amountCents of [-1, 0, 1.5, NaN, "1650"])
    await assert.rejects(() => build(base).create({ ...attempt, amountCents }), /INVALID_TRUSTED_ATTEMPT/);
});
test("only successful provider result with matching transaction verifies as paid", async () => {
  const result = await build(successful).verify(attempt, id);
  assert.equal(result.state, "PAID");
  assert.equal(result.transactionId, tx);
});
for (const state of ["PENDING", "FAILED", "EXPIRED"]) {
  test(state + " never verifies as paid", async () => {
    const result = await build({ ...base, status: state }).verify(attempt, id);
    assert.equal(result.state, state); assert.equal(result.transactionId, undefined);
  });
}
for (const [field, value] of [["checkout_reference","wrong"], ["merchant_code","other"],
  ["amount", 16.51], ["currency", "USD"], ["id", tx], ["status","UNKNOWN"]]) {
  test("reject mismatch in " + field, async () => {
    await assert.rejects(() => build({ ...successful, [field]:value }).verify(attempt, id), /SUMUP_CHECKOUT_MISMATCH/);
  });
}
test("reject missing or multiple successful transaction records", async () => {
  for (const transactions of [[], [...successful.transactions, ...successful.transactions]])
    await assert.rejects(() => build({ ...successful, transactions }).verify(attempt, id), /SUMUP_TRANSACTION_REVIEW/);
});
test("reject changed transaction amount", async () => {
  await assert.rejects(() => build({ ...successful, transactions: [{ ...successful.transactions[0], amount: 17 }] }).verify(attempt,id), /SUMUP_TRANSACTION_REVIEW/);
});
test("reject deceptive redirect domain", async () => {
  await assert.rejects(() => build({ ...base, hosted_checkout_url: "https://checkout.sumup.com.evil.test/pay/123" }).create(attempt), /INVALID_HOSTED_URL/);
});
test("timeout is uncertain; no second POST", async () => {
  let calls = 0;
  const p = provider({ ...config, fetchImpl: async () => { calls++; throw Error("offline"); } });
  await assert.rejects(() => p.create(attempt), /SUMUP_OUTCOME_UNKNOWN/);
  assert.equal(calls, 1);
});
test("recover by unique persisted reference without new POST", async () => {
  const p = build([base], (url, opts) => {
    assert.equal(opts.method, "GET"); assert.equal(new URL(url).searchParams.get("checkout_reference"), ref);
  });
  assert.equal((await p.findByReference(attempt)).id, id);
  await assert.rejects(() => build([base, base]).findByReference(attempt), /SUMUP_REFERENCE_REVIEW/);
});
