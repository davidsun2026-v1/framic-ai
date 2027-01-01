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
  policy_name text;
  policy_cmd text;
  policy_bucket text;
  policy_row record;
  policy_using text;
  policy_check text;
  expected_profile_columns text[] := ARRAY[
    'avatar_url',
    'display_name',
    'onboarding_completed',
    'onboarding_step',
    'preferred_language',
    'timezone'
  ];
  expected_asset_columns text[] := ARRAY[
    'archived_at',
    'deleted_at',
    'metadata',
    'original_filename'
  ];
  actual_columns text[];
  rpc_signature text;
  rpc_signatures text[] := ARRAY[
    'public.grant_credits(uuid,bigint,text,text,text,uuid,jsonb,text)',
    'public.get_user_balance(uuid)',
    'public.reserve_credits(uuid,bigint,text,text,uuid,jsonb)',
    'public.settle_credits(uuid)',
    'public.release_credits(uuid,text)',
    'public.upsert_subscription_from_paystack(uuid,text,text,bigint,text,text,text,text,timestamp with time zone)',
    'public.set_subscription_status_by_paystack_id(text,text,text)',
    'public.upsert_payment_from_paystack(uuid,text,text,bigint,text,text,text,text,uuid,bigint,text,jsonb)'
  ];
  rpc_oid oid;
  has_public_execute boolean;
  has_anon_execute boolean;
  has_authenticated_execute boolean;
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

  -- Assert every application RPC signature, including the Paystack fulfillment
  -- functions. A migration version alone does not prove a function still exists.
  FOREACH rpc_signature IN ARRAY rpc_signatures LOOP
    rpc_oid := to_regprocedure(rpc_signature);
    IF rpc_oid IS NULL THEN
      RAISE EXCEPTION 'Required RPC signature is missing: %', rpc_signature;
    END IF;
  END LOOP;

  -- Sensitive RPCs must be callable by service_role and not by PUBLIC,
  -- anon, or authenticated. Check the effective ACL, including PostgreSQL's
  -- default function privileges when proacl is NULL.
  FOREACH rpc_signature IN ARRAY rpc_signatures LOOP
    rpc_oid := to_regprocedure(rpc_signature);

    IF NOT has_function_privilege('service_role', rpc_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'service_role cannot execute required RPC: %', rpc_signature;
    END IF;

    SELECT
      coalesce(bool_or(a.grantee = 0 AND a.privilege_type = 'EXECUTE'), false),
      coalesce(bool_or(r.rolname = 'anon' AND a.privilege_type = 'EXECUTE'), false),
      coalesce(bool_or(r.rolname = 'authenticated' AND a.privilege_type = 'EXECUTE'), false)
    INTO has_public_execute, has_anon_execute, has_authenticated_execute
    FROM pg_proc AS p
    CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) AS a
    LEFT JOIN pg_roles AS r ON r.oid = a.grantee
    WHERE p.oid = rpc_oid;

    IF has_public_execute OR has_anon_execute OR has_authenticated_execute THEN
      RAISE EXCEPTION
        'RPC % has unsafe EXECUTE grants (PUBLIC %, anon %, authenticated %)',
        rpc_signature, has_public_execute, has_anon_execute, has_authenticated_execute;
    END IF;
  END LOOP;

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

  -- Validate policy command, role, bucket scope, and caller-owned object path.
  -- Merely checking policy names would allow a weakened policy to pass.
  FOR policy_row IN
    SELECT *
    FROM (VALUES
      ('assets_owner_select',  'SELECT', 'assets',  true,  false),
      ('assets_owner_delete',  'DELETE', 'assets',  true,  false),
      ('uploads_owner_select', 'SELECT', 'uploads', true,  false),
      ('uploads_owner_insert', 'INSERT', 'uploads', false, true),
      ('uploads_owner_update', 'UPDATE', 'uploads', true,  true),
      ('uploads_owner_delete', 'DELETE', 'uploads', true,  false),
      ('avatars_owner_select', 'SELECT', 'avatars', true,  false),
      ('avatars_owner_insert', 'INSERT', 'avatars', false, true),
      ('avatars_owner_update', 'UPDATE', 'avatars', true,  true),
      ('avatars_owner_delete', 'DELETE', 'avatars', true,  false)
    ) AS expected(policy_name, policy_cmd, policy_bucket, needs_using, needs_check)
  LOOP
    SELECT cmd, roles, qual, with_check
      INTO policy_cmd, policy_using, policy_check
    FROM pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname = policy_row.policy_name;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Required Storage policy is missing: %', policy_row.policy_name;
    END IF;

    IF policy_cmd IS DISTINCT FROM policy_row.policy_cmd THEN
      RAISE EXCEPTION 'Storage policy % has command %, expected %',
        policy_row.policy_name, policy_cmd, policy_row.policy_cmd;
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM pg_policies
      WHERE schemaname = 'storage'
        AND tablename = 'objects'
        AND policyname = policy_row.policy_name
        AND roles = ARRAY['authenticated']::name[]
    ) THEN
      RAISE EXCEPTION 'Storage policy % is not restricted to authenticated',
        policy_row.policy_name;
    END IF;

    IF policy_row.needs_using AND (
      policy_using IS NULL
      OR position(policy_row.policy_bucket IN lower(policy_using)) = 0
      OR position('storage.foldername' IN lower(policy_using)) = 0
      OR position('auth.uid' IN lower(policy_using)) = 0
    ) THEN
      RAISE EXCEPTION 'Storage policy % has an unsafe USING ownership predicate: %',
        policy_row.policy_name, policy_using;
    END IF;

    IF policy_row.needs_check AND (
      policy_check IS NULL
      OR position(policy_row.policy_bucket IN lower(policy_check)) = 0
      OR position('storage.foldername' IN lower(policy_check)) = 0
      OR position('auth.uid' IN lower(policy_check)) = 0
    ) THEN
      RAISE EXCEPTION 'Storage policy % has an unsafe WITH CHECK ownership predicate: %',
        policy_row.policy_name, policy_check;
    END IF;
  END LOOP;

  -- Compare the complete effective authenticated UPDATE-column allowlists,
  -- not a few sampled columns. Also reject table-level UPDATE grants.
  IF has_table_privilege('authenticated', 'public.profiles', 'UPDATE') THEN
    RAISE EXCEPTION 'authenticated unexpectedly has table-level UPDATE on profiles';
  END IF;

  SELECT array_agg(a.attname::text ORDER BY a.attname::text)
    INTO actual_columns
  FROM pg_attribute AS a
  WHERE a.attrelid = 'public.profiles'::regclass
    AND a.attnum > 0
    AND NOT a.attisdropped
    AND has_column_privilege('authenticated', 'public.profiles', a.attname, 'UPDATE');

  IF actual_columns IS DISTINCT FROM expected_profile_columns THEN
    RAISE EXCEPTION 'profiles UPDATE column allowlist mismatch. Expected %, got %',
      expected_profile_columns, actual_columns;
  END IF;

  IF has_table_privilege('authenticated', 'public.generated_assets', 'UPDATE') THEN
    RAISE EXCEPTION 'authenticated unexpectedly has table-level UPDATE on generated_assets';
  END IF;

  SELECT array_agg(a.attname::text ORDER BY a.attname::text)
    INTO actual_columns
  FROM pg_attribute AS a
  WHERE a.attrelid = 'public.generated_assets'::regclass
    AND a.attnum > 0
    AND NOT a.attisdropped
    AND has_column_privilege('authenticated', 'public.generated_assets', a.attname, 'UPDATE');

  IF actual_columns IS DISTINCT FROM expected_asset_columns THEN
    RAISE EXCEPTION 'generated_assets UPDATE column allowlist mismatch. Expected %, got %',
      expected_asset_columns, actual_columns;
  END IF;
END
$$;

SELECT
  'PASS: six migrations, application tables, all RPC signatures and EXECUTE ACLs, webhook RLS, private Storage buckets and owner policies, and complete column UPDATE allowlists verified locally'
  AS verification_result;
