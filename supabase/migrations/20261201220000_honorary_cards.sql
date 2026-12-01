begin;

alter table adriatika_private.honorary_invites alter column recipient_email drop not null;

create function public.create_honorary_card()
returns text language plpgsql security definer set search_path = '' as $$
declare
    code text := left(replace(gen_random_uuid()::text, '-', ''), 12)
              || left(replace(gen_random_uuid()::text, '-', ''), 12);
begin
    if auth.uid() is null or not public.is_admin() then
        raise exception 'Accesso riservato al DJ';
    end if;
    insert into adriatika_private.honorary_invites (token_hash, recipient_email)
    values (sha256(convert_to(code, 'UTF8')), null);
    return code;
end;
$$;

revoke all on function public.create_honorary_card() from public, anon, authenticated;
grant execute on function public.create_honorary_card() to authenticated;

CREATE OR REPLACE FUNCTION public.redeem_honorary_invite(p_token text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    member uuid := auth.uid();
    invite adriatika_private.honorary_invites%rowtype;
begin
    if member is null or not public.can_access_club() then
        raise exception 'Accesso negato';
    end if;
    if p_token is null or p_token !~ '^([a-f0-9]{24}|[a-f0-9]{64})$' then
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
          and (invite.recipient_email is null or lower(email) = invite.recipient_email)
    ) then
        return 'wrong_account';
    end if;
    update adriatika_private.honorary_invites
    set redeemed_by = member, redeemed_at = now()
    where id = invite.id;
    return 'redeemed';
end;
$function$;

commit;
