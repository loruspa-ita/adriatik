begin;
-- Round operations share the existing club lock.
create table public.public_rounds (
 id bigint generated always as identity primary key, session_id bigint not null references public.club_sessions(id),
 sender_id uuid not null references public.profiles(id), product_id bigint not null references public.products(id),
 quantity integer not null check(quantity between 2 and 4), remaining integer not null check(remaining>=0 and remaining<=quantity),
 unit_price integer not null check(unit_price>=0), created_at timestamptz not null default now());
create table public.round_claims(round_id bigint references public.public_rounds(id), user_id uuid references public.profiles(id), thanked boolean not null default false, primary key(round_id,user_id));
alter table public.public_rounds enable row level security;
alter table public.round_claims enable row level security;
revoke all on public.public_rounds,public.round_claims from public,anon,authenticated;
grant select on public.public_rounds,public.round_claims to authenticated;
create policy round_read on public.public_rounds for select to authenticated using(public.can_access_club() and exists(select 1 from public.club_sessions s where s.id=session_id and s.ended_at is null));
create policy claim_read on public.round_claims for select to authenticated using(user_id=auth.uid() and public.can_access_club());
-- Keep existing chat moderation and rate limiting in force.
create function public.round_system_message(p_user uuid, p_text text)
returns void language plpgsql security definer set search_path='' as $$
begin
 insert into public.messages(user_id,message) values(p_user,left(p_text,300));
exception when raise_exception then
 return;
end;
$$;
revoke all on function public.round_system_message(uuid,text) from public,anon,authenticated;
create function public.offer_round(p_product bigint,p_quantity integer) returns bigint language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid(); s bigint; p integer; n text; d text; r bigint; begin
 if u is null or public.get_moderation_status() is distinct from 'allowed' or p_quantity is null or p_quantity not between 2 and 4 then raise exception 'Operazione non consentita'; end if;
 perform pg_advisory_xact_lock(44001);
 select id into s from public.club_sessions where ended_at is null;
 if s is null then raise exception 'Serata chiusa'; end if;
 select price,name into p,d from public.products where id=p_product and active;
 if not found then raise exception 'Drink non disponibile'; end if;
 select username into n from public.profiles where id=u;
 if public.is_admin() then p:=0; end if;
 if exists(select 1 from public.public_rounds where sender_id=u and session_id=s and remaining>0) then raise exception 'Hai già un giro in corso'; end if;
 update public.wallets set credits=credits-p*p_quantity where user_id=u and credits>=p*p_quantity;
 if not found then raise exception 'Crediti insufficienti'; end if;
 insert into public.public_rounds(session_id,sender_id,product_id,quantity,remaining,unit_price) values(s,u,p_product,p_quantity,p_quantity,p) returning id into r;
 perform public.round_system_message(u,'🍻 '||n||' offre un giro di '||p_quantity||' × '||d||'! Accetta nella chat della pista.'); return r;
end;$$;
create function public.claim_round(p_round bigint) returns text language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid(); r public.public_rounds%rowtype; d text; n text; g bigint; begin
 if u is null or not public.can_access_club() then raise exception 'Accesso negato'; end if;
 perform pg_advisory_xact_lock(44001);
 select * into r from public.public_rounds where id=p_round;
 if not found or r.remaining<=0 or r.sender_id=u or not exists(select 1 from public.club_sessions where id=r.session_id and ended_at is null) then raise exception 'Giro non disponibile'; end if;
 if exists(select 1 from public.blocked_users where (blocker_id=u and blocked_id=r.sender_id) or (blocker_id=r.sender_id and blocked_id=u)) then raise exception 'Giro non disponibile'; end if;
 insert into public.round_claims(round_id,user_id) values(r.id,u) on conflict do nothing;
 if not found then raise exception 'Hai già accettato questo giro'; end if;
 update public.public_rounds set remaining=remaining-1 where id=r.id;
 insert into public.gifts(sender_id,receiver_id,product_id,price,status,session_id,is_free,responded_at) values(r.sender_id,u,r.product_id,0,'pending',r.session_id,false,null) returning id into g;
 -- Consume through the existing announcement trigger, using the inserted gift ID.
 update public.gifts set status='accepted',responded_at=now() where id=g;
 select name into d from public.products where id=r.product_id;
 if r.remaining=1 then perform public.round_system_message(r.sender_id,'🍻 Giro terminato! Tutte le consumazioni sono state accettate.'); end if;
 return d;
end;$$;
create function public.thank_round(p_round bigint) returns void language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid(); n text; giver text; begin
 if u is null or public.get_moderation_status() is distinct from 'allowed' then raise exception 'Accesso negato'; end if;
 perform pg_advisory_xact_lock(44001);
 select p.username into giver from public.public_rounds r join public.profiles p on p.id=r.sender_id join public.club_sessions s on s.id=r.session_id where r.id=p_round and s.ended_at is null;
 if not found then raise exception 'Giro terminato'; end if;
 update public.round_claims set thanked=true where round_id=p_round and user_id=u and not thanked;
 if not found then raise exception 'Ringraziamento non disponibile'; end if;
 select username into n from public.profiles where id=u;
 perform public.round_system_message(u,'❤️ '||n||' ringrazia '||giver||' per il giro!');
end;$$;
create function public.refund_rounds_on_close() returns trigger language plpgsql security definer set search_path='' as $$begin
 if old.ended_at is null and new.ended_at is not null then
 update public.wallets w set credits=w.credits+x.refund from (select sender_id,sum(remaining*unit_price)::integer refund from public.public_rounds where session_id=new.id and remaining>0 group by sender_id) x where w.user_id=x.sender_id;
 update public.public_rounds set remaining=0 where session_id=new.id and remaining>0;
 end if; return new;end;$$;
create trigger refund_rounds_on_close after update of ended_at on public.club_sessions for each row execute function public.refund_rounds_on_close();
revoke all on function public.offer_round(bigint,integer),public.claim_round(bigint),public.thank_round(bigint),public.refund_rounds_on_close() from public,anon,authenticated;
grant execute on function public.offer_round(bigint,integer),public.claim_round(bigint),public.thank_round(bigint) to authenticated;
commit;
