-- GEN LEGENDS — bannissements sécurisés et attribution du pseudo admin sur les cadeaux
create table if not exists public.admin_gift_notifications (
 id bigint generated always as identity primary key,
 recipient_id uuid not null references public.profiles(id) on delete cascade,
 message text not null,
 created_at timestamptz not null default now()
);
create index if not exists admin_gift_notifications_recipient_created_idx
 on public.admin_gift_notifications(recipient_id, created_at desc);
alter table public.admin_gift_notifications enable row level security;
revoke all on public.admin_gift_notifications from anon, authenticated;
grant select on public.admin_gift_notifications to authenticated;
drop policy if exists "Players read their admin gift notifications" on public.admin_gift_notifications;
create policy "Players read their admin gift notifications"
 on public.admin_gift_notifications for select to authenticated
 using (recipient_id = auth.uid());

do $$
begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='admin_gift_notifications') then
  alter publication supabase_realtime add table public.admin_gift_notifications;
 end if;
end $$;

alter table public.profiles
  add column if not exists banned_until timestamptz,
  add column if not exists ban_reason text;

alter table public.admin_gift_notifications
  add column if not exists sender_name text not null default 'Administration';

create or replace function public.set_gen_legends_gift_sender()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
 select coalesce(nullif(btrim(p.username), ''), nullif(btrim(p.player_tag), ''), 'Administration')
 into new.sender_name
 from public.profiles p where p.id = auth.uid();
 if new.sender_name is null or btrim(new.sender_name) = '' then
  new.sender_name := 'Administration';
 end if;
 return new;
end;
$$;
drop trigger if exists set_gen_legends_gift_sender on public.admin_gift_notifications;
create trigger set_gen_legends_gift_sender
before insert on public.admin_gift_notifications
for each row execute function public.set_gen_legends_gift_sender();
revoke all on function public.set_gen_legends_gift_sender() from public;

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

create or replace function private.gen_legends_player_allowed()
returns boolean language sql stable security definer set search_path = ''
as $
 select coalesce(
  (select p.banned_until is null or p.banned_until <= now()
   from public.profiles p where p.id = auth.uid()),
  false
 );
$;
revoke all on function private.gen_legends_player_allowed() from public;
grant execute on function private.gen_legends_player_allowed() to authenticated;

create or replace function public.get_gen_legends_my_ban_status()
returns table(is_banned boolean, banned_until timestamptz, ban_reason text)
language sql stable security definer set search_path = ''
as $$
 select coalesce(p.banned_until > now(), false), p.banned_until, p.ban_reason
 from public.profiles p where p.id = auth.uid();
$$;
revoke all on function public.get_gen_legends_my_ban_status() from public;
grant execute on function public.get_gen_legends_my_ban_status() to authenticated;

create or replace function public.protect_gen_legends_moderation_fields()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if auth.uid() is not null and auth.uid() = old.id
   and (new.banned_until is distinct from old.banned_until
        or new.ban_reason is distinct from old.ban_reason) then
  raise exception 'MODERATION_FIELDS_PROTECTED';
 end if;
 return new;
end;
$$;
drop trigger if exists protect_gen_legends_moderation_fields on public.profiles;
create trigger protect_gen_legends_moderation_fields
before update on public.profiles
for each row execute function public.protect_gen_legends_moderation_fields();

drop policy if exists gen_legends_unbanned_profile_select on public.profiles;
create policy gen_legends_unbanned_profile_select
on public.profiles as restrictive for select to authenticated
using (private.gen_legends_player_allowed());
drop policy if exists gen_legends_unbanned_profile_update on public.profiles;
create policy gen_legends_unbanned_profile_update
on public.profiles as restrictive for update to authenticated
using (private.gen_legends_player_allowed())
with check (private.gen_legends_player_allowed());

