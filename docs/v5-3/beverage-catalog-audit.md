# STEP 02 — Beverage catalog audit, 2026-12-03
Read-only audit. No product activation, price writes, Bacco operation, or database migration.
 
## Sources and decision
The 2027 food menu documentation expressly excludes the beverage section; no current-season approved beverage list was located. Original imported catalog (homelywood-digital) contains 450 beverage products in 11 groups; staging has zero. Imported availability is false for all 450; this is not evidence that the articles are physically unavailable or in sale today. Imported prices are reference values only. Keep the approved food catalog unchanged. Bacco remains the reference for product codes and confirmed prices, not an automatic ordering/payment dependency.
 
| Group | Category | Imported products |
|---|---|---:|
| 1400 | Hot Drinks | 39 |
| 1500 | Bar | 43 |
| 1600 | Birre | 81 |
| 1700 | Distillati | 59 |
| 1800 | Predinner | 10 |
| 1900 | Long Drink | 12 |
| 1950 | Cocktails | 35 |
| 2000 | Shot | 18 |
| 2050 | Digestive | 54 |
| 2100 | Wines | 43 |
| 2900 | Gin | 56 |
| | Total | 450 |
 
## Technical results
- 450 unique Bacco product codes, no missing names, no missing/nonpositive base prices, no sub-cent price precision, no mismatched category/group codes.
- 3,205 distinct product/variation pairs from union of direct and group associations; 351 products with options, 43 distinct variations. No orphan variation references, missing variation prices or negative unit price with one variation.
- All 43 variations have use_price_balancing=true; mod_prz_base/use_mod_prz_variation/use_dominant_variation=false and mod_prz=0. This flag alone does not establish a price change; actual Bacco behavior and allowed option combinations need validation before enabling.
- Route these 11 groups to Bar through existing department mapping. Do not add demo items or prices. No blanket publish of 450 historical rows. No changes to public food menu or its translations.
 
## Next approval input
Current seasonal whitelist of Bacco codes and effective prices, plus associated options and availability (staff only versus public customer where applicable). A confirmed current operational Bacco list or operator-approved selection is sufficient; do not infer seasonal availability from imported row timestamps. Review allergen and translation data before public publication.
 
## Read-only selection query on source database
```sql
SELECT c.bacco_code AS group_code, c.name AS category, p.bacco_code,
       p.name, p.price, p.available, p.dine_in_allowed
FROM public.products p
JOIN public.categories c ON c.id=p.category_id
WHERE c.bacco_code IN (1400,1500,1600,1700,1800,1900,1950,2000,2050,2100,2900)
ORDER BY c.bacco_code,p.name,p.bacco_code;
```
After selection, check code collisions against target, copy approved rows and necessary variations/links only, preserve prices, and validate customer/staff/counter quote parity. Stage first; do not activate any unverified item. Food-only testing can proceed separately. Full Bar release remains blocked until current list and isolated runtime tests pass.
