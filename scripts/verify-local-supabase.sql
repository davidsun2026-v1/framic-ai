-- Assertions for the clean local Supabase migration replay.
-- This script is read-only and runs only against the local CI database.

DO $$
DECLARE
  expected_versions text[] := ARRAY[
    '20260910000000',
    '20260918090309',
    '20260923082727',
    '20260929231407',
    '20260930090837',
    '20261008012801'
  ];
  actual_versions text[];
  expected_tables text[] := ARRAY[
    'profiles',
    'credit_wallets',
    'credit_transactions',
    'subscriptions',
    'payments',
    'generated_assets',
    'generation_jobs',
    'webhook_events'
  ];
  missing_tables text[];
  required_policies text[] := ARRAY[
    'assets_owner_select',
    'assets_owner_delete',
    'uploads_owner_select',
    'uploads_owner_insert',
    'uploads_owner_update',
    'uploads_owner_delete',
    'avatars_owner_select',
    'avatars_owner_insert',
    'avatars_owner_update',
    'avatars_owner_delete'
  ];
  policy_name text;
BEGIN
  SELECT array_agg(version ORDER BY version)
    INTO actual_versions
  FROM supabase_migrations.schema_migrations;

  IF actual_versions IS DISTINCT FROM expected_versions THEN
    RAISE EXCEPTION 'Migration history mismatch. Expected %, got %',
      expected_versions, actual_versions;
  END IF;

  SELECT array_agg(t.table_name ORDER BY t.table_name)
    INTO missing_tables
  FROM unnest(expected_tables) AS t(table_name)
  WHERE to_regclass(format('public.%I', t.table_name)) IS NULL;

  IF missing_tables IS NOT NULL THEN
    RAISE EXCEPTION 'Missing expected public tables: %', missing_tables;
  END IF;

  IF to_regprocedure('public.grant_credits(uuid,bigint,text,text,text,uuid,jsonb,text)') IS NULL THEN
    RAISE EXCEPTION 'Expected eight-argument grant_credits function is missing';
  END IF;

  IF to_regprocedure('public.get_user_balance(uuid)') IS NULL
     OR to_regprocedure('public.reserve_credits(uuid,bigint,text,text,uuid,jsonb)') IS NULL
     OR to_regprocedure('public.settle_credits(uuid)') IS NULL
     OR to_regprocedure('public.release_credits(uuid,text)') IS NULL THEN
    RAISE EXCEPTION 'One or more required balance/reservation RPCs are missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_class
    WHERE oid = 'public.webhook_events'::regclass
      AND relrowsecurity
  ) THEN
    RAISE EXCEPTION 'RLS is not enabled on public.webhook_events';
  END IF;

  IF (
    SELECT count(*)
    FROM storage.buckets
    WHERE id IN ('assets', 'uploads', 'avatars')
      AND NOT public
  ) <> 3 THEN
    RAISE EXCEPTION 'Expected three private Storage buckets (assets, uploads, avatars)';
  END IF;

  FOREACH policy_name IN ARRAY required_policies LOOP
    IF NOT EXISTS (
      SELECT 1
      FROM pg_policies
      WHERE schemaname = 'storage'
        AND tablename = 'objects'
        AND policyname = policy_name
    ) THEN
      RAISE EXCEPTION 'Required Storage policy is missing: %', policy_name;
    END IF;
  END LOOP;

  IF NOT has_column_privilege('authenticated', 'public.profiles', 'display_name', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'email', 'UPDATE') THEN
    RAISE EXCEPTION 'Profile column-level UPDATE grants do not match the intended restriction';
  END IF;

  IF NOT has_column_privilege('authenticated', 'public.generated_assets', 'metadata', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.generated_assets', 'user_id', 'UPDATE') THEN
    RAISE EXCEPTION 'Generated-assets column-level UPDATE grants do not match the intended restriction';
  END IF;
END
$$;

SELECT
  'PASS: six migrations, expected application tables, required RPCs, RLS, private buckets, Storage policies, and column grants verified locally'
  AS verification_result;
