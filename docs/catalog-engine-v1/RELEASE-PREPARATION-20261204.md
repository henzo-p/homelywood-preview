# Controlled release preparation — 4 December 2026

Status: PREPARED, NOT authorized for production execution. Frozen browser-approved checkpoint: checkpoint/catalog-operational-validated-20261204 / f37cb9f4e60d545cdfa1bfc1e831f1b298d0709f. Original GOLD 4bb677b3a7c01b3dc6b1ecc51ef82e5986d3ae74 preserved. Notifications deferred.

## Read-only production preflight
- Production osilbdyogneeeaeaudns: 95 products, 95 published, 12 categories, 182 variations, 2786 associations; option tuple fingerprint 95ef539030433d01ed3ef06ab1fd5bad equals TEST preserved original resolver.
- 4 open / 2 closed sessions; 8 orders; 6 payments. No reserved checkout or pending customer requests at audit. Never close or overwrite existing sessions for deployment.
- Candidate schema absent. TEST gtodvpfunkqdggltiknf: 15 manager audit operations, 2 orders, 1 payment, 1 closed and 1 open table; none of these records, credentials, QR identifiers, overlays or test data may enter production.

## Release package
- production-preflight-readonly.sql: repeat before cutover.
- release-catalog-atomic-DRAFT.sql: combines the six tested candidate SQL sources, no historical operational migration replay, no fixture seed, no DROP/TRUNCATE. One transaction, NOWAIT lock, exact existing GOLD function checks, before/after full option multiset and table fingerprints, privilege checks. Preserves original service_role execute grant. This assembled package has not been executed against production or on a fresh GOLD database; the individual components were tested in isolation. Requires review and controlled quiet window.
- Do not merge/promote TEST branch: its CSP, paths, auth restrictions, QR origin, storage keys and test endpoints are deliberately different. Production must preserve original paths, registration, booking, staff invitations, persisted request/payment recovery keys, existing navigation and authorization. Build/review production-shaped candidate separately with no live connections before explicit approval.
- No restore or merge from V5.6; pre-existing private V5.6 structures in production must not be dropped.

## Gates
1. Prepare root-path isolated release preview and verify exact route/file diffs, full public QR browser flow, and legacy behavior (including customer account/booking/staff access where safe). Do not use real email or payments for tests.
2. Recheck live and preview identities, pending payments/orders, code/grants, backup availability and rollback definitions; freeze writes briefly only at agreed time.
3. Obtain explicit go-live authorization. Execute reviewed additive SQL atomically; abort on any failed gate. Keep existing GOLD front end available until verified. Deploy production-target artifact only after backend gate; do not promote test preview. Verify real domain, QR and role access, existing sessions and payment recovery; if failure, stop and revert front end to pinned GOLD. Do not blindly roll back database or delete data after new writes.
