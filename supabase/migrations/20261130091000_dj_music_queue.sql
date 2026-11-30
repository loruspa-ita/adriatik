begin;

create table public.dj_music_queue (
 id bigint generated always as identity primary key,
 title text not null check (char_length(title) between 1 and 80),
 youtube_url text not null check (char_length(youtube_url) <= 300),
 created_at timestamptz not null default now()
);

alter table public.dj_music_queue enable row level security;
revoke all on public.dj_music_queue from public, anon, authenticated;
grant select, insert, delete on public.dj_music_queue to authenticated;
create policy dj_only on public.dj_music_queue for all to authenticated
 using ((select public.is_admin()))
 with check ((select public.is_admin()));

commit;
