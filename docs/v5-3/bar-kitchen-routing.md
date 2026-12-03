# V5.3 — Banco Bar / Kitchen
Owner request 2026-12-03: beverages on all staff/customer dine-in orders go to Banco Bar; food to Kitchen. Banco Bar shares physical station with Cassa but preparation and payments remain separate. Existing Dine-in checkout and accounting safety rules preserved. This document is a design checkpoint, not an implementation or release.

## Verified catalog
Staging (osilbdyogneeeaeaudns): 12 food categories, 95 products, no dedicated beverage categories. Original source (zycjsrdarogtbuxodncr): 11 beverage category groups, all inactive, all 450 products unavailable. Source schema differs from staging (no products.display_price). Do not bulk enable historical stock or infer seasonal prices.

| Bacco category | Department | Source rows |
|---|---|---:|
| 1400 HOT DRINKS | BAR | 39 |
| 1500 BAR | BAR | 43 |
| 1600 BIRRE | BAR | 81 |
| 1700 DISTILLATI | BAR | 59 |
| 1800 PREDINNER | BAR | 10 |
| 1900 LONG DRINK | BAR | 12 |
| 1950 COCKTAILS | BAR | 35 |
| 2000 SHOT | BAR | 18 |
| 2050 DIGESTIVE | BAR | 54 |
| 2100 WINES | BAR | 43 |
| 2900 GIN | BAR | 56 |

Routing map is proposed from actual source category codes; review any exceptional products and the approved seasonal drinks list before importing. Do not route by translated product name or current catalog joins alone: persist the department at acceptance time so historic/in-flight orders do not change destination when catalog changes. Unknown classification must not silently disappear.

## Operational contract
- One approved order and financial ledger. Split preparation views by item destination, not duplicate payable orders. Customer QR requests appear only after Sala approval; direct staff orders use the same validated product mapping.
- Bar queue shows table/identifier, time, quantity, beverage, modifiers and notes. Food queue shows food only. A mixed order appears in both queues under the same order number.
- Independent preparation progress for each relevant department, with existing overall order state computed consistently: no complete/ready claim until all relevant departments are ready; cancelled/closed work removed according to existing rules. A payment alone must not acknowledge or complete a preparation task.
- Keep existing cashier and kitchen authorization boundaries; explicitly authorize Bar preparation separately from cash settlement. Do not automatically grant role or expose data to unauthorized staff.
- In the approved Cassa layout the Banco area has two separate actions/views: Conto veloce and Comande bevande. The existing compact Kitchen summary stays read-only. Bank sales must not share a fake common table, must have zero cover and reuse central accounting and validated catalog. Bank workflow still not implemented.
- Asporto and Delivery excluded from this release. No Bacco automation, no live price demo used for real charging.

## Release tests
Food-only, beverage-only, mixed, staff and QR paths, no unapproved request exposure, simultaneous independent preparation, retry/no duplication, cancellation, unavailable/unknown product, payment before readiness, partial payment, final closure, permissions, totals unchanged, audit trail, two simultaneous counter sales, phone/PC refresh, historic routing stable. Test with isolated database or coordinated cutover; do not activate partial changes against shared live V5.2 database.

## Blockers
Approved seasonal beverage products, actual prices/variants, mapping exceptions, and departmental status/permission integration need verification. No catalog, schema, production, or payment changes performed in this checkpoint.
