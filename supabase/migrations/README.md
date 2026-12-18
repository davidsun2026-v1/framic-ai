# Framic AI Supabase migration history

This directory is reconciled to the migration history recorded by the production Supabase project `gkvvecskbkwpcsuatklm` as inspected on 2026-12-18.

## Canonical production migration sequence

| Version | Migration |
| --- | --- |
| `20260910000000` | `init_schema` |
| `20260918090309` | `add_signup_trigger_and_balance_rpc` |
| `20260923082727` | `add_paystack_fulfillment_rpcs` |
| `20260929231407` | `webhook_events_rls_and_credit_reservations` |
| `20260930090837` | `create_private_storage_buckets` |
| `20261008012801` | `restrict_profile_and_asset_columns` |

The SQL for the five later migrations was recovered from the corresponding `supabase_migrations.schema_migrations.statements` records. The initial schema file already present on `main` was confirmed to have the same Git blob SHA as the file inventoried during this reconciliation.

## Reconciliation notes

- The production signup migration version is `20260918090309`; the former repository filename `20260918000000_add_signup_trigger_and_balance_rpc.sql` used a non-production version identifier and is replaced here.
- The former `20260920000000_add_grant_credits_rpc.sql` is not present in production migration history and is removed from the canonical chain. Production's eight-argument `grant_credits` definition is part of `20260923082727_add_paystack_fulfillment_rpcs.sql`.
- This manifest records migration provenance and ordering. It does not authorize applying migrations to production or staging.
- A clean local replay and schema comparison are still required before staging replay is approved.
