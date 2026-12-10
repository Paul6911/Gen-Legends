-- GEN LEGENDS — Supabase schema
-- Run this file once in Supabase Dashboard > SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  player_tag text unique not null default ('GL-' || upper(substr(encode(gen_random_bytes(5),'hex'),1,8))),
  username text not null default 'Invocateur' check (char_length(username) between 2 and 18),
  level integer not null default 1 check (level >= 1),
  xp integer not null default 0 check (xp >= 0),
  fragments integer not null default 0 check (fragments >= 0),
  rolls integer not null default 0 check (rolls >= 0),
  creatures_count integer not null default 0 check (creatures_count >= 0),
  boss_wins integer not null default 0 check (boss_wins >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.create_profile_for_user()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.profiles (id, username)
  values (new.id, coalesce(nullif(new.raw_user_meta_data->>'username',''), 'Invocateur'))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_gen_legends on auth.users;
create trigger on_auth_user_created_gen_legends
after insert on auth.users
for each row execute procedure public.create_profile_for_user();

create table if not exists public.friend_requests (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  receiver_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint no_self_friend_request check (sender_id <> receiver_id),
  constraint unique_friend_direction unique (sender_id, receiver_id)
);

create table if not exists public.gift_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text unique not null,
  fragments_reward integer not null check (fragments_reward > 0),
  max_uses integer check (max_uses is null or max_uses > 0),
  uses integer not null default 0 check (uses >= 0),
  active boolean not null default true,
  expires_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.gift_code_redemptions (
  id uuid primary key default gen_random_uuid(),
  code_id uuid not null references public.gift_codes(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  fragments_awarded integer not null,
  redeemed_at timestamptz not null default now(),
  unique (code_id, user_id)
);

create table if not exists public.game_saves (
  user_id uuid primary key references auth.users(id) on delete cascade,
  save_data jsonb not null,
  updated_at timestamptz not null default now(),
  constraint game_saves_object check (jsonb_typeof(save_data) = 'object')
);

grant select, insert, update on table public.game_saves to authenticated;
alter table public.game_saves enable row level security;

drop policy if exists "Players read their own game save" on public.game_saves;
create policy "Players read their own game save"
  on public.game_saves for select to authenticated
  using (auth.uid() = user_id);

drop policy if exists "Players create their own game save" on public.game_saves;
create policy "Players create their own game save"
  on public.game_saves for insert to authenticated
  with check (auth.uid() = user_id);

drop policy if exists "Players update their own game save" on public.game_saves;
create policy "Players update their own game save"
  on public.game_saves for update to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- Table privileges required by the browser client (RLS still controls which rows are accessible).
grant select on table public.profiles to anon, authenticated;
grant update on table public.profiles to authenticated;
grant select, insert, update on table public.friend_requests to authenticated;

alter table public.profiles enable row level security;
alter table public.friend_requests enable row level security;
alter table public.gift_codes enable row level security;
alter table public.gift_code_redemptions enable row level security;

drop policy if exists "Public profiles are readable" on public.profiles;
create policy "Public profiles are readable" on public.profiles for select using (true);
drop policy if exists "Players update their own profile" on public.profiles;
create policy "Players update their own profile" on public.profiles for update to authenticated using (auth.uid() = id) with check (auth.uid() = id);

drop policy if exists "Players read their requests" on public.friend_requests;
create policy "Players read their requests" on public.friend_requests for select to authenticated using (auth.uid() = sender_id or auth.uid() = receiver_id);
drop policy if exists "Players send requests" on public.friend_requests;
create policy "Players send requests" on public.friend_requests for insert to authenticated with check (auth.uid() = sender_id and status = 'pending');
drop policy if exists "Recipients respond to requests" on public.friend_requests;
create policy "Recipients respond to requests" on public.friend_requests for update to authenticated using (auth.uid() = receiver_id) with check (auth.uid() = receiver_id and status in ('accepted','declined'));

-- Codes and redemption records are intentionally not directly readable/writable by clients.
-- Only this server-side function can validate a code and award fragments.
create or replace function public.redeem_gift_code(input_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  selected_code public.gift_codes%rowtype;
  clean_code text := upper(regexp_replace(trim(coalesce(input_code,'')), '[^A-Z0-9_-]', '', 'g'));
begin
  if current_user_id is null then
    raise exception 'Connecte-toi pour utiliser un code.';
  end if;
  if clean_code = '' or length(clean_code) > 32 then
    raise exception 'Code invalide.';
  end if;

  select * into selected_code
  from public.gift_codes
  where code_hash = encode(digest(clean_code, 'sha256'), 'hex')
    and active = true
    and (expires_at is null or expires_at > now())
    and (max_uses is null or uses < max_uses)
  for update;

  if not found then
    raise exception 'Code inconnu, expiré ou épuisé.';
  end if;

  if exists (
    select 1 from public.gift_code_redemptions
    where code_id = selected_code.id and user_id = current_user_id
  ) then
    raise exception 'Tu as déjà utilisé ce code.';
  end if;

  insert into public.gift_code_redemptions(code_id, user_id, fragments_awarded)
  values (selected_code.id, current_user_id, selected_code.fragments_reward);

  update public.gift_codes set uses = uses + 1 where id = selected_code.id;
  update public.profiles set fragments = fragments + selected_code.fragments_reward, updated_at = now()
  where id = current_user_id;

  return jsonb_build_object('success', true, 'fragments_awarded', selected_code.fragments_reward);
end;
$$;

revoke all on function public.redeem_gift_code(text) from public;
grant execute on function public.redeem_gift_code(text) to authenticated;
