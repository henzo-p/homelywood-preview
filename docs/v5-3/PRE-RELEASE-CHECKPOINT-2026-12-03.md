# HOMELYWOOD — V5.3 checkpoint pre-release — 2026-12-03

## Decision
Functional acceptance checkpoint saved at owner's request. Not a production release. No new features. Preserve existing approved design and business rules. Bacco manual/independent, dine-in and Banco Veloce only; takeaway/delivery remain outside this release.

## Exact references
- Prior approved checkpoint: checkpoint/v5-3-approved-20261203, e87d37538c2433f0b7ee4d403e7f6b843667661f.
- Frozen tested frontend: 5c0078c1f2c013f27740c0ec12decaeac339d5bc, preview https://homelywood-staging-preview-9utr1v6ap-henzo-org.vercel.app. Acceptance database remains isolated. Do not copy test accounts or transactional data to production.
- Production remains on old consultation release; do not activate V5.3 database or frontend independently.
- Runtime report: docs/v5-3/runtime-acceptance-checkpoint-20261203.md; historical results supplemented by this checkpoint.

## Latest verified acceptance
- Owner confirmed simplified table checkout, no delivery/asporto/address/payment fields, optional name and notes.
- Database verified anonymous guest requests before approval, approved orders routed to Kitchen, rejected request did not create an order or affect bill.
- Recovered staff invitation after missing server-only privileges in isolated branch. Existing staff account activated with 4 areas, 10 operations, no Admin/Manager; real login and confirmed email verified.
- Final real ordinary waiter approval: request EUR 6.50, order 8, role waiter, is_admin=false, is_manager=false, department kitchen, received. No pending request from that test remains to approve. UI role checks reported by owner, not independently automated.
- Earlier actual table and counter tests: partial and Roman payment, cover calculation, separate Kitchen/Bar, closure, no cover at Banco. See preceding report for values and limitations.
- Destination database cleanup: owner authorized removal of three explicitly identified test sessions 13/3/7. Removed 3 orders and 1 simulated EUR 25 payment; full related rows retained in restricted private archive batch v53-20261203-confirmed-test-tables-13-3-7. Recheck: 0 open sessions, 0 active orders, 1 archived batch. Catalog and staff untouched. This is a targeted archive, not a full database backup.

## Candidate migration manifest (ordered)
Git blob identifiers below identify exact candidate file contents. First 16 are functional candidates; 17-18 were isolated-branch parity corrections: inspect destination state before applying, since original staging already had equivalent split catalog policies and server grants. Do not blindly replay branch-specific bootstrap or grant migrations.

1. `docs/v5-3/dine-in-candidate.sql` — Git blob `6ed98d37b2f13784b879a8440800b92f459ed5ef`
2. `docs/v5-3/qr-guards-candidate.sql` — Git blob `9ae51d1e2c909c8dd64d3485023a6938d1e9f6d1`
3. `docs/v5-3/checkout-freeze-candidate.sql` — Git blob `d21990be282de3a3659626224816c8c7fc2e1348`
4. `docs/v5-3/cash-detail-candidate.sql` — Git blob `32c0ea2c555f5c49e4e2b4e6f5b31dd82fe8294b`
5. `docs/v5-3/qr-admin-candidate.sql` — Git blob `c54d4b05e4472a36607bc75f95f50fbd7a229d7b`
6. `docs/v5-3/catalog-parity-candidate.sql` — Git blob `b6a9c7e0ed659ce619ba264209bdb4052ffc8777`
7. `docs/v5-3/department-routing-foundation-candidate.sql` — Git blob `034795f3d1686a85af9e4bb15ccc9489b5f3fdcb`
8. `docs/v5-3/department-operations-candidate.sql` — Git blob `762836b867f67a8278307cf7eb50aae3948793b0`
9. `docs/v5-3/counter-account-candidate.sql` — Git blob `011d6578c61dc16f80b9655255fec2dc08053d23`
10. `docs/v5-3/waiter-multiarea-candidate.sql` — Git blob `19d13c63e573619b06bd6baf1a1deca2b32ff52b`
11. `docs/v5-3/bar-permissions-candidate.sql` — Git blob `6a900e94c13d7bf4977f30b6ff5f308d99f759ca`
12. `docs/v5-3/counter-permission-candidate.sql` — Git blob `d3612ab75e22e7f97a16d9d718548ee320f31d8a`
13. `docs/v5-3/management-parity-candidate.sql` — Git blob `11109251d0da9f434ddf382105dc73d13da47471`
14. `docs/v5-3/roman-freeze-candidate.sql` — Git blob `5acfd80781d7512131f761cdbda59ff618830638`
15. `docs/v5-3/quick-beverage-candidate.sql` — Git blob `d9968d245ec8eea6517cc8528aae9f2f62b17ebb`
16. `docs/v5-3/default-table-covers-candidate.sql` — Git blob `36e34d11368b99c27a1d22f5f8937798b3e1dabc`
17. `docs/v5-3/public-catalog-visibility-candidate.sql` — Git blob `b37b362772faa308e4f096722a2c8a9d0e6194a3`
18. `docs/v5-3/staff-provisioning-server-grants-candidate.sql` — Git blob `007aef9b6a87cff74e6f45648fbe6c426b8f004a`

## Release prerequisites still outstanding
- Full restorable destination backup and verified recovery/rollback procedure; no new DB schema migration authorized by this save action.
- Verify source candidate and live frontend parity, domain/auth URL configuration, Edge Function CORS + invite redirect; preserve existing users, catalog, and historical records. Domain homelywood.app not attached to current project as last checked.
- Prepare coordinated release, quiesce old writes, verify current prerequisites and exact candidate migrations before deploying; no blanket merge of isolated test branch.
- Recheck actual final-domain QR on phone; test real ordinary staff operations and denied access, clean invitation after fix, payment retry/lost response and multi-device concurrency. Current acceptance supports core flow, not blanket production certification.
- No fiscal automation, no online payments, no delivery or takeaway activation.
