# Homelywood Digital — Design approval: Vector / Light v1
Approved by project owner in chat, 2026-12-03. Visual concept approved; implementation and runtime validation are separate.
Functional design-branch baseline: dca22731e1a44912bcb7057e12d9170e5f3db6c3.

## Non-negotiable scope
- Design and UX only. Do not alter business logic, operational behavior, authentication, role permissions, database/RLS, Bacco integration, catalog, pricing, translations, checkout, order states/transitions, payment or fiscal behavior.
- Preserve existing functional controls, validation, event handlers, data bindings, identifiers and access restrictions. Prefer CSS, scoped presentation classes, semantic markup and decorative SVG. Any presentation adapter that needs JS must be separately reviewed and must not change behavior.
- No changes to approved Home/Menu or production/main. Work only on the dedicated design branch; no merge or promotion without approval.
- The mockups are visual references, not a feature specification. Example names, prices, statistics, orders, sidebar entries (turni, attività, team, report, settings), payment labels, service percentage and additional controls are illustrative. Never introduce unsupported routes, statuses, fees, KPIs or actions. Preserve actual data and the agreed €1.50 per-person table cover rule.
- Keep the original photographic concepts as a future visual direction; no product photos or simulated photo placeholders in the current version.

## Approved visual language
- Base #111111; panels #1b1b1b / #242424; borders #3d3d3d; gold #f2a900; orange #ff6a00; text #f4f4ef; muted #bcbcb3; success #8dff5a; danger #ff7d95.
- Bebas Neue display headings and action labels; Barlow readable body text. Use actual Homelywood logo asset, not the mockup approximation.
- Dark premium look, fine gold accents, abstract mountain contours, minimal line icons, subtle geometric gradients, restrained glow. Use small reusable SVG/CSS assets, no photographic backgrounds, no decorative animation or heavy effects. Existing kitchen alert animation and audio are preserved.
- Consistent header, navigation, responsive panels, focus states, touch targets at least 44 CSS px where feasible, readable contrast and reduced-motion support. Navigation only to existing authorized destinations; distinguish unavailable modules from unauthorized ones.

## Five approved mockups (visual targets)
1. Workspace: desktop header and sidebar, title IL TUO WORKSPACE., two-column card layout with icon and abstract line motifs for Management, Cucina, Cassa, Sala, Delivery and Community. Preserve real role gating and module availability; stack on mobile.
2. Sala: mobile-first compact table controls, QR actions, table states, search/category chips, product cards with small category pictograms instead of photographs, readable prices, cart and total, accessible primary action. Keep original approved order/configurator and assignment workflows; do not make plus bypass variants.
3. Cucina: high-readability KDS, visual status separation and ticket hierarchy, quantities, variants and notes; highlight new orders, retain existing sound/animation and allowed transitions. Group only actual supported statuses; avoid implying new actions.
4. Cassa: clear table selection, prominent amounts and residual balances, compact payment and cover controls, history, warning about physical cash/POS verification. Existing disabled future payment options remain disabled; no new charges or unrelated incasso flows.
5. Management: clear statistics, filters and user table, abstract KPI decoration and generic user icon/initials. Render only existing metrics and authorized operations. No fictional user data, note module or engagement metrics added.
Original photo-based set retained as future reference, not current scope. Visual references are the five vector mockups displayed in the approval conversation; this document records their specification, not embedded image files.

## Acceptance checks
- Compare each changed page to baseline: scripts, IDs, event bindings, endpoints, permission gates and underlying calculations unchanged; review any markup differences for behavioral impact.
- Visual comparison at 360/390px mobile, 768px tablet, 1280/1440px desktop and KDS screen; test overflow, focus, touch targets, responsive layout and legibility.
- Run existing workflows in isolated staging after presentation changes; do not submit real orders or payments during tests. No production deployment until approval.
- Visual approval of mockups is not proof of implementation, performance, or functional test success.

## Workflow-first UX — owner instruction, 2026-12-03
In operational areas, prioritize the actual operator's workflow over decorative fidelity. Keep existing action sequences and access controls intact; optimize reachability, hierarchy, readability, touch targets, error and busy states and minimize visual noise. Sala: QR/table selection, person attribution, product configuration, draft review and send. Kitchen: recognition of new orders, reading quantities/variants/notes, acknowledgement and existing permitted state transitions. Cassa: table, bill, remaining balance, payment selection and physical verification before registration. Do not invent actions or counters to imitate the mockup. Retain the actual data ordering and avoid visual reordering that conflicts with keyboard focus. Treat runtime and visual validation on real devices as a separate acceptance gate.
