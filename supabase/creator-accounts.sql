-- GEN LEGENDS — Creator accounts and protected creator title
-- Run once in Supabase Dashboard > SQL Editor.
-- The two accounts are identified by their immutable player_tag, not username.

alter table public.profiles
  add column if not exists creator_role boolean not null default false;

-- Prevent normal authenticated clients from promoting themselves or changing
-- another account's creator status through the public profile update permission.
create or replace function public.protect_gen_legends_creator_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is not null and new.creator_role is distinct from old.creator_role then
    raise exception 'CREATOR_ROLE_PROTECTED';
  end if;
  return new;
end;
$$;

drop trigger if exists protect_gen_legends_creator_role on public.profiles;
create trigger protect_gen_legends_creator_role
before update of creator_role on public.profiles
for each row execute function public.protect_gen_legends_creator_role();

-- Assign the creator title only to these two exact player accounts.
update public.profiles
set creator_role = true,
    updated_at = now()
where upper(player_tag) in ('GL-C04E2936', 'GL-03F8A32A');

grant select (creator_role) on public.profiles to anon, authenticated;

-- Verify the two assignments after running the migration.
select player_tag, username, creator_role
from public.profiles
where upper(player_tag) in ('GL-C04E2936', 'GL-03F8A32A')
order by player_tag;
