-- GEN LEGENDS — Secure OWNER badge redemption
-- Run after schema.sql. Safe to run again.

alter table public.profiles
  add column if not exists owner_badge boolean not null default false;

create or replace function public.redeem_owner_badge(p_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
begin
  if current_user_id is null then
    raise exception 'OWNER_AUTH_REQUIRED';
  end if;

  if encode(extensions.digest(upper(btrim(coalesce(p_code, ''))), 'sha256'), 'hex')
     <> '8392d9fdfc67c623838651fbf1315951db58afc76cd8c256a7add4f6d21d0210' then
    return false;
  end if;

  update public.profiles
     set owner_badge = true
   where id = current_user_id;

  return found;
end;
$$;

revoke all on function public.redeem_owner_badge(text) from public;
grant execute on function public.redeem_owner_badge(text) to authenticated;
