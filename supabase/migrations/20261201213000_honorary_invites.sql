begin;

create schema if not exists adriatika_private;

create table adriatika_private.honorary_invites (
    id bigint generated always as identity primary key,
    token_hash bytea unique not null,
    recipient_email text not null,
    created_at timestamptz not null default now(),
    redeemed_at timestamptz,
    redeemed_by uuid references public.profiles(id) on delete set null,
    revoked_at timestamptz
);

alter table adriatika_private.honorary_invites enable row level security;
revoke all on adriatika_private.honorary_invites from public, anon, authenticated;
create index honorary_invites_active_member
    on adriatika_private.honorary_invites (redeemed_by)
    where redeemed_by is not null and revoked_at is null;

create function adriatika_private.is_honorary(p_user uuid)
returns boolean language sql stable set search_path = '' as $$
    select exists (
        select 1 from adriatika_private.honorary_invites
        where redeemed_by = p_user and revoked_at is null
    );
$$;
revoke all on function adriatika_private.is_honorary(uuid) from public, anon, authenticated;

create function public.create_honorary_invite(p_email text)
returns text language plpgsql security definer set search_path = '' as $$
declare
    email_address text := lower(btrim(p_email));
    token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
    if auth.uid() is null or not public.is_admin() then
        raise exception 'Accesso riservato al DJ';
    end if;
    if email_address is null or length(email_address) > 254
        or email_address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' then
        raise exception 'Inserisci un indirizzo email valido';
    end if;
    insert into adriatika_private.honorary_invites (token_hash, recipient_email)
    values (sha256(convert_to(token, 'UTF8')), email_address);
    return token;
end;
$$;

create function public.redeem_honorary_invite(p_token text)
returns text language plpgsql security definer set search_path = '' as $$
declare
    member uuid := auth.uid();
    invite adriatika_private.honorary_invites%rowtype;
begin
    if member is null or not public.can_access_club() then
        raise exception 'Accesso negato';
    end if;
    if p_token is null or p_token !~ '^[a-f0-9]{64}$' then
        return 'unavailable';
    end if;
    select * into invite from adriatika_private.honorary_invites
    where token_hash = sha256(convert_to(p_token, 'UTF8'))
    for update;
    if not found or invite.revoked_at is not null then
        return 'unavailable';
    end if;
    if invite.redeemed_at is not null then
        return case when invite.redeemed_by = member then 'already_active' else 'unavailable' end;
    end if;
    if not exists (
        select 1 from auth.users
        where id = member and email_confirmed_at is not null
          and lower(email) = invite.recipient_email
    ) then
        return 'wrong_account';
    end if;
    update adriatika_private.honorary_invites
    set redeemed_by = member, redeemed_at = now()
    where id = invite.id;
    return 'redeemed';
end;
$$;

create function public.honorary_members()
returns setof uuid language sql stable security definer set search_path = '' as $$
    select distinct redeemed_by from adriatika_private.honorary_invites
    where redeemed_by is not null and revoked_at is null and public.can_access_club();
$$;

create function public.list_honorary_invites()
returns table (id bigint, recipient_email text, redeemed_at timestamptz, revoked_at timestamptz)
language sql stable security definer set search_path = '' as $$
    select i.id, i.recipient_email, i.redeemed_at, i.revoked_at
    from adriatika_private.honorary_invites i
    where public.is_admin()
    order by i.id desc;
$$;

