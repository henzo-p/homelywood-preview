# Homelywood — Approval baseline and selective recovery audit

**Audit date:** 2026-12-02  
**Last valid user-approved checkpoint:** `2b0984886755f17a7253cc8590a70754309ac291`  
**Approved checkpoint branch:** `feature/customer-menu-v14-integrated-20261202`  
**Recovery workspace:** `recovery/integration-from-approved-baseline`  
**Production project/database:** out of scope; do not modify.

## 1. Binding approval rule

The SHA above is the latest valid approval explicitly confirmed by the user. It is the authoritative functional baseline. A later Git commit, successful Vercel deployment, merged PR, or deployment marked READY is evidence that code was built or published, not evidence that the user approved it.

All changes after this checkpoint must be treated as candidates. Recover only the useful parts that match the decisions recorded in the conversation. Preserve the approved baseline behavior and make changes additive where possible. Any behavior change against the baseline must be clearly identified and must not be silently substituted.

## 2. Baseline deployment evidence

Vercel project: `homelywood-staging-preview`  
Project ID: `prj_G7RVmuAIcYXVPKotykxUBXiG8OJN`  
Team: `Henzo-org`

The exact approved SHA has a READY Preview deployment:

- Commit: `2b0984886755f17a7253cc8590a70754309ac291`
- Preview: https://homelywood-staging-preview-odg2olhlx-henzo-org.vercel.app/
- Commit message: `Restore English secondary names across the full menu`

The deployment records show 42 READY deployments on `feature/customer-menu-v14-integrated-20261202`, including the multilingual-menu corrections leading into the approved SHA. The approved state includes the customer menu and its language/display work; do not replace its `index.html` with the older diverged Manager-branch copy.

## 3. Divergence and why a normal merge is unsafe

Comparison of approved SHA `2b09848` with Manager branch head `833985070658985b687cf78836d044d465e7842f`:

- Status: `diverged`
- Manager branch ahead: 28 commits
- Manager branch behind: 90 commits
- Merge base: `8a7198d9789e0e42631489812bea83595adbbd6f`

The Manager branch is not a continuation of the approved checkpoint. In particular:

- Approved-baseline `index.html`: 115,049 characters
- Manager-branch `index.html`: 67,032 characters

This is a strong indication that copying the Manager branch's full `index.html` would discard substantial approved work. Do not merge the branch wholesale and do not replace the approved customer-menu file with the old branch copy.

## 4. Manager branch deployment evidence

The Manager branch has 28 deployment records in the Vercel project:

- 26 READY
- 2 CANCELED
- Latest READY deployment for `833985070658985b687cf78836d044d465e7842f`:
  https://homelywood-staging-preview-ftwzwmfek-henzo-org.vercel.app/

This proves the code was deployed to Preview, not that it was approved.

## 5. Candidate components worth recovering selectively

The following work is technically relevant to the agreed Homelywood roadmap and should be evaluated as an additive integration from the approved baseline:

1. **Menu Manager UI** — `manager-menu-preview.html`, `assets/manager-menu.js`, `assets/manager-menu.css`. The table-oriented catalog editor, search/filtering, visible Bacco codes, per-product price/name overrides, publication state and category-level availability are useful. Preserve the approved customer menu and add a route/link from the existing Manager area rather than replacing the customer page.
2. **Availability by sale mode** — product overrides and category defaults for dine-in, takeaway and delivery. Keep server-side validation authoritative; customer UI filtering alone is not sufficient.
3. **Add-on management** — independent Homelywood add-on groups, price/active state, and category/product assignment. Check the relationship model against the actual staging schema and the existing Bacco variant rules before enabling writes.
4. **Audit and batch operations** — catalog audit trail, batch saves and atomic assignment procedures. Validate RLS, Manager/Admin authorization and rollback behavior before relying on them.
5. **AFTERPARTY controls** — per-product eligibility, percentage, rounding and manual override are useful candidates. However, the candidate UI hard-codes an example schedule of 02:00–11:00 and says AFTERPARTY changes do not generate Admin email notifications. The schedule must remain configurable/not assumed, and the notification behavior must be reconciled with the user's previously requested Admin notification after price changes.
6. **Customer-menu synchronization and checkout** — realtime synchronization and server-validated order submission are useful candidates. Do not copy the older checkout migration/RPC without comparing it with the approved baseline's existing `20261202200000_submit_customer_order_atomic.sql`; avoid duplicate functions, incompatible constraints, or weaker grants/RLS.

## 6. Changes that must not be copied wholesale

