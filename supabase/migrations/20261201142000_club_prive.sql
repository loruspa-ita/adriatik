begin;
create schema if not exists adriatika_private;
revoke all on schema adriatika_private from public, anon, authenticated;
grant usage on schema adriatika_private to authenticated;

create table adriatika_private.prive_rooms (
 id bigint generated always as identity primary key,
 session_id bigint not null references public.club_sessions(id),
 owner_id uuid not null references public.profiles(id),
 funded integer not null default 0 check (funded between 0 and 300),
 closed boolean not null default false
);
create unique index prive_one_owned_room on adriatika_private.prive_rooms(session_id,owner_id) where not closed;
create table adriatika_private.prive_members (
 room_id bigint references adriatika_private.prive_rooms(id),
 user_id uuid references public.profiles(id),
 state text not null check (state in ('pending','joined','declined')),
 contributed integer not null default 0 check (contributed between 0 and 300),
 primary key(room_id,user_id)
);
create index prive_member_rooms on adriatika_private.prive_members(user_id,room_id);
create table adriatika_private.prive_messages (
 id bigint generated always as identity primary key,
 room_id bigint not null references adriatika_private.prive_rooms(id),
 sender_id uuid not null references public.profiles(id),
 body text not null check (char_length(body) between 1 and 1000)
);
create index prive_message_room on adriatika_private.prive_messages(room_id,id);

create function adriatika_private.close_prive(p_room bigint)
returns void language sql set search_path='' as $$
 update public.wallets w set credits=w.credits+m.contributed
 from adriatika_private.prive_members m, adriatika_private.prive_rooms r
 where r.id=p_room and not r.closed and r.funded<300
 and m.room_id=r.id and m.user_id=w.user_id and m.contributed>0;
 update adriatika_private.prive_rooms set closed=true where id=p_room;
$$;

create function adriatika_private.close_session_prives()
returns trigger language plpgsql security definer set search_path='' as $$
declare room bigint;
begin
 for room in select id from adriatika_private.prive_rooms
 where session_id=new.id and not closed order by id for update loop
  perform adriatika_private.close_prive(room);
 end loop;
 return new;
end;
$$;
create trigger close_session_prives after update of ended_at on public.club_sessions
for each row when (old.ended_at is null and new.ended_at is not null)
execute function adriatika_private.close_session_prives();

