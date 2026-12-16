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
  if (select count(distinct value->>'name') from jsonb_array_elements(v_team)) <> 3 then
    raise exception 'PVP_DUPLICATE_CARDS';
  end if;
  for v_card in select value from jsonb_array_elements(v_team)
  loop
    select gs.save_data->'owned'->>(v_card->>'name') into v_owned
    from public.game_saves gs where gs.user_id=v_uid;
    if coalesce(case when v_owned ~ '^[0-9]+$' then v_owned::integer else 0 end,0)<1 then
      raise exception 'PVP_CARD_NOT_OWNED: %',v_card->>'name';
    end if;
    if not exists(
      select 1
      from public.profiles p
      cross join lateral jsonb_array_elements(coalesce(p.public_cards,'[]'::jsonb)) owned_card
      where p.id=v_uid
        and owned_card->>'name'=v_card->>'name'
        and lower(coalesce(owned_card->>'rarity',''))=lower(v_card->>'rarity')
        and coalesce(case when (owned_card->>'count') ~ '^[0-9]+$' then (owned_card->>'count')::integer else 0 end,0)>0
    ) then
      raise exception 'PVP_CARD_RARITY_NOT_VERIFIED: %',v_card->>'name';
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
