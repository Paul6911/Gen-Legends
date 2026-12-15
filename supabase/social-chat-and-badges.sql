-- GEN LEGENDS — Public equipped badges and global player chat
-- Run after schema.sql (and after any existing Supabase migrations).

alter table public.profiles
  add column if not exists equipped_badge text;

create table if not exists public.chat_messages (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  message text not null check (char_length(message) between 1 and 300),
  created_at timestamptz not null default now()
);

create index if not exists chat_messages_created_at_idx
  on public.chat_messages (created_at desc);

alter table public.chat_messages enable row level security;
grant select, insert on public.chat_messages to authenticated;
grant usage, select on sequence public.chat_messages_id_seq to authenticated;

drop policy if exists "Signed-in players can read chat" on public.chat_messages;
create policy "Signed-in players can read chat"
  on public.chat_messages for select to authenticated
  using (true);

drop policy if exists "Players can send their own chat messages" on public.chat_messages;
create policy "Players can send their own chat messages"
  on public.chat_messages for insert to authenticated
  with check (auth.uid() = user_id);

create or replace function public.validate_gen_legends_chat_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.message := btrim(coalesce(new.message, ''));
  if auth.uid() is null or new.user_id <> auth.uid() then
    raise exception 'CHAT_AUTH_REQUIRED';
  end if;
  if char_length(new.message) < 1 or char_length(new.message) > 300 then
    raise exception 'CHAT_INVALID_LENGTH';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(new.user_id::text, 0));
  if exists (
    select 1 from public.chat_messages
    where user_id = new.user_id
      and created_at > now() - interval '2 seconds'
  ) then
    raise exception 'CHAT_RATE_LIMIT';
  end if;
  return new;
end;
$$;

drop trigger if exists validate_gen_legends_chat_message on public.chat_messages;
create trigger validate_gen_legends_chat_message
before insert on public.chat_messages
for each row execute function public.validate_gen_legends_chat_message();

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'chat_messages'
  ) then
    alter publication supabase_realtime add table public.chat_messages;
  end if;
end $$;
