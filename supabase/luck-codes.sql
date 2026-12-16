-- GEN LEGENDS — codes de chance permanente
-- À exécuter une seule fois dans Supabase > SQL Editor.
alter table public.profiles
  add column if not exists luck_multiplier numeric not null default 1
  check (luck_multiplier > 0 and luck_multiplier <= 1000000);

create table if not exists public.luck_gift_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text unique not null,
  multiplier_factor numeric not null check (multiplier_factor > 0),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.luck_gift_code_redemptions (
  id uuid primary key default gen_random_uuid(),
  code_id uuid not null references public.luck_gift_codes(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  multiplier_factor numeric not null,
  redeemed_at timestamptz not null default now(),
  unique (code_id, user_id)
);

alter table public.luck_gift_codes enable row level security;
alter table public.luck_gift_code_redemptions enable row level security;
revoke all on public.luck_gift_codes from anon, authenticated;
revoke all on public.luck_gift_code_redemptions from anon, authenticated;

-- Codes à distribuer aux joueurs. Seules les empreintes sont stockées.
insert into public.luck_gift_codes (code_hash, multiplier_factor)
values
  (encode(extensions.digest('GENLUCKX5', 'sha256'), 'hex'), 5),
  (encode(extensions.digest('GENLUCKDIV30', 'sha256'), 'hex'), 1.0 / 30.0),
  (encode(extensions.digest('GL-LUCK-500-ETERNEL', 'sha256'), 'hex'), 500)
on conflict (code_hash) do nothing;

create or replace function public.redeem_luck_code(input_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  selected_code public.luck_gift_codes%rowtype;
  new_multiplier numeric;
  clean_code text := upper(regexp_replace(trim(coalesce(input_code,'')), '[^A-Z0-9_-]', '', 'g'));
begin
  if current_user_id is null then
    raise exception 'Connecte-toi pour utiliser un code.';
  end if;
  if clean_code = '' or length(clean_code) > 32 then
    raise exception 'Code invalide.';
  end if;

  select * into selected_code
  from public.luck_gift_codes
  where code_hash = encode(extensions.digest(clean_code, 'sha256'), 'hex')
    and active = true
  for update;

  if not found then
    raise exception 'Code de chance inconnu ou désactivé.';
  end if;

  if exists (
    select 1 from public.luck_gift_code_redemptions
    where code_id = selected_code.id and user_id = current_user_id
  ) then
    raise exception 'Tu as déjà utilisé ce code sur ce compte.';
  end if;

  insert into public.luck_gift_code_redemptions(code_id, user_id, multiplier_factor)
  values (selected_code.id, current_user_id, selected_code.multiplier_factor);

  update public.profiles
  set luck_multiplier = luck_multiplier * selected_code.multiplier_factor,
      updated_at = now()
  where id = current_user_id
  returning luck_multiplier into new_multiplier;

  return jsonb_build_object(
    'success', true,
    'factor_applied', selected_code.multiplier_factor,
    'luck_multiplier', new_multiplier
  );
end;
$$;

revoke all on function public.redeem_luck_code(text) from public;
grant execute on function public.redeem_luck_code(text) to authenticated;
