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

  if not exists (
    select 1 from public.profiles
    where id = current_user_id
      and creator_role = true
      and upper(player_tag) in ('GL-C04E2936', 'GL-03F8A32A')
  ) then
    raise exception 'OWNER_CREATOR_ONLY';
  end if;

  if encode(extensions.digest(upper(btrim(coalesce(p_code, ''))), 'sha256'), 'hex')
     <> '8392d9fdfc67c623838651fbf1315951db58afc76cd8c256a7add4f6d21d0210' then
    return false;
  end if;

  update public.profiles
     set owner_badge = true
   where id = current_user_id
     and creator_role = true
     and upper(player_tag) in ('GL-C04E2936', 'GL-03F8A32A');

  return found;
end;
$$;

revoke all on function public.redeem_owner_badge(text) from public;
grant execute on function public.redeem_owner_badge(text) to authenticated;


-- OWNER is an administrator-only badge. Protect both ownership and equipping
-- against direct profile updates from authenticated clients.
create or replace function public.protect_gen_legends_owner_badge()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.creator_role is true
     and upper(coalesce(new.player_tag, '')) not in ('GL-C04E2936', 'GL-03F8A32A') then
    raise exception 'CREATOR_ROLE_PROTECTED';
  end if;

  if new.owner_badge is true and new.creator_role is not true then
    raise exception 'OWNER_BADGE_CREATOR_ONLY';
  end if;

  if new.equipped_badge = 'owner'
     and (new.creator_role is not true or new.owner_badge is not true) then
    raise exception 'OWNER_BADGE_CREATOR_ONLY';
  end if;

  return new;
end;
$$;

revoke all on function public.protect_gen_legends_owner_badge() from public;

drop trigger if exists protect_gen_legends_owner_badge on public.profiles;
create trigger protect_gen_legends_owner_badge
before insert or update of owner_badge, equipped_badge, creator_role, player_tag
on public.profiles
for each row execute function public.protect_gen_legends_owner_badge();

-- Remove any legacy OWNER entitlement/equipment from non-administrator accounts.
update public.profiles
set owner_badge = false,
    equipped_badge = case when equipped_badge = 'owner' then null else equipped_badge end
where creator_role is distinct from true
  and (owner_badge is true or equipped_badge = 'owner');

-- Ensure every creator administrator is eligible for the exclusive badge.
update public.profiles
set owner_badge = true
where creator_role is true and owner_badge is distinct from true;
