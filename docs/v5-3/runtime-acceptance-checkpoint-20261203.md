# V5.3 — Runtime acceptance checkpoint (2026-12-03)
Decision: NO-GO for unqualified production rollout; continue controlled acceptance.
Approved checkpoint remains unchanged: e87d37538c2433f0b7ee4d403e7f6b843667661f.
Isolated database: szteaeceblbxplnpnrpt. Preview: https://homelywood-staging-preview-9utr1v6ap-henzo-org.vercel.app (5c0078c1f2c013f27740c0ec12decaeac339d5bc). No production writes.

## Observed runtime evidence
- Admin browser login and workspace confirmed by owner. Test tables 10 and 11 and counter account completed: mixed preparation, partial payments, Roman shares, exact cents and closure observed in DB. Table 10 historical cover omission fixed separately by default-table-covers-candidate.sql; table 11 2 covers EUR 3, total EUR 17, paid 5.01 + 6.00 + 5.99. Counter zero cover, EUR 16.50 paid 5.50 cash + 11.00 POS.
- Table 12 closed QR blocked by owner observation; open QR customer join and menu recovered. Public catalog policy fix 60435d9fd0eb0c2b61bac46f016efd7b9453b3a1 restores independent anonymous/public policies, no manager privilege granted. 94 published products, 12 active categories, 180 variants. Original staging already had equivalent split policies; check before applying (do not blindly drop non-existent policies).
- Guest QR requests two EUR 14.50 with BBQ/pesto extras; zero orders before approval. Admin approved both, orders 5/6 Kitchen only. Third EUR 6.50 rejected with reason non disp, no order, consumption EUR 29 plus EUR 3 covers. Two later requests pending EUR 5 and EUR 6.50. Checkout simplified (optional name stored in notes, no delivery/payment fields, local request summary) preview owner confirmed. No cross-origin local history migration.
- Invite failed after successful email creation because isolated branch lacked service_role table grants. Candidate c7f8ad976d498c8f6352758b33c6811776c4cee4 applied only to isolated DB; recovered specific existing invitation, configured uniform waiter permissions and audit. Confirmed email and real login, 4 areas, 10 operations, no admin/manager. Owner confirmed UI broadly; Kitchen read-only and actual waiter approval not independently confirmed. Repeat new staff invite after grant fix still required. Original staging has server grants already; no blanket grant expansion needed.
- Owner has approved UI and basic runtime behavior, not all release gates.

## Remaining
- Verify actual waiter approval (two pending requests still present), Kitchen read-only visibility and denied update, real non-admin cash/bar transaction and access restrictions. Repeat ordinary staff invitation after fix; align final-domain callback and CORS.
- Verify payment lost-response recovery, duplicate submission, concurrent devices and final-domain phone QR; no real payments on test.
- Original staging read-only check shows open tables 13 (EUR 23 consumption, no payments), 3 (EUR 38 consumption, EUR 25 recorded payments), 7 (empty, 6 covers). No modifications; reconcile before migrating. Do not delete, cancel or settle without explicit classification/authorization. Department foundation needs no active preparation orders.
- Preserve exact backup and rollback, confirm migration prerequisites, deploy matching candidate DB + UI under controlled cutover; verify homelywood.app domain and staff onboarding. Delivery/takeaway remain isolated; Bacco manual only. No production go-live yet.