- The Manager branch's full `index.html`.
- Its old copies of shared pages or shared styles unless individual hunks are reviewed.
- Any migration that duplicates or conflicts with an existing baseline migration.
- Defaults or behaviors that were not confirmed by the user (including the AFTERPARTY hours and the missing Admin email).
- Any direct database deployment or production change.

## 7. Recovery procedure

1. Keep `2b09848` and its safety branch intact.
2. Work only on `recovery/integration-from-approved-baseline` or a child candidate branch.
3. Port the Manager UI and schema in small, reviewable units, preserving the approved customer `index.html`.
4. Review the current staging database schema and migration history before any migration is applied.
5. Compare each candidate build against the approved Vercel deployment: customer menu, all product subtitles in Italian and English, cart/customizer, language switching, account/staff entry points, and existing order payload behavior.
6. Record exact changed files, behavior retained, behavior changed, and test evidence for each candidate deployment.
7. Do not promote or deploy to production. A candidate becomes an approved checkpoint only after the user explicitly approves its exact version/commit.

## 8. Current status

The initial audit was created without changing the approved baseline. The candidate implementation and verification details are recorded below; this does not change the approval status of any new code.


## 9. Candidate implementation progress (not an approval)

A separate candidate branch has been created from the approved baseline plus the audit document:

- Branch: `recovery/manager-menu-module-candidate`
- Current candidate commit: `9d19d56aa3dffc9cbcc3d62216a766db618515a1`
- Preview: https://homelywood-staging-preview-ghvkptfvb-henzo-org.vercel.app/
- Menu Manager route: https://homelywood-staging-preview-ghvkptfvb-henzo-org.vercel.app/manager-menu-preview.html
- Manager dashboard route: https://homelywood-staging-preview-ghvkptfvb-henzo-org.vercel.app/manager-preview.html
- Vercel state: `READY`, target `preview`

Ported as isolated files from the Manager candidate:

- `assets/manager-menu.css`
- `assets/manager-menu.js`
- `manager-menu-preview.html`

The existing approved `manager-preview.html` received one navigation link to the Menu Manager. The Menu Manager unauthenticated redirect was changed from the older `account-preview.html` to the approved `account.html` entry flow. The customer `index.html` was not changed; comparison against the approved SHA reports no `index.html` modification.

## 10. Read-only staging compatibility checks

Read-only inspection of Supabase staging (`osilbdyogneeeaeaudns`) confirmed the required columns and tables already exist, including product/category sale-mode flags, display overrides, AFTERPARTY fields and the Manager add-on/audit tables. RLS is enabled on the inspected tables.

The Manager module calls these existing RPCs:

- `manager_save_product_batch(jsonb)`
- `manager_save_addon_batch(jsonb)`
- `manager_set_addon_group_assignments(uuid, uuid[], uuid[])`

The two role-check RPCs `is_homelywood_manager()` and `is_homelywood_admin()` are also present. The three save/assignment RPCs are invoker functions executable by `authenticated`, not by `anon`; the role-check RPCs are executable by `authenticated`, not by `anon`. The table policies inspected restrict Manager writes to authenticated Manager-role checks. These were read-only checks; no migration or database write was executed in this recovery step.

The recorded staging migration history currently ends at `20261202093552_manager_menu_pricing_batch_fixes`. Do not assume the later candidate checkout migrations are applied.

## 11. Candidate limitations / next checks

This candidate is an isolated Manager module, not yet the complete Manager-to-customer workflow:

- Customer menu `index.html` has deliberately been preserved unchanged. The customer-facing menu has not yet been wired to reflect the new Manager sale-mode flags or dynamic AFTERPARTY prices.
- Effective AFTERPARTY pricing and price snapshots in customer orders are not integrated by this candidate.
- Price-change batch records are written, but the email service is not implemented. The UI explicitly states that email delivery remains to be completed.
- The source UI shows 02:00–11:00 as the initial example schedule. This remains a configurable source default, not an approved operating rule.
- New add-ons are initially marked AFTERPARTY-eligible by the current source code; that default needs a business-rule review.
- Category updates are issued as individual table updates, not as one atomic batch. This is a candidate improvement to make before relying on bulk edits.

Vercel's static build completed and the Preview deployment reached `READY`. The build log reports a static output build; this is not evidence of JavaScript runtime correctness, authenticated Manager access, successful RPC writes, or end-to-end browser behavior. Those checks remain open.

This candidate branch is **not an approved checkpoint** and must not be merged into the baseline or promoted to production without further verification and explicit approval of its exact commit.


## 12. Integrated candidate after the approved baseline

