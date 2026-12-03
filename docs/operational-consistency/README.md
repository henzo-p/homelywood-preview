# Operational consistency candidate

- Base: 6cc7ff0ae26c5902401bc4ceb91178fbe5c33749; cash layout correction retained.
- Close: lock session and linked orders, validate server bill, complete ready orders and log each transition in same transaction.
- Kitchen: serialize linked order status with session; prohibit status changes on closed sessions and cancellation after any recorded payment. No automatic refunds.
- Keep legacy order payment_status untouched: sala_bill explicitly treats non-unpaid as legacy payment reconciliation issue. Use sala_payments and sala_closure_audit for accounting; do not infer fiscal receipts.
- Existing historical closed orders require separate validated repair, not a bulk status update.
- Candidate SQL must pass rollback regression tests and be reviewed before production activation. No changes to Bacco or payment providers.
