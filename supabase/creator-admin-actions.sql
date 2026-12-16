-- GEN LEGENDS — Secure creator administration
-- Run after creator-accounts.sql, social-chat-and-badges.sql and leaderboard-public-collections.sql.

alter table public.profiles add column if not exists luck_multiplier numeric not null default 1 check (luck_multiplier > 0 and luck_multiplier <= 1000000);

update public.profiles set creator_role=true,updated_at=now() where upper(player_tag) in ('GL-C04E2936','GL-03F8A32A');

create table if not exists public.chat_mutes (
 user_id uuid primary key references public.profiles(id) on delete cascade,
 muted_until timestamptz not null,
 reason text not null default 'Modération',
 updated_by uuid references public.profiles(id) on delete set null,
 updated_at timestamptz not null default now()
);
alter table public.chat_mutes enable row level security;
revoke all on public.chat_mutes from anon,authenticated;

create table if not exists public.creator_admin_audit (
 id bigint generated always as identity primary key,
 creator_id uuid not null references public.profiles(id),
 target_id uuid not null references public.profiles(id),
 action text not null,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now()
);
alter table public.creator_admin_audit enable row level security;

create table if not exists public.admin_gift_notifications (
 id bigint generated always as identity primary key,
 recipient_id uuid not null references public.profiles(id) on delete cascade,
 message text not null,
 created_at timestamptz not null default now()
);
create index if not exists admin_gift_notifications_recipient_created_idx on public.admin_gift_notifications(recipient_id,created_at desc);
alter table public.admin_gift_notifications enable row level security;
revoke all on public.admin_gift_notifications from anon,authenticated;
grant select on public.admin_gift_notifications to authenticated;
drop policy if exists "Players read their admin gift notifications" on public.admin_gift_notifications;
create policy "Players read their admin gift notifications" on public.admin_gift_notifications for select to authenticated using (recipient_id=auth.uid());

do $
begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='admin_gift_notifications') then
  alter publication supabase_realtime add table public.admin_gift_notifications;
 end if;
end $;
revoke all on public.creator_admin_audit from anon,authenticated;

create or replace function public.validate_gen_legends_chat_message()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
 new.message:=btrim(coalesce(new.message,''));
 if auth.uid() is null or new.user_id<>auth.uid() then raise exception 'CHAT_AUTH_REQUIRED'; end if;
 if char_length(new.message)<1 or char_length(new.message)>300 then raise exception 'CHAT_INVALID_LENGTH'; end if;
 if exists(select 1 from public.chat_mutes where user_id=new.user_id and muted_until>now()) then raise exception 'CHAT_MUTED'; end if;
 perform pg_advisory_xact_lock(hashtextextended(new.user_id::text,0));
 if exists(select 1 from public.chat_messages where user_id=new.user_id and created_at>now()-interval '2 seconds') then raise exception 'CHAT_RATE_LIMIT'; end if;
 return new;
end;
$$;

