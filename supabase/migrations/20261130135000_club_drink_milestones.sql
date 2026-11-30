begin;

select pg_advisory_xact_lock(44001);

create table public.club_drink_progress (
 session_id bigint references public.club_sessions(id),
 user_id uuid references public.profiles(id) on delete cascade,
 product_id bigint references public.products(id),
 quantity integer not null check (quantity > 0),
 primary key (session_id,user_id,product_id)
);
alter table public.club_drink_progress enable row level security;
revoke all on public.club_drink_progress from public, anon, authenticated;
grant select on public.club_drink_progress to authenticated;
create policy read_own_drink_progress on public.club_drink_progress
 for select to authenticated using (user_id=(select auth.uid()));

insert into public.club_drink_progress(session_id,user_id,product_id,quantity)
select g.session_id,g.receiver_id,g.product_id,count(*)::integer
from public.gifts g join public.club_sessions s on s.id=g.session_id
join public.profiles p on p.id=g.receiver_id
where s.ended_at is null and g.status='accepted'
group by g.session_id,g.receiver_id,g.product_id;

create or replace function public.announce_pink_bunny()
returns trigger language plpgsql security definer set search_path='' as $$
declare
 v_drink text;
 v_icon text;
 v_suffix text;
 v_milestone text;
 v_quantity integer;
 v_base integer;
 v_bonus integer;
begin
 if old.status <> 'pending' or new.status <> 'accepted' then return new; end if;
 select name into v_drink from public.products where id=new.product_id;

 case v_drink
  when 'Chupito' then
   v_icon := '🥃'; v_suffix := ' si è appena sparato un chupito!'; v_base := 1;
  when 'Birra' then
   v_icon := '🍺'; v_suffix := ' si è appena scolato una birra!'; v_base := 2;
  when 'Angelo Azzurro' then
   v_icon := '🍹'; v_suffix := ' si è appena bevuto un Angelo Azzurro!'; v_base := 3;
  when 'Pink Bunny' then
   v_icon := '🐰'; v_suffix := ' si è appena calato un Pink Bunny!'; v_base := 5;
  else return new;
 end case;

 insert into public.club_drink_progress as progress(session_id,user_id,product_id,quantity)
 values(new.session_id,new.receiver_id,new.product_id,1)
 on conflict (session_id,user_id,product_id)
 do update set quantity=progress.quantity+1
 returning quantity into v_quantity;

 select m.bonus,m.suffix into v_bonus,v_milestone
 from (values
  ('Chupito',5,5,' è in pompa!'),
  ('Chupito',10,10,' sta volando!'),
  ('Chupito',11,0,' è in coma etilico virtuale. Schermata blu!'),
  ('Birra',3,5,' ha messo il jukebox in modalità repeat!'),
  ('Birra',6,10,' ha fatto saltare il contatore del bancone!'),
  ('Angelo Azzurro',3,5,' ha sbloccato la modalità Eurodance!'),
  ('Angelo Azzurro',5,10,' è finito nella Top 10 del Festivalbar!'),
  ('Pink Bunny',3,10,' ha mandato la pista in modalità Bunny Rave!'),
  ('Pink Bunny',5,20,' ha sfondato la classifica di Hit Mania Dance!'),
  ('Pink Bunny',6,0,' è in overdose di Pink Bunny. Il Tamagotchi chiede aiuto!')
 ) m(drink,quantity,bonus,suffix)
 where m.drink=v_drink and m.quantity=v_quantity;

 update public.wallets set pista_points=pista_points+v_base+coalesce(v_bonus,0)
 where user_id=new.receiver_id;

 perform public.round_system_message(new.receiver_id,v_icon || ' ' ||
  (select username from public.profiles where id=new.receiver_id) || coalesce(v_milestone,v_suffix) ||
  case when v_bonus>0 then ' +'||v_bonus||' Punti Pista bonus!' else '' end);
 return new;
end;
$$;

commit;
