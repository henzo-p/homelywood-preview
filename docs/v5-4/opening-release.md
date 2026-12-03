# V5.4 isolated opening candidate

Production base: 4bb677b3a7c01b3dc6b1ecc51ef82e5986d3ae74. Previously tested isolated web config reused; QR printing disabled, no real payments. Production remains unchanged. SQL is draft; do not promote before acceptance.

## Role requirements
- Sala: compact mobile order, quantities/prices visible, assignments/notes expandable, clear separate draft and server bill, no changes to products or RPCs.
- Cassa: confirmation before physical payment, exact residual, automatic table closure only after full settlement and ready orders; preserve idempotency/recovery, hide unauthorized panels and future buttons. Manual exception for authorized manager. Counter excluded from automatic closure pending validation.
- Cucina: existing transitions and sound; never remove a paid order before ready. Bar: explicit workspace entry when authorized for shared cash page, separate permissions; no new grants. Manager/Admin: reports, catalog and staff authorization unchanged; preserve audit, permanent QR and production registry. Customer: only dine-in ordering; IT/EN text consistency.

## Gate
Test isolated SQL, exact payment/closure audit, personal and Roman shares, partial/full cash/POS, payment retry and ready retry, pending preparation/transfer/request, closed-session recovery, same QR new session, unauthorized roles, device widths and actual click flows. No production migration or deployment. Test records only.