create function adriatika_private.prive_action(
 p_action text, p_room bigint, p_target uuid, p_amount integer, p_body text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid := auth.uid();
 sid bigint;
 r adriatika_private.prive_rooms;
 m adriatika_private.prive_members;
 result jsonb;
 body text := btrim(p_body);
begin
 if u is null or public.can_access_club() is distinct from true then
  raise exception 'Accesso al Privé non disponibile';
 end if;

 if p_action='list' then
  select coalesce(jsonb_agg(jsonb_build_object(
   'id',r0.id,'owner',p.username,'owner_id',r0.owner_id,'funded',r0.funded,
   'state',m0.state,'contributed',m0.contributed,
   'members',(select count(*) from adriatika_private.prive_members x where x.room_id=r0.id and x.state='joined')
  ) order by r0.id),'[]'::jsonb) into result
  from adriatika_private.prive_members m0
  join adriatika_private.prive_rooms r0 on r0.id=m0.room_id
  join public.club_sessions s on s.id=r0.session_id
  join public.profiles p on p.id=r0.owner_id
  where m0.user_id=u and m0.state in ('pending','joined') and not r0.closed and s.ended_at is null
  and (m0.state='joined' or not exists (
   select 1 from public.blocked_users b where
   (b.blocker_id=u and b.blocked_id=r0.owner_id) or (b.blocker_id=r0.owner_id and b.blocked_id=u)
  ));
  return result;
 end if;

 -- Lock in session, room, wallet order so purchases and closing cannot overlap.
 select id into sid from public.club_sessions where ended_at is null for share;
 if sid is null then raise exception 'La discoteca è chiusa'; end if;

 if p_action='create' then
  if public.get_moderation_status() is distinct from 'allowed' then raise exception 'Apertura non disponibile'; end if;
  insert into adriatika_private.prive_rooms(session_id,owner_id) values(sid,u)
  returning * into r;
  insert into adriatika_private.prive_members values(r.id,u,'joined',0);
  return to_jsonb(r.id);
 end if;

 select * into r from adriatika_private.prive_rooms
 where id=p_room and session_id=sid and not closed for update;
 if not found then raise exception 'Privé non disponibile'; end if;
 select * into m from adriatika_private.prive_members where room_id=r.id and user_id=u;
 if not found or m.state='declined' then raise exception 'Serve un invito al Privé'; end if;

 if p_action in ('accept','decline') then
  if m.state<>'pending' then raise exception 'Invito già gestito'; end if;
  if p_action='accept' and exists (
   select 1 from public.blocked_users b
   join adriatika_private.prive_members x on x.room_id=r.id and x.state='joined'
   where (b.blocker_id=u and b.blocked_id=x.user_id) or (b.blocked_id=u and b.blocker_id=x.user_id)
  ) then raise exception 'Invito non disponibile'; end if;
  update adriatika_private.prive_members set state=case when p_action='accept' then 'joined' else 'declined' end
  where room_id=r.id and user_id=u;
  return null;
 end if;

 if m.state<>'joined' then raise exception 'Accetta prima l’invito'; end if;
 case p_action
 when 'invite' then
  if r.owner_id<>u or public.get_moderation_status() is distinct from 'allowed' then raise exception 'Invito non disponibile'; end if;
  if p_target=u or not exists (select 1 from public.profiles where id=p_target)
     or exists (select 1 from public.blocked_users b join adriatika_private.prive_members x on x.room_id=r.id and x.state='joined'
                where (b.blocker_id=p_target and b.blocked_id=x.user_id) or (b.blocked_id=p_target and b.blocker_id=x.user_id))
     or exists (select 1 from public.moderation_actions a where a.user_id=p_target and a.revoked_at is null
                and (a.action_type='ban' or (a.action_type='kick' and a.session_id=sid)))
  then raise exception 'Utente non disponibile'; end if;
  if (select count(*) from adriatika_private.prive_members where room_id=r.id and state in ('pending','joined'))>=10 then
   raise exception 'Il Privé ha già 10 posti occupati o riservati';
  end if;
  insert into adriatika_private.prive_members values(r.id,p_target,'pending',0)
  on conflict (room_id,user_id) do update set state='pending' where prive_members.state='declined';
 when 'fund' then
  if p_amount is null or p_amount<1 or p_amount>300-r.funded then
   raise exception 'Inserisci una quota entro i crediti mancanti';
  end if;
  update public.wallets set credits=credits-p_amount where user_id=u and credits>=p_amount;
  if not found then raise exception 'Crediti insufficienti'; end if;
  update adriatika_private.prive_members set contributed=contributed+p_amount where room_id=r.id and user_id=u;
  update adriatika_private.prive_rooms set funded=funded+p_amount where id=r.id;
 when 'close' then
  if r.owner_id<>u then raise exception 'Solo chi ha creato il Privé può chiuderlo'; end if;
  perform adriatika_private.close_prive(r.id);
 when 'leave' then
  if r.owner_id=u then raise exception 'Usa Chiudi Privé'; end if;
  if r.funded<300 and m.contributed>0 then
   update public.wallets set credits=credits+m.contributed where user_id=u;
   update adriatika_private.prive_rooms set funded=funded-m.contributed where id=r.id;
  end if;
  update adriatika_private.prive_members set state='declined',contributed=0 where room_id=r.id and user_id=u;
 when 'messages' then
  if r.funded<>300 then raise exception 'La raccolta è ancora aperta'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) into result from (
   select msg.id,msg.sender_id,p.username,msg.body
   from adriatika_private.prive_messages msg join public.profiles p on p.id=msg.sender_id
   where msg.room_id=r.id and not exists (
    select 1 from public.blocked_users b where
    (b.blocker_id=u and b.blocked_id=msg.sender_id) or (b.blocker_id=msg.sender_id and b.blocked_id=u)
   )
   order by msg.id desc limit 60
  ) x;
  return result;
 when 'send' then
  if r.funded<>300 or public.get_moderation_status() is distinct from 'allowed' then raise exception 'Chat non disponibile'; end if;
  if body is null or char_length(body) not between 1 and 1000 then raise exception 'Scrivi un messaggio da 1 a 1000 caratteri'; end if;
  insert into adriatika_private.prive_messages(room_id,sender_id,body) values(r.id,u,body);
 else raise exception 'Azione Privé sconosciuta';
 end case;
 return null;
end;
$$;
revoke all on all functions in schema adriatika_private from public, anon, authenticated;
grant execute on function adriatika_private.prive_action(text,bigint,uuid,integer,text) to authenticated;

create function public.club_prive(
 p_action text, p_room bigint default null, p_target uuid default null,
 p_amount integer default null, p_body text default null
) returns jsonb language sql security invoker set search_path='' as $$
 select adriatika_private.prive_action(p_action,p_room,p_target,p_amount,p_body);
$$;
revoke all on function public.club_prive(text,bigint,uuid,integer,text) from public, anon, authenticated;
grant execute on function public.club_prive(text,bigint,uuid,integer,text) to authenticated;
commit;
