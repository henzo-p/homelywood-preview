# Isolated test environment
Created 2026-12-04 after user approval of $0.01344/hour base compute.
Parent production ref (READ ONLY): osilbdyogneeeaeaudns
Dedicated branch: catalog-engine-test
Branch ID: add4916d-3fc0-441f-b395-9370389b05cb
Isolated project ref: gtodvpfunkqdggltiknf
with_data: false
Do NOT use parent ref for migrations, fixture creation or tests. Do NOT reuse V5.6 branch szteaeceblbxplnpnrpt.
Initial state: CREATING_PROJECT, project detail not yet reachable. No migration or seed run. Check branch state and confirm exact project ref before every mutation; stop if provisioning/migrations fail.
Seed catalog-only fixture (products/categories/variations/group links/direct links); synthetic accounts only. No operational records. Execute candidate foundation and transaction SQL only after schema parity verification. Run integration tests and record outcomes. No live release until independently approved.
