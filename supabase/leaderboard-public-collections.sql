-- GEN LEGENDS — Public collections and player leaderboard
-- Run after schema.sql, social-chat-and-badges.sql and owner-badge.sql.

alter table public.profiles
  add column if not exists public_cards jsonb not null default '[]'::jsonb,
  add column if not exists rare_cards_count integer not null default 0,
  add column if not exists monarque_count integer not null default 0,
  add column if not exists total_card_copies integer not null default 0;

alter table public.profiles
  drop constraint if exists profiles_public_cards_array_check;
alter table public.profiles
  add constraint profiles_public_cards_array_check
  check (jsonb_typeof(public_cards) = 'array');

alter table public.profiles
  drop constraint if exists profiles_rare_cards_count_check;
alter table public.profiles
  add constraint profiles_rare_cards_count_check check (rare_cards_count >= 0);

alter table public.profiles
  drop constraint if exists profiles_monarque_count_check;
alter table public.profiles
  add constraint profiles_monarque_count_check check (monarque_count >= 0);

alter table public.profiles
  drop constraint if exists profiles_total_card_copies_check;
alter table public.profiles
  add constraint profiles_total_card_copies_check check (total_card_copies >= 0);

create index if not exists profiles_level_leaderboard_idx
  on public.profiles (level desc, updated_at desc);
create index if not exists profiles_rare_cards_leaderboard_idx
  on public.profiles (rare_cards_count desc, level desc);
create index if not exists profiles_monarque_leaderboard_idx
  on public.profiles (monarque_count desc, level desc);
create index if not exists profiles_collection_leaderboard_idx
  on public.profiles (creatures_count desc, level desc);

grant select on public.profiles to anon, authenticated;
grant update on public.profiles to authenticated;
