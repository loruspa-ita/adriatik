do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'profile_avatars'
  ) then
    alter publication supabase_realtime add table public.profile_avatars;
  end if;
end;
$$;
