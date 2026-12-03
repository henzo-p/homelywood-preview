# V5.3 — Integration release gate (2026-12-03)
Status: NO-GO for production until runtime gates pass. Candidate only.
Baseline: 5171eb2e893ac0443f8c635f557792f298b37745. Comparison before this audit: 23 commits ahead, 0 behind, 16 changed files. Public menu/index, account, workspace and approved graphic assets unchanged. No production deployment or database migration.
 
## Fixes during integration audit
- Counter creation would conflict with QR auto-issuance trigger: the existing AFTER INSERT issued a token for every session, while the counter guard rejects any token. Fixed in counter-account-candidate.sql (87c2edbf5be2634aeb5ce0ce8c2671cbd6e58097) by restricting issuance to physical table sessions.
- Manager now distinguishes open physical tables and open counter sessions; receipt totals remain on the common ledger. SQL candidate and manager UI updated.
- Admin preset now includes explicit Bar/Counter operations. Server invitation function v9 had no Bar allowlist; exact v9 source saved and candidate prepared to enforce uniform waiter profile server-side (8c3cb076de72795b4029f1c6aaada5c945765181). Candidate is NOT deployed. Verify invitation/profile lifecycle and domain callback before release.
- Existing cancellation policy and elevated refunds remain restricted; no automatic widening to Admin or Kitchen write access.

## Checks performed
- JavaScript parser: PASS 9/9 files (index, account, workspace, Sala, Kitchen, Cash, Manager, Admin, navigation). This is syntax only, not a browser test.
- Read-only SQL rule matrix: all 16 mixed department state combinations pass (least advanced department), 4/4 QR routing cases, 3/3 basic counter allocation balances. These are isolated rule expressions, not execution of candidate RPCs/triggers.
- Earlier baseline 86 grouped rollback SQL checks are historical results, not full current integration evidence.
- Shared database osilbdyogneeeaeaudns: zero public hw53 RPCs and zero development branches at audit. Candidate dependencies NOT active; do not activate piecemeal. Old test orders left unchanged by owner permission. No isolated DB available from current resources.

## Coordinated candidate order
1. Snapshot exact DB schema, grants, existing rows and edge functions; verify restorable release and freeze writes on old UI. Existing test orders may be disposed of only within explicitly coordinated test-data cleanup; no bulk delete of unknown rows.
2. dine-in-candidate.sql
3. qr-guards-candidate.sql
4. checkout-freeze-candidate.sql
5. cash-detail-candidate.sql
6. qr-admin-candidate.sql
7. catalog-parity-candidate.sql
8. department-routing-foundation-candidate.sql (requires no active dine-in preparation orders)
9. department-operations-candidate.sql
10. counter-account-candidate.sql (includes QR trigger fix)
11. waiter-multiarea-candidate.sql
12. bar-permissions-candidate.sql
13. counter-permission-candidate.sql
14. management-parity-candidate.sql (requires session_kind)
15. Compatible Admin edge function + matching frontends; verify server permissions and onboarding. Never deploy incompatible UI or DB separately as live.
Candidate order is proposed and not runtime-certified. No complete rollback exists yet for new departments/counter once used; do not delete real sales data. Confirm migration filenames and statement dependencies against repository.

## Mandatory acceptance before full release
- QR print/domain/phone; customer optional account; customer order only after physical Sala approval; price/options parity; stale/invalid request; one receipt; correct covers.
- Mixed/food-only/drink-only; Bar and Kitchen independent statuses and authorization; old status path blocked; cancellation and close after both ready; no closed queue; loss/retry and concurrent devices.
- Counter: two simultaneous independent sales, zero cover, no QR, exact real catalog pricing and variants, create idempotency, definitive failure recovery, lost response/reload, existing reserve/confirm, partial + full payment, terminal close, audit, manager totals; no double incasso.
- Personal login, multi-area permissions, admin onboarding, no unauthorized refunds or kitchen update by waiter; read-only Kitchen.
- Roman split: current freeze candidate explicitly blocks active Roman plan; must adapt and test to meet approved full V5.3 baseline. Do not silently drop it.
- Approved seasonal beverage products and prices still absent in staging. 450 original imported beverage rows all inactive/unavailable; no blanket enable.
- Shared PIN authentication not implemented: personal logins only for initial controlled service; no common write account.
- Actual browser/mobile cross-device service rehearsal and complete rollback verification outstanding.
- Bacco manual only; delivery isolated; takeaway not enabled.

## Release decision
No full V5.3 GO. If opening before full tests, use verified existing production consultation/staff and manual Bacco for orders/incassi; do not advertise untested V5.3 as operational. A reduced operational release is a separate explicit decision, not a silent regression of approved scope.
