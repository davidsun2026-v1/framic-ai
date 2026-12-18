revoke insert, update on public.profiles from authenticated;
grant update (display_name, avatar_url, preferred_language, timezone, onboarding_completed, onboarding_step) on public.profiles to authenticated;
drop policy if exists profiles_insert_own on public.profiles;

revoke update on public.generated_assets from authenticated;
grant update (original_filename, metadata, archived_at, deleted_at) on public.generated_assets to authenticated;;