create function public.revoke_honorary_invite(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
    if auth.uid() is null or not public.is_admin() then
        raise exception 'Accesso riservato al DJ';
    end if;
    perform pg_advisory_xact_lock(44001);
    update adriatika_private.honorary_invites
    set revoked_at = now() where id = p_id and revoked_at is null;
end;
$$;

revoke all on function public.create_honorary_invite(text), public.redeem_honorary_invite(text),
    public.honorary_members(), public.list_honorary_invites(), public.revoke_honorary_invite(bigint)
    from public, anon, authenticated;
grant execute on function public.create_honorary_invite(text), public.redeem_honorary_invite(text),
    public.honorary_members(), public.list_honorary_invites(), public.revoke_honorary_invite(bigint)
    to authenticated;

CREATE OR REPLACE FUNCTION public.send_gift(p_receiver uuid, p_product bigint, p_free boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_sender uuid := auth.uid();
    v_session bigint;
    v_price integer;
    v_name text;
    v_gift bigint;
begin
    if v_sender is null then
        raise exception 'Accesso richiesto';
    end if;

    perform pg_advisory_xact_lock(44001);

    select id into v_session
    from public.club_sessions
    where ended_at is null;

    if v_session is null then
        raise exception 'La discoteca è chiusa';
    end if;

    if not exists (
        select 1 from public.profiles
        where id = v_sender
    ) then
        raise exception 'Profilo non trovato';
    end if;

    if not exists (
        select 1 from public.profiles
        where id = p_receiver
    ) then
        raise exception 'Destinatario non trovato';
    end if;

    select price, name into v_price, v_name
    from public.products
    where id = p_product and active = true;

    if not found then
        raise exception 'Prodotto non disponibile';
    end if;

    if public.is_admin() then

        v_price := 0;
        p_free := false;

    elsif adriatika_private.is_honorary(v_sender) then
        if not public.can_access_club() then
            raise exception 'Accesso negato';
        end if;
        v_price := 0;
        p_free := false;

    elsif p_free then

        if v_name <> 'Chupito' then
            raise exception 'Omaggio non valido';
        end if;

        if v_sender = p_receiver then
            raise exception 'Devi offrirlo a un altro utente';
        end if;

        insert into public.free_chupitos
            (session_id, user_id, status)
        values
            (v_session, v_sender, 'available')
        on conflict do nothing;

        update public.free_chupitos
        set status = 'pending'
        where session_id = v_session
          and user_id = v_sender
          and status = 'available';

        if not found then
            raise exception 'Omaggio già utilizzato o in attesa';
        end if;

        v_price := 0;

    else

        update public.wallets
        set credits = credits - v_price
        where user_id = v_sender
          and credits >= v_price;

        if not found then
            raise exception 'Crediti insufficienti';
        end if;

    end if;

    insert into public.gifts (
        sender_id,
        receiver_id,
        product_id,
        price,
        status,
        session_id,
        is_free
    )
    values (
        v_sender,
        p_receiver,
        p_product,
        v_price,
        'pending',
        v_session,
        coalesce(p_free, false)
    )
    returning id into v_gift;

    return v_gift;
end;
$function$;
CREATE OR REPLACE FUNCTION public.offer_round(p_product bigint, p_quantity integer)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare u uuid:=auth.uid(); s bigint; p integer; n text; d text; r bigint; begin
 if u is null or public.get_moderation_status() is distinct from 'allowed' or p_quantity is null or p_quantity not between 2 and 4 then raise exception 'Operazione non consentita'; end if;
 perform pg_advisory_xact_lock(44001);
 select id into s from public.club_sessions where ended_at is null;
 if s is null then raise exception 'Serata chiusa'; end if;
 select price,name into p,d from public.products where id=p_product and active;
 if not found then raise exception 'Drink non disponibile'; end if;
 select username into n from public.profiles where id=u;
 if public.is_admin() or adriatika_private.is_honorary(u) then p:=0; end if;
 if exists(select 1 from public.public_rounds where sender_id=u and session_id=s and remaining>0) then raise exception 'Hai già un giro in corso'; end if;
 update public.wallets set credits=credits-p*p_quantity where user_id=u and credits>=p*p_quantity;
 if not found then raise exception 'Crediti insufficienti'; end if;
 insert into public.public_rounds(session_id,sender_id,product_id,quantity,remaining,unit_price) values(s,u,p_product,p_quantity,p_quantity,p) returning id into r;
 perform public.round_system_message(u,'🍻 '||n||' offre un giro di '||p_quantity||' × '||d||'! Accetta nella chat della pista.'); return r;
end;$function$;

create function public.honorary_bar_order(p_product bigint, p_receiver uuid, p_quantity integer)
returns bigint language plpgsql security definer set search_path = '' as $$
begin
    perform pg_advisory_xact_lock(44001);
    if not public.can_access_club() or not adriatika_private.is_honorary(auth.uid()) then
        raise exception 'Il badge Membro onorario non è attivo';
    end if;
    if p_receiver is null then
        return public.offer_round(p_product, p_quantity);
    end if;
    return public.send_gift(p_receiver, p_product, false);
end;
$$;
revoke all on function public.honorary_bar_order(bigint, uuid, integer) from public, anon, authenticated;
grant execute on function public.honorary_bar_order(bigint, uuid, integer) to authenticated;

commit;
