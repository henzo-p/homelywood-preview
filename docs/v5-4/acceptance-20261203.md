# V5.4 — Technical acceptance, 3 December 2026

**Candidate runtime commit:** fc1e446d098a720c0fcdef41859a3c8f6b5103b3.
**Preview:** https://homelywood-staging-preview-nz4hr8173-henzo-org.vercel.app
**Production protected:** homelywood.app still points at dpl_C78atVmdSj3TCTGRUNufTPYGogis (V5.3); 40 production QR records; zero hw54 private functions in production; four existing open sessions preserved.
**Isolated DB:** szteaeceblbxplnpnrpt (not production); migration hw54_auto_close_candidate applied successfully, source blob 79a9f4dd132b2202a2549c180fdfb40f72ebc1eb. Parent branch shows historical MIGRATIONS_FAILED status while preview database ACTIVE_HEALTHY and SQL accessible; do not merge/rebase wholesale.

## Verified
- Ten relevant pre-change database function definitions and ACLs identical in isolated and production databases.
- New helper functions: 3/3 SECURITY INVOKER, owner postgres only; no EXECUTE for anon/authenticated/service_role; original protected entry points remain guarded.
- Security advisor: 0 ERROR, 2 WARN, 1 INFO; no new helper mentioned.
- Internal bill computation reconciles 4/4 existing isolated sessions against actual consumption, covers, payments and remaining totals.
- Nine preview pages HTTP 200; no production DB reference in page sources/responses, V5.4 test banner present. Eight inline scripts parsed without syntax errors. Eleven assets HTTP 200. Manager module loaded as module and body parsed successfully after removing its single static import solely for syntax compilation. Other three JS assets parsed successfully.
- Workspace mocked RPC acceptance: 9/9 (Sala, Cassa, Cucina, Manager, Admin, customer, missing operation, Bar without cash permission, management without manager role).
- Sala actual cart function isolated/mock DOM tests: 12/12 (total, person labels, send enable, quick-price action present, expand/collapse, increment/decrement, note, attribution, remove, empty send guard).
- Cassa actual controls function isolated/mock DOM tests: 11/11 (unpaid, partial, fully paid cashier, closed, manual exception, reconciliation, own reserve, another reserve, stale, Roman plan, no account).
- These 32 mocked checks are not authenticated browser end-to-end tests, and HTTP/syntax checks are not visual checks.
- QR labels/registry unchanged. Preview QR printing remains disabled.

## Release blockers
- Real non-admin account full settlement triggers exactly one automatic closure and audit, partial leaves session open; final Roman share; retry after lost confirmation; final ready after prepayment; transfer/request/reservation and inconsistent totals. No historical auto-closure/backfill. Counter intentionally retains manual closure until validated. Verify isolated branch only.
- Browser on actual iPhone/desktop: no zoom, keyboard/focus, touch targets, sticky send, variant notes and quick price; real navigation and access denials, multi-device synchronization, audio; recovery/invitation on new preview hostname. Staff guide is a candidate.
- Bar tile currently targets authorized shared Cassa page; pure Bar without cash view does not have an independent dashboard. Do not assign financial privileges merely to enable Bar. Decide separate view if needed.
- Auth recovery hardening candidate not included in this branch; no production auth redesign. No production deployment/migration until user approval, final backup and acceptance.
- Before a production release: replace isolated config and banners with reviewed production config in a separate release commit, verify domain/CSP/QR print, coordinate migration and frontend; don't merge the test branch wholesale.