drop policy if exists gen_legends_unbanned_saves_select on public.game_saves;
create policy gen_legends_unbanned_saves_select
on public.game_saves as restrictive for select to authenticated
using (private.gen_legends_player_allowed());
drop policy if exists gen_legends_unbanned_saves_insert on public.game_saves;
create policy gen_legends_unbanned_saves_insert
on public.game_saves as restrictive for insert to authenticated
with check (private.gen_legends_player_allowed());
drop policy if exists gen_legends_unbanned_saves_update on public.game_saves;
create policy gen_legends_unbanned_saves_update
on public.game_saves as restrictive for update to authenticated
using (private.gen_legends_player_allowed())
with check (private.gen_legends_player_allowed());

drop policy if exists gen_legends_unbanned_chat_select on public.chat_messages;
create policy gen_legends_unbanned_chat_select
on public.chat_messages as restrictive for select to authenticated
using (private.gen_legends_player_allowed());
drop policy if exists gen_legends_unbanned_chat_insert on public.chat_messages;
create policy gen_legends_unbanned_chat_insert
on public.chat_messages as restrictive for insert to authenticated
with check (private.gen_legends_player_allowed());

drop policy if exists gen_legends_unbanned_gifts_select on public.admin_gift_notifications;
create policy gen_legends_unbanned_gifts_select
on public.admin_gift_notifications as restrictive for select to authenticated
using (private.gen_legends_player_allowed());

create or replace function public.creator_admin_ban_player(
 p_player_tag text, p_banned boolean default true, p_days integer default 7
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
 v_admin uuid := auth.uid();
 v_target uuid;
 v_target_is_creator boolean;
 v_until timestamptz;
 v_admin_name text;
begin
 if v_admin is null or not exists (
  select 1 from public.profiles
  where id=v_admin and creator_role=true
    and (banned_until is null or banned_until <= now())
 ) then
  raise exception 'CREATOR_ONLY';
 end if;

 select id, creator_role into v_target, v_target_is_creator
 from public.profiles
 where upper(player_tag)=upper(btrim(coalesce(p_player_tag,'')))
 for update;
 if v_target is null then raise exception 'PLAYER_NOT_FOUND'; end if;
 if v_target=v_admin then raise exception 'CANNOT_BAN_SELF'; end if;
 if coalesce(v_target_is_creator,false) then raise exception 'CANNOT_BAN_CREATOR'; end if;

 select coalesce(nullif(btrim(username),''),player_tag,'Administration')
 into v_admin_name from public.profiles where id=v_admin;

 if p_banned then
  if p_days is null or p_days<0 or p_days>36500 then raise exception 'INVALID_BAN_DURATION'; end if;
  v_until := case when p_days=0 then now()+interval '100 years'
                  else now()+make_interval(days=>p_days) end;
  update public.profiles
   set banned_until=v_until, ban_reason='Banni par '||v_admin_name, updated_at=now()
   where id=v_target;
  update auth.users set banned_until=v_until where id=v_target;
  delete from auth.sessions where user_id=v_target;
  insert into public.creator_admin_audit(creator_id,target_id,action,details)
   values(v_admin,v_target,'ban_player',jsonb_build_object('days',p_days,'banned_until',v_until,'admin',v_admin_name));
  return jsonb_build_object('success',true,'banned',true,'banned_until',v_until,'player_tag',upper(btrim(p_player_tag)));
 else
  update public.profiles set banned_until=null,ban_reason=null,updated_at=now() where id=v_target;
  update auth.users set banned_until=null where id=v_target;
  delete from auth.sessions where user_id=v_target;
  insert into public.creator_admin_audit(creator_id,target_id,action,details)
   values(v_admin,v_target,'unban_player',jsonb_build_object('admin',v_admin_name));
  return jsonb_build_object('success',true,'banned',false,'player_tag',upper(btrim(p_player_tag)));
 end if;
end;
$$;
revoke all on function public.creator_admin_ban_player(text,boolean,integer) from public;
grant execute on function public.creator_admin_ban_player(text,boolean,integer) to authenticated;

drop function if exists public.gen_legends_player_allowed();
