# Finova 2026-12-29 consolidated release
These four atomic, ordered SQL release artifacts correspond to the reviewed and individually tested feature sources. They have been rehearsed against a separate hosted UAT schema with synthetic users only. They contain no financial data or owner identity seeds.

Apply in order (after checking target schema and migration history):
1. 001-033.sql — core source, manual records, scheduled controls, fund/source features
2. 034-061.sql — provider and card lifecycle, source reviews, account reconciliation
3. 062-115.sql — effective ledger, institutional flows, reports and further source operations
4. 116-118.sql — authenticated principal and RPC boundaries last

Use one named migration per file and halt on any failure. The first four original versioned feature migrations are contained in this release bundle; do not apply them a second time. The historical server migration version timestamps may differ from repo filenames; do not use an indiscriminate migration push. Verify the existing auth installation owner (earliest auth identity) is an approved admin before the final security migration. No test identities or fake reviewers are created on Production. Preserve real data and verify backups and rollback before changes. This is schema/application release material, not evidence of actual source financial posting.