**Current candidate head:** `00677c36efc107d69be4c0dcf5a2a2a27caea238`  
**Base:** `2b0984886755f17a7253cc8590a70754309ac291`  
**Compare:** 15 commits ahead, 0 behind; merge base is the approved SHA.  
**Changed files:** 8. `index.html` changed incrementally (+130/-30); it was not replaced with the older Manager-branch copy.

### Customer-menu / checkout integration now included

- Menu Manager module is linked from the existing approved Manager dashboard; the existing Homelywood ID entry flow is retained.
- The customer menu continues using the approved v14 bilingual item data and secondary-title rendering. The Manager's single Italian `display_name` / `display_description` overrides are applied to Italian primary name/description only. Existing English commercial names and secondary subtitles are not overwritten.
- The approved Bacco product/variation mapping is retained. The customer loader now also reads product UUID, Manager display price, product-level mode overrides and category defaults for `dine_in`, `takeaway`, and `delivery`.
- Product and category changes trigger Supabase Realtime refreshes, with a 60-second polling fallback. The active cart refreshes publication state, per-mode availability, and base pricing.
- Checkout now offers `Mangia qui`, `Asporto`, and `Delivery`; the UI labels and validation messages are Italian/English. Delivery address is required only for delivery; on-site payment text is distinct from pickup/delivery payment text.
- The cart shows unavailable items for the selected mode and supports removing incompatible items or returning to the menu. Submission uses the existing `submit_customer_order` RPC and maps the modes to `dine_in`, `takeaway`, and `delivery`; it does not write directly to order tables.
- If the server reports a catalog/price/availability mismatch, the customer menu reloads and refreshes the cart rather than submitting stale data.
- The double-burger large-size surcharge is not added twice during a cart refresh; the form's delivery address state is reset correctly after a successful order.

### Verification completed

- GitHub Actions run `46868207950` for head `00677c36`: **success**.
- Node parsed the inline JavaScript in `index.html` successfully (1 inline script block).
- Static assertions passed for the three sale modes, Manager availability fields, secure RPC call, Manager dashboard link, and approved English secondary-name presentation.
- Read-only Supabase staging inspection confirmed `products` and `categories` are members of `supabase_realtime`.
- Direct INSERT privileges on `customer_orders` and `customer_order_items` are false for both `anon` and `authenticated`; the existing public RPC remains the checkout entry point.
- The current staging database has an order-type constraint that includes `dine_in`, `takeaway`, and `delivery`.
- No migration or database write was executed during this integration.

### Vercel preview limitation

The latest available READY Vercel deployment for this branch is commit `927881a397136e6bcf2b9e8e32784bdfc5f04872`:

https://homelywood-staging-preview-6jocvy9h9-henzo-org.vercel.app/

It predates the final cart edge-case corrections and is **not** the exact current candidate head. A deployment for `00677c36` was attempted as Preview but Vercel rejected deployment creation with `402 payment_required` / `api-deployments-young-hobby-team-24h` (more than 100 deployments in 24 hours; retryAfter 86400). No project settings, billing, production deployment, or database were changed. Do not treat the older Preview URL as validation of the final candidate.

### Remaining work before approval / production

1. Browser end-to-end testing with a real authenticated Manager account and a customer session is still outstanding. Static syntax success is not a functional E2E test.
2. Customer-side AFTERPARTY effective pricing and server-calculated order price snapshots are not yet integrated. The customer RPC currently validates the base/display price and selected Bacco variants; it must be extended server-side before AFTERPARTY prices can be used.
3. Admin email notifications after price changes are not implemented.
4. The table number / QR-table context for dine-in is not yet included in this checkout flow.
5. The Manager source still uses 02:00–11:00 as its example AFTERPARTY schedule; this is not an approved business rule. New add-ons default to AFTERPARTY-eligible in the source and need review. Category saves are individual updates rather than one atomic batch.
6. Supabase migration history still reports `20261202093552_manager_menu_pricing_batch_fixes` as its latest tracked migration even though the live staging database already contains the later order-mode and checkout-hardening structures. Reconcile and test a clean, ordered migration chain before rebuilding another environment or production.
7. The helper `private.insert_customer_order_atomic(jsonb,jsonb)` currently has EXECUTE grants for `anon` and `authenticated`, and schema USAGE for both roles. Its reachability through the Data API depends on the project's exposed-schema configuration, which has not been conclusively verified. Confirm that `private` is not exposed or tighten the grants/architecture before production; do not assume schema naming alone protects it.

**Approval status:** this branch is a candidate built from the last approved checkpoint. The new Manager/checkout behavior remains unapproved until the user reviews the exact deployed commit and explicitly approves it.
