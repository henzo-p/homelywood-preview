# Catalog isolated SQL integration result — 2026-12-04
Environment: catalog-engine-test, gtodvpfunkqdggltiknf, parent production osilbdyogneeeaeaudns. Explicit branch guard checked before mutations. Base compute $0.01344/h; branch retained for next integration phase.
Automatic branch migrations FAILED. Catalog subset reconstructed: missing private schema and GOLD option resolver, variants 3401/3402, six direct links, product availability/display-price parity. No real user/order/session copied. Full operational schema NOT restored; Sala payment/session-order tables missing.
Installed only on isolated project:
- catalog_test_restore_gold_resolver
- catalog_candidate_foundation_test_only
- catalog_candidate_manager_transactions_test_only
Executed repository candidate-integration-test.sql with explicit isolated marker. Actual output: PASS: GOLD regression, roles, collisions, prices, revisions, audit, exclusions, drafts, translations.
Verified exact baseline options equality within test (2786), rollback restored 95 products, 12 categories, 182 variants, 2786 associations, 0 users/orders/customer orders/sessions/audit/overlay rules/overrides, revision 0. Production read-only query confirmed 95/12/182 and candidate schema/RPC absent. No production mutation or promotion. Latest Vercel deployment inspection returned 403; previous GOLD confirmation remains last verified deploy.
Remaining gates: full isolated operational schema, concurrent legacy saves, public/staff catalog readers and quote validation, manager UI real persistence, browser regression, publication and routing guards, security advisor, controlled release approval. No live release.