create or replace function public.creator_admin_reward(p_player_tag text,p_action text,p_amount integer,p_card_name text default null,p_card_rarity text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
 v_admin uuid:=auth.uid();v_target public.profiles%rowtype;v_save jsonb;v_owned jsonb;v_cards jsonb;
 v_new_level integer;v_new_xp integer;v_new_fragments integer;v_boosters integer;v_count integer;v_luck_multiplier numeric;v_notification text;
 v_action text:=lower(btrim(coalesce(p_action,'')));v_rarity text:=lower(btrim(coalesce(p_card_rarity,'')));
begin
 if v_admin is null or not exists(select 1 from public.profiles where id=v_admin and creator_role=true) then raise exception 'CREATOR_ONLY'; end if;
 if p_amount is null or p_amount<1 or p_amount>100000 then raise exception 'INVALID_AMOUNT'; end if;
 select * into v_target from public.profiles where upper(player_tag)=upper(btrim(coalesce(p_player_tag,''))) for update;
 if not found then raise exception 'PLAYER_NOT_FOUND'; end if;
 select save_data into v_save from public.game_saves where user_id=v_target.id for update;
 v_save:=coalesce(v_save,'{}'::jsonb);v_new_level:=v_target.level;v_new_xp:=v_target.xp;v_new_fragments:=v_target.fragments;
 v_boosters:=greatest(0,coalesce((v_save->>'freeBoosterCount')::integer,0));
 v_luck_multiplier:=greatest(0.000001,coalesce(v_target.luck_multiplier,1));
 if v_action='gems' then
  v_new_fragments:=v_target.fragments+p_amount;v_save:=jsonb_set(v_save,'{fragments}',to_jsonb(v_new_fragments),true);
  update public.profiles set fragments=v_new_fragments where id=v_target.id;
 elsif v_action='boosters' then
  v_boosters:=v_boosters+p_amount;v_save:=jsonb_set(v_save,'{freeBoosterCount}',to_jsonb(v_boosters),true);
 elsif v_action='xp' then
  v_new_xp:=v_target.xp+p_amount;while v_new_xp>=v_new_level*100 loop v_new_xp:=v_new_xp-v_new_level*100;v_new_level:=v_new_level+1;end loop;
  update public.profiles set level=v_new_level,xp=v_new_xp where id=v_target.id;
  v_save:=jsonb_set(jsonb_set(v_save,'{level}',to_jsonb(v_new_level),true),'{xp}',to_jsonb(v_new_xp),true);
 elsif v_action='level' then
  if p_amount>10000 then raise exception 'INVALID_LEVEL';end if;v_new_level:=p_amount;v_new_xp:=0;
  update public.profiles set level=v_new_level,xp=0 where id=v_target.id;
  v_save:=jsonb_set(jsonb_set(v_save,'{level}',to_jsonb(v_new_level),true),'{xp}',to_jsonb(0),true);
 elsif v_action='luck' then
  if p_amount>1000 then raise exception 'INVALID_LUCK_FACTOR';end if;
  v_luck_multiplier:=v_luck_multiplier*p_amount;
  if v_luck_multiplier>1000000 then raise exception 'LUCK_MULTIPLIER_LIMIT';end if;
  update public.profiles set luck_multiplier=v_luck_multiplier where id=v_target.id;
  v_save:=jsonb_set(v_save,'{luckCodeMultiplier}',to_jsonb(v_luck_multiplier),true);
 elsif v_action='card' then
  if p_card_name is null or length(btrim(p_card_name))<1 or length(p_card_name)>100 then raise exception 'INVALID_CARD';end if;
  if v_rarity not in ('common','uncommon','rare','epic','legendary','mythic','divine','secret','monarque','éternel') then raise exception 'INVALID_RARITY';end if;
  v_cards:=coalesce(v_target.public_cards,'[]'::jsonb);
  if exists(select 1 from jsonb_array_elements(v_cards) e where e->>'name'=p_card_name) then
   select coalesce(jsonb_agg(case when e->>'name'=p_card_name then jsonb_set(jsonb_set(e,'{count}',to_jsonb(coalesce((e->>'count')::integer,0)+p_amount),true),'{rarity}',to_jsonb(p_card_rarity),true) else e end),'[]'::jsonb) into v_cards from jsonb_array_elements(v_cards) e;
  else v_cards:=v_cards||jsonb_build_array(jsonb_build_object('name',p_card_name,'rarity',p_card_rarity,'count',p_amount));end if;
  v_owned:=coalesce(v_save->'owned','{}'::jsonb);v_count:=coalesce((v_owned->>p_card_name)::integer,0)+p_amount;
  v_owned:=jsonb_set(v_owned,array[p_card_name],to_jsonb(v_count),true);v_save:=jsonb_set(v_save,'{owned}',v_owned,true);
  update public.profiles set public_cards=v_cards,
   creatures_count=(select count(*) from jsonb_array_elements(v_cards)),
   total_card_copies=(select coalesce(sum((e->>'count')::integer),0) from jsonb_array_elements(v_cards) e),
   rare_cards_count=(select count(*) from jsonb_array_elements(v_cards) e where lower(e->>'rarity') in ('rare','epic','legendary','mythic','divine','secret','monarque','éternel')),
   monarque_count=(select count(*) from jsonb_array_elements(v_cards) e where lower(e->>'rarity')='monarque') where id=v_target.id;
 else raise exception 'INVALID_ACTION';end if;
 insert into public.game_saves(user_id,save_data,updated_at) values(v_target.id,v_save,now()) on conflict(user_id) do update set save_data=excluded.save_data,updated_at=now();
 update public.profiles set updated_at=now() where id=v_target.id;
 v_notification:=case v_action
  when 'gems' then p_amount::text||' gemmes'
  when 'boosters' then p_amount::text||' boosters'
  when 'xp' then p_amount::text||' points d’XP'
  when 'level' then 'un changement de niveau : niveau '||p_amount
  when 'card' then p_amount::text||' exemplaire(s) de la carte '||p_card_name
  when 'luck' then 'un boost de chance permanent ×'||v_luck_multiplier::text
  else 'une récompense'
 end;
 insert into public.admin_gift_notifications(recipient_id,message) values(v_target.id,v_notification);
 insert into public.creator_admin_audit(creator_id,target_id,action,details) values(v_admin,v_target.id,v_action,jsonb_build_object('amount',p_amount,'card_name',p_card_name,'card_rarity',p_card_rarity));
 select level,xp,fragments into v_new_level,v_new_xp,v_new_fragments from public.profiles where id=v_target.id;
 return jsonb_build_object('success',true,'player_tag',v_target.player_tag,'level',v_new_level,'xp',v_new_xp,'fragments',v_new_fragments,'free_boosters',v_boosters,'luck_multiplier',v_luck_multiplier);
end;
$$;

create or replace function public.creator_admin_delete_chat_message(p_message_id bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_target uuid;
begin
 if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and creator_role=true) then raise exception 'CREATOR_ONLY';end if;
 select user_id into v_target from public.chat_messages where id=p_message_id;
 if v_target is null then return false;end if;
 delete from public.chat_messages where id=p_message_id;
 insert into public.creator_admin_audit(creator_id,target_id,action,details) values(auth.uid(),v_target,'delete_chat_message',jsonb_build_object('message_id',p_message_id));
 return true;
end;
$$;

create or replace function public.creator_admin_mute_player(p_player_tag text,p_muted boolean default true,p_minutes integer default 60)
returns timestamptz language plpgsql security definer set search_path = '' as $$
declare v_target uuid;v_until timestamptz;
begin
 if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and creator_role=true) then raise exception 'CREATOR_ONLY';end if;
 select id into v_target from public.profiles where upper(player_tag)=upper(btrim(coalesce(p_player_tag,'')));
 if v_target is null then raise exception 'PLAYER_NOT_FOUND';end if;
 if p_muted then
  if p_minutes is null or p_minutes<1 or p_minutes>10080 then raise exception 'INVALID_MUTE_DURATION';end if;
  v_until:=now()+make_interval(mins=>p_minutes);
  insert into public.chat_mutes(user_id,muted_until,reason,updated_by,updated_at) values(v_target,v_until,'Modération du chat',auth.uid(),now())
  on conflict(user_id) do update set muted_until=excluded.muted_until,reason=excluded.reason,updated_by=excluded.updated_by,updated_at=now();
 else delete from public.chat_mutes where user_id=v_target;v_until:=null;end if;
 insert into public.creator_admin_audit(creator_id,target_id,action,details) values(auth.uid(),v_target,case when p_muted then 'mute_chat' else 'unmute_chat' end,jsonb_build_object('minutes',p_minutes));
 return v_until;
end;
$$;

revoke all on function public.creator_admin_reward(text,text,integer,text,text) from public;
revoke all on function public.creator_admin_delete_chat_message(bigint) from public;
revoke all on function public.creator_admin_mute_player(text,boolean,integer) from public;
grant execute on function public.creator_admin_reward(text,text,integer,text,text) to authenticated;
grant execute on function public.creator_admin_delete_chat_message(bigint) to authenticated;
grant execute on function public.creator_admin_mute_player(text,boolean,integer) to authenticated;
