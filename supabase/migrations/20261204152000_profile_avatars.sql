create table public.profile_avatars (
  user_id uuid primary key references auth.users(id) on delete cascade,
  avatar_id smallint not null check (avatar_id between 0 and 19)
);

alter table public.profile_avatars enable row level security;
revoke all on public.profile_avatars from anon;
grant select, insert, update on public.profile_avatars to authenticated;

create policy "Members can see profile avatars"
on public.profile_avatars for select to authenticated using (true);

create policy "Members can choose their profile avatar"
on public.profile_avatars for insert to authenticated
with check (user_id = (select auth.uid()));

create policy "Members can change their profile avatar"
on public.profile_avatars for update to authenticated
using (user_id = (select auth.uid()))
with check (user_id = (select auth.uid()));
