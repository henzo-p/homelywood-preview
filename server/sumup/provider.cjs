"use strict";

// Server-side only. Not a public route. The caller must pass a quote persisted
// and validated by Homelywood, never the cart total supplied by a browser.
const API = "https://api.sumup.com/v0.1/checkouts";
const CHECKOUT_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const REF = /^hw-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const STATES = new Set(["PENDING", "FAILED", "PAID", "EXPIRED"]);

function fail(code) {
  const err = new Error(code);
  err.code = code;
  throw err;
}
function cents(value) {
  // Avoid accepting loosely coerced, rounded, or non-numeric provider values.
  if (typeof value !== "number" || !Number.isFinite(value)) fail("INVALID_PROVIDER_AMOUNT");
  const scaled = value * 100;
  const rounded = Math.round(scaled);
  if (!Number.isSafeInteger(rounded) || Math.abs(scaled - rounded) > 0.000001 ||
      rounded <= 0) fail("INVALID_PROVIDER_AMOUNT");
  return rounded;
}
function validateAttempt(a) {
  if (!a || !REF.test(a.reference || "") || !Number.isSafeInteger(a.amountCents) ||
      a.amountCents <= 0 || a.currency !== "EUR") fail("INVALID_TRUSTED_ATTEMPT");
}
function endpoint(origin, path) {
  return new URL(path, origin).href;
}
function hostedUrl(value) {
  let url;
  try { url = new URL(value); } catch { fail("INVALID_HOSTED_URL"); }
  if (url.origin !== "https://checkout.sumup.com" || url.username || url.password ||
      !url.pathname.startsWith("/pay/")) fail("INVALID_HOSTED_URL");
  return url.href;
}

function provider({ apiKey, merchantCode, callbackOrigin, enabled = false,
                    fetchImpl = globalThis.fetch, timeoutMs = 10000 }) {
  if (enabled !== true) fail("SUMUP_DISABLED");
  if (typeof apiKey !== "string" || !apiKey.trim() || typeof merchantCode !== "string" ||
      !merchantCode.trim()) fail("SUMUP_NOT_CONFIGURED");
  let origin;
  try { origin = new URL(callbackOrigin); } catch { fail("INVALID_CALLBACK_ORIGIN"); }
  if (origin.protocol !== "https:" || origin.username || origin.password ||
      origin.pathname !== "/" || origin.search || origin.hash) fail("INVALID_CALLBACK_ORIGIN");
  async function request(url, method, data) {
    let resp;
    try {
      resp = await fetchImpl(url, {
        method, redirect: "error", cache: "no-store",
        headers: { Authorization: "Bearer " + apiKey, Accept: "application/json",
          ...(data ? { "Content-Type": "application/json" } : {}) },
        ...(data ? { body: JSON.stringify(data) } : {}),
        signal: AbortSignal.timeout(timeoutMs)
      });
    } catch { fail("SUMUP_OUTCOME_UNKNOWN"); }
    // Never log provider payload or credentials through public endpoints.
    if (!resp.ok) fail("SUMUP_HTTP_" + resp.status);
    try { return await resp.json(); } catch { fail("SUMUP_INVALID_RESPONSE"); }
  }
  function inspect(raw, a, expectedId) {
    validateAttempt(a);
    if (!raw || !CHECKOUT_ID.test(raw.id || "") ||
        (expectedId && raw.id !== expectedId) ||
        raw.checkout_reference !== a.reference ||
        raw.merchant_code !== merchantCode || raw.currency !== "EUR" ||
        cents(raw.amount) !== a.amountCents || !STATES.has(raw.status))
      fail("SUMUP_CHECKOUT_MISMATCH");
    const result = { id: raw.id, reference: a.reference, amountCents: a.amountCents,
      currency: "EUR", state: raw.status };
    // A provider PAID response must also identify a single successful transaction.
    // Tip-enabled or ambiguous transactions require reconciliation, not auto-release.
    if (raw.status === "PAID") {
      const successes = Array.isArray(raw.transactions)
        ? raw.transactions.filter(t => t && t.status === "SUCCESSFUL") : [];
      if (successes.length !== 1) fail("SUMUP_TRANSACTION_REVIEW");
      const t = successes[0];
      if (!CHECKOUT_ID.test(t.id || "") || t.merchant_code !== merchantCode ||
          t.currency !== "EUR" || cents(t.amount) !== a.amountCents ||
          (raw.transaction_id && t.id !== raw.transaction_id) ||
          (raw.transaction_code && raw.transaction_code !== t.transaction_code))
        fail("SUMUP_TRANSACTION_REVIEW");
      result.transactionId = t.id;
      result.transactionCode = t.transaction_code || null;
    }
    return Object.freeze(result);
  }
  return Object.freeze({
    async create(a) {
      validateAttempt(a);
      // The reference MUST already have a durable unique reservation.
      // No automatic POST retry on timeout; recover with findByReference first.
      const raw = await request(API, "POST", {
        checkout_reference: a.reference, amount: a.amountCents / 100, currency: "EUR",
        merchant_code: merchantCode, description: "Homelywood",
        hosted_checkout: { enabled: true },
        redirect_url: endpoint(origin, "/payment-return.html"),
        return_url: endpoint(origin, "/api/sumup-webhook")
      });
      const result = inspect(raw, a);
      if (result.state !== "PENDING") fail("SUMUP_CREATE_REVIEW");
      return Object.freeze({ ...result, hostedUrl: hostedUrl(raw.hosted_checkout_url) });
    },
    async verify(a, id) {
      validateAttempt(a);
      if (!CHECKOUT_ID.test(id || "")) fail("INVALID_CHECKOUT_ID");
      return inspect(await request(API + "/" + id, "GET"), a, id);
    },
    async findByReference(a) {
      validateAttempt(a);
      const query = new URL(API);
      query.searchParams.set("checkout_reference", a.reference);
      const found = await request(query.href, "GET");
      if (!Array.isArray(found) || found.length > 1) fail("SUMUP_REFERENCE_REVIEW");
      if (!found.length) return null;
      const item = inspect(found[0], a);
      return item.state === "PENDING" && found[0].hosted_checkout_url
        ? Object.freeze({ ...item, hostedUrl: hostedUrl(found[0].hosted_checkout_url) }) : item;
      // null does not authorize another POST after an uncertain earlier submission.
    }
  });
}
module.exports = { provider };
