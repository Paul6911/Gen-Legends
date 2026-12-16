
create schema if not exists private;

create or replace function private.pvp_build_team(p_team jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_item jsonb;
  v_name text;
  v_rarity text;
  v_hp integer;
  v_attack integer;
  v_result jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(p_team) is distinct from 'array' then
    raise exception 'PVP_TEAM_MUST_HAVE_THREE_CARDS';
  end if;
  if jsonb_array_length(p_team) <> 3 then
    raise exception 'PVP_TEAM_MUST_HAVE_THREE_CARDS';
  end if;
  for v_item in select value from jsonb_array_elements(p_team)
  loop
    v_name := left(btrim(coalesce(v_item->>'name','')),100);
    v_rarity := lower(btrim(coalesce(v_item->>'rarity','common')));
    if v_name = '' then raise exception 'PVP_INVALID_CARD'; end if;
    case v_rarity
      when 'common' then v_hp:=100; v_attack:=15;
      when 'uncommon' then v_hp:=112; v_attack:=17;
      when 'rare' then v_hp:=125; v_attack:=19;
      when 'epic' then v_hp:=155; v_attack:=24;
      when 'legendary' then v_hp:=185; v_attack:=30;
      when 'mythic' then v_hp:=220; v_attack:=36;
      when 'divine' then v_hp:=260; v_attack:=43;
      when 'secret' then v_hp:=300; v_attack:=50;
      when 'monarque' then v_hp:=380; v_attack:=65;
      when 'éternel','eternel' then v_hp:=520; v_attack:=82; v_rarity:='éternel';
      else raise exception 'PVP_UNKNOWN_RARITY';
    end case;
    v_result := v_result || jsonb_build_array(jsonb_build_object(
      'name',v_name,'rarity',v_rarity,'max_hp',v_hp,'hp',v_hp,'attack',v_attack
    ));
  end loop;
  return v_result;
end;
$$;
revoke all on function private.pvp_build_team(jsonb) from public;

create table if not exists public.pvp_matches (
  id uuid primary key default gen_random_uuid(),
  player1_id uuid not null references auth.users(id) on delete cascade,
  player2_id uuid references auth.users(id) on delete cascade,
  status text not null default 'waiting' check (status in ('waiting','active','finished','cancelled')),
  turn_user_id uuid references auth.users(id),
  winner_id uuid references auth.users(id),
  state jsonb not null default '{}'::jsonb check (jsonb_typeof(state)='object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists pvp_matches_queue_idx on public.pvp_matches(status,created_at);
create index if not exists pvp_matches_player1_idx on public.pvp_matches(player1_id,status);
create index if not exists pvp_matches_player2_idx on public.pvp_matches(player2_id,status);

alter table public.pvp_matches enable row level security;
revoke all on public.pvp_matches from anon, authenticated;
grant select on public.pvp_matches to authenticated;
drop policy if exists "PVP participants can read their matches" on public.pvp_matches;
create policy "PVP participants can read their matches"
on public.pvp_matches for select to authenticated
using ((select auth.uid())=player1_id or (select auth.uid())=player2_id);

create or replace function public.pvp_queue(p_team jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_team jsonb;
  v_match public.pvp_matches%rowtype;
  v_card jsonb;
  v_owned text;
begin
  if v_uid is null then raise exception 'PVP_LOGIN_REQUIRED'; end if;
  if exists(select 1 from public.profiles p where p.id=v_uid and p.banned_until>now()) then
    raise exception 'PVP_ACCOUNT_RESTRICTED';
  end if;
  v_team := private.pvp_build_team(p_team);
  for v_card in select value from jsonb_array_elements(v_team)
  loop
    select gs.save_data->'owned'->>(v_card->>'name') into v_owned
    from public.game_saves gs where gs.user_id=v_uid;
    if coalesce(case when v_owned ~ '^[0-9]+$' then v_owned::integer else 0 end,0)<1 then
      raise exception 'PVP_CARD_NOT_OWNED: %',v_card->>'name';
    end if;
  end loop;

  select * into v_match from public.pvp_matches
   where status in ('waiting','active')
     and (player1_id=v_uid or player2_id=v_uid)
   order by created_at desc limit 1 for update;
  if found then
    if v_match.status='waiting' and v_match.player1_id=v_uid then
      update public.pvp_matches set state=jsonb_build_object('team1',v_team,'team2','[]'::jsonb,'log',jsonb_build_array('Recherche d’un adversaire…')),updated_at=now()
       where id=v_match.id returning * into v_match;
    end if;
    return to_jsonb(v_match);
  end if;

  select * into v_match from public.pvp_matches
   where status='waiting' and player1_id<>v_uid and created_at>now()-interval '5 minutes'
   order by created_at for update skip locked limit 1;
  if found then
    update public.pvp_matches
      set player2_id=v_uid,status='active',turn_user_id=player1_id,
          state=jsonb_build_object(
            'team1',coalesce(state->'team1','[]'::jsonb),
            'team2',v_team,
            'log',coalesce(state->'log','[]'::jsonb) || jsonb_build_array('Un adversaire a rejoint ! Le duel commence.')
          ),updated_at=now()
      where id=v_match.id returning * into v_match;
  else
    insert into public.pvp_matches(player1_id,status,state)
    values(v_uid,'waiting',jsonb_build_object('team1',v_team,'team2','[]'::jsonb,'log',jsonb_build_array('Recherche d’un adversaire…')))
    returning * into v_match;
  end if;
  return to_jsonb(v_match);
end;
$$;
revoke all on function public.pvp_queue(jsonb) from public, anon;
grant execute on function public.pvp_queue(jsonb) to authenticated;

create or replace function public.pvp_attack(p_match_id uuid,p_attacker_index integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_match public.pvp_matches%rowtype;
  v_my_key text;
  v_enemy_key text;
  v_my_team jsonb;
  v_enemy_team jsonb;
  v_attacker jsonb;
  v_target jsonb;
  v_target_index integer;
  v_damage integer;
  v_hp integer;
  v_log jsonb;
begin
  if v_uid is null then raise exception 'PVP_LOGIN_REQUIRED'; end if;
  if p_attacker_index is null or p_attacker_index not between 0 and 2 then raise exception 'PVP_INVALID_ATTACKER'; end if;
  select * into v_match from public.pvp_matches where id=p_match_id for update;
  if not found or (v_match.player1_id<>v_uid and v_match.player2_id<>v_uid) then
    raise exception 'PVP_MATCH_NOT_FOUND';
  end if;
  if v_match.status<>'active' then raise exception 'PVP_MATCH_NOT_ACTIVE'; end if;
  if v_match.turn_user_id<>v_uid then raise exception 'PVP_NOT_YOUR_TURN'; end if;
  if exists(select 1 from public.profiles p where p.id=v_uid and p.banned_until>now()) then
    raise exception 'PVP_ACCOUNT_RESTRICTED';
  end if;
  if v_uid=v_match.player1_id then v_my_key:='team1';v_enemy_key:='team2';
  else v_my_key:='team2';v_enemy_key:='team1'; end if;
  v_my_team:=v_match.state->v_my_key;
  v_enemy_team:=v_match.state->v_enemy_key;
  v_attacker:=v_my_team->p_attacker_index;
  if v_attacker is null or coalesce((v_attacker->>'hp')::integer,0)<=0 then
    raise exception 'PVP_ATTACKER_KNOCKED_OUT';
  end if;
  select ordinality-1,value into v_target_index,v_target
    from jsonb_array_elements(v_enemy_team) with ordinality
    where coalesce((value->>'hp')::integer,0)>0
    order by ordinality limit 1;
  if v_target is null then raise exception 'PVP_NO_TARGET'; end if;
  v_damage:=greatest(1,coalesce((v_attacker->>'attack')::integer,10)+floor(random()*9)::integer-4);
  v_hp:=greatest(0,coalesce((v_target->>'hp')::integer,0)-v_damage);
  v_target:=jsonb_set(v_target,'{hp}',to_jsonb(v_hp),true);
  v_enemy_team:=jsonb_set(v_enemy_team,array[v_target_index::text],v_target,true);
  v_log:=coalesce(v_match.state->'log','[]'::jsonb) || jsonb_build_array(
    (v_attacker->>'name')||' attaque '||(v_target->>'name')||' et inflige '||v_damage||' dégâts.'
  );
  v_match.state:=jsonb_set(jsonb_set(v_match.state,array[v_enemy_key],v_enemy_team,true),'{log}',v_log,true);
  if not exists(select 1 from jsonb_array_elements(v_enemy_team) c where coalesce((c->>'hp')::integer,0)>0) then
    v_match.status:='finished';
    v_match.winner_id:=v_uid;
    v_match.turn_user_id:=null;
    v_match.state:=jsonb_set(v_match.state,'{log}',v_log||jsonb_build_array('Toutes les cartes adverses sont K.O. Victoire !'),true);
  else
    v_match.turn_user_id:=case when v_uid=v_match.player1_id then v_match.player2_id else v_match.player1_id end;
  end if;
  update public.pvp_matches set status=v_match.status,turn_user_id=v_match.turn_user_id,winner_id=v_match.winner_id,state=v_match.state,updated_at=now()
   where id=v_match.id returning * into v_match;
  return to_jsonb(v_match);
end;
$$;
revoke all on function public.pvp_attack(uuid,integer) from public, anon;
grant execute on function public.pvp_attack(uuid,integer) to authenticated;

create or replace function public.pvp_cancel_queue(p_match_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid:=auth.uid(); v_count integer;
begin
  if v_uid is null then raise exception 'PVP_LOGIN_REQUIRED'; end if;
  update public.pvp_matches set status='cancelled',updated_at=now()
   where id=p_match_id and player1_id=v_uid and status='waiting';
  get diagnostics v_count=row_count;
  return v_count=1;
end;
$$;
revoke all on function public.pvp_cancel_queue(uuid) from public, anon;
grant execute on function public.pvp_cancel_queue(uuid) to authenticated;

do $$
begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='pvp_matches') then
    alter publication supabase_realtime add table public.pvp_matches;
  end if;
end $$;
