create table public.rissa_announcements (
 message_id bigint primary key references public.messages(id) on delete cascade
);
alter table public.rissa_announcements enable row level security;
revoke all on public.rissa_announcements from anon, authenticated;
grant select on public.rissa_announcements to authenticated;
create policy rissa_announcement_read on public.rissa_announcements
 for select to authenticated using (public.can_access_club());

create table adriatika_private.rissa_matches (
 id bigint generated always as identity primary key,
 session_id bigint not null references public.club_sessions(id),
 sender uuid not null references public.profiles(id),
 receiver uuid not null references public.profiles(id),
 expires_at timestamptz not null,
 starts_at timestamptz,
 ends_at timestamptz,
 status text not null default 'pending' check (status in ('pending','active','declined','finished')),
 sender_hits integer not null default 0,
 receiver_hits integer not null default 0,
 sender_last timestamptz,
 receiver_last timestamptz
);
create index rissa_matches_sender on adriatika_private.rissa_matches(session_id, sender);
create index rissa_matches_receiver on adriatika_private.rissa_matches(session_id, receiver);

create function public.rissa_gabber(p_action text, p_match bigint default null, p_receiver uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid := auth.uid();
 sid bigint;
 duel adriatika_private.rissa_matches%rowtype;
 ts timestamptz;
 target uuid;
 sender_name text;
 receiver_name text;
 winner uuid;
 loser uuid;
 product bigint;
 announcement bigint;
begin
 if u is null or public.get_moderation_status() is distinct from 'allowed'
    or public.can_access_club() is distinct from true then
  raise exception 'Rissa Gabber non disponibile';
 end if;
 if p_action not in ('status','invite','accept','decline','tap') or p_action is null then
  raise exception 'Azione non valida';
 end if;

 -- Serialize invitations and acceptance without locking unrelated taps.
 if p_action in ('invite','accept') then
  perform pg_advisory_xact_lock(44002);
 end if;
 ts := clock_timestamp();
 select id into sid from public.club_sessions
 where ended_at is null and (closing_at is null or closing_at > ts)
 order by id desc limit 1;
 if sid is null then return null; end if;

 if p_action = 'invite' then
  if p_receiver is null or p_receiver = u
     or not exists(select 1 from public.profiles where id=p_receiver) then
   raise exception 'Scegli un altro giocatore';
  end if;
  duel.sender := u;
  duel.receiver := p_receiver;
 else
  select * into duel from adriatika_private.rissa_matches
  where session_id=sid and u in (sender,receiver)
   and ((p_match is not null and id=p_match)
    or (p_action='status' and p_match is null and
        (status='active' or (status='pending' and expires_at>ts))))
  order by case when status='active' then 0 else 1 end, id desc
  limit 1 for update;
  if not found then return null; end if;
 end if;

 ts := clock_timestamp();
 if p_action in ('invite','accept') then
  if exists(select 1 from public.blocked_users
            where (blocker_id=duel.sender and blocked_id=duel.receiver)
               or (blocker_id=duel.receiver and blocked_id=duel.sender))
     or exists(select 1 from public.moderation_actions
               where user_id in (duel.sender,duel.receiver) and revoked_at is null
                and (action_type='ban' or (action_type='kick' and session_id=sid))) then
   raise exception 'Questa persona non è disponibile';
  end if;
  foreach target in array array[duel.sender,duel.receiver] loop
   if (select count(*) from adriatika_private.rissa_matches
       where session_id=sid and target in (sender,receiver) and starts_at is not null) >= 2 then
    raise exception 'Limite di due risse a serata raggiunto';
   end if;
   if exists(select 1 from adriatika_private.rissa_matches
             where session_id=sid and target in (sender,receiver)
              and id is distinct from duel.id
              and (status='active' or (status='pending' and expires_at>ts))) then
    raise exception 'C’è già una sfida in corso per uno dei due giocatori';
   end if;
  end loop;
 end if;

 if p_action='invite' then
  insert into adriatika_private.rissa_matches(session_id,sender,receiver,expires_at)
  values(sid,u,p_receiver,ts+interval '20 seconds') returning * into duel;
 elsif p_action in ('accept','decline') then
  if duel.receiver<>u or duel.status<>'pending' or duel.expires_at<=ts then
   raise exception 'Invito non più disponibile';
  end if;
  if p_action='decline' then
   update adriatika_private.rissa_matches set status='declined' where id=duel.id returning * into duel;
  else
   select username into sender_name from public.profiles where id=duel.sender;
   select username into receiver_name from public.profiles where id=duel.receiver;
   insert into public.messages(user_id,message)
   values(duel.sender,format('Tutti in cerchio! %s e %s stanno rissando!',sender_name,receiver_name))
   returning id into announcement;
   insert into public.rissa_announcements values(announcement);
   ts := clock_timestamp();
   update adriatika_private.rissa_matches
   set status='active', starts_at=ts+interval '3 seconds', ends_at=ts+interval '11 seconds'
   where id=duel.id returning * into duel;
  end if;
 elsif duel.status='active' and duel.ends_at<=ts then
  select id into product from public.products where name='Chupito' and active order by id limit 1;
  if duel.sender_hits=duel.receiver_hits then
   if product is not null then
    insert into public.gifts(sender_id,receiver_id,product_id,price,status,session_id,is_free,responded_at)
    values (duel.sender,duel.receiver,product,0,'accepted',sid,true,ts),
           (duel.receiver,duel.sender,product,0,'accepted',sid,true,ts);
   end if;
   perform public.round_system_message(duel.sender,
    format('Rissa Gabber finita in parità %s–%s! %s',duel.sender_hits,duel.receiver_hits,
     case when product is not null then 'Chupito della pace per entrambi!' else 'Pace fatta!' end));
  else
   if duel.sender_hits>duel.receiver_hits then
    winner := duel.sender;
    loser := duel.receiver;
   else
    winner := duel.receiver;
    loser := duel.sender;
   end if;
   update public.wallets set pista_points=pista_points+25 where user_id=winner;
   select username into sender_name from public.profiles where id=winner;
   select username into receiver_name from public.profiles where id=loser;
   if product is not null then
    insert into public.gifts(sender_id,receiver_id,product_id,price,status,session_id,is_free,responded_at)
    values(winner,loser,product,0,'accepted',sid,true,ts);
   end if;
   perform public.round_system_message(winner,format('%s ha vinto la rissa %s–%s! +25 punti pista.%s',
    sender_name,greatest(duel.sender_hits,duel.receiver_hits),least(duel.sender_hits,duel.receiver_hits),
    case when product is not null then format(' Offre a %s un chupito della pace!',receiver_name) else '' end));
  end if;
  update adriatika_private.rissa_matches set status='finished' where id=duel.id returning * into duel;
 elsif p_action='tap' and duel.status='active' and ts>=duel.starts_at then
  if u=duel.sender and (duel.sender_last is null or ts-duel.sender_last>=interval '45 milliseconds') then
   update adriatika_private.rissa_matches set sender_hits=sender_hits+1,sender_last=ts
    where id=duel.id returning * into duel;
  elsif u=duel.receiver and (duel.receiver_last is null or ts-duel.receiver_last>=interval '45 milliseconds') then
   update adriatika_private.rissa_matches set receiver_hits=receiver_hits+1,receiver_last=ts
    where id=duel.id returning * into duel;
  end if;
 end if;

 if p_action='tap' then return null; end if;
 return jsonb_build_object('id',duel.id,'sender',duel.sender,'receiver',duel.receiver,
  'status',duel.status,'starts_at',duel.starts_at,'ends_at',duel.ends_at,
  'expires_at',duel.expires_at,'server_now',clock_timestamp(),
  'sender_hits',duel.sender_hits,'receiver_hits',duel.receiver_hits,
  'opponent', (select username from public.profiles
               where id=case when u=duel.sender then duel.receiver else duel.sender end));
end;
$$;
revoke all on function public.rissa_gabber(text,bigint,uuid) from public, anon, authenticated;
grant execute on function public.rissa_gabber(text,bigint,uuid) to authenticated;
