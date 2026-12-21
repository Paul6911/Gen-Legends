-- GEN LEGENDS : échanges sécurisés entre joueurs
-- À exécuter une seule fois dans Supabase > SQL Editor.

create table if not exists public.trade_requests (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  sender_tag text not null,
  recipient_tag text not null,
  offer jsonb not null,
  request jsonb not null,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  constraint trade_not_self check (sender_id <> recipient_id)
);

alter table public.trade_requests enable row level security;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='trade_requests'
      and policyname='trade participants can read'
  ) then
    create policy "trade participants can read"
      on public.trade_requests for select to authenticated
      using (auth.uid() = sender_id or auth.uid() = recipient_id);
  end if;
end $$;

create or replace function public.gen_legends_trade_delta(
  p_inventory jsonb, p_items jsonb, p_sign integer
) returns jsonb
language plpgsql immutable security definer
set search_path = public, pg_temp
as $$
declare
  item jsonb;
  owned jsonb;
  card_name text;
  qty integer;
  result jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(coalesce(p_items,'null'::jsonb)) <> 'array'
     or jsonb_array_length(p_items) < 1
     or jsonb_array_length(p_items) > 3 then
    raise exception 'Une proposition doit contenir entre 1 et 3 cartes.';
  end if;

  for item in select value from jsonb_array_elements(p_items)
  loop
    card_name := left(coalesce(item->>'name',''),100);
    qty := coalesce((item->>'count')::integer,0);
    if card_name = '' or qty < 1 or qty > 10 then
      raise exception 'Carte ou quantité invalide.';
    end if;

    select value into owned
    from jsonb_array_elements(coalesce(p_inventory,'[]'::jsonb))
    where value->>'name' = card_name
    limit 1;

    if owned is null or coalesce((owned->>'count')::integer,0) < qty then
      raise exception 'Une des cartes demandées n’est plus disponible.';
    end if;

    result := result || jsonb_build_array(jsonb_build_object(
      'name',card_name,
      'rarity',coalesce(owned->>'rarity','Common'),
      'count',qty*p_sign
    ));
  end loop;
  return result;
end $$;

create or replace function public.gen_legends_apply_trade_delta(
  p_inventory jsonb, p_delta jsonb
) returns jsonb
language plpgsql immutable security definer
set search_path = public, pg_temp
as $$
declare
  item jsonb;
  existing jsonb;
  card_name text;
  rarity text;
  change_count integer;
  old_count integer;
  new_count integer;
  result jsonb := coalesce(p_inventory,'[]'::jsonb);
begin
  for item in select value from jsonb_array_elements(coalesce(p_delta,'[]'::jsonb))
  loop
    card_name := item->>'name';
    rarity := coalesce(item->>'rarity','Common');
    change_count := coalesce((item->>'count')::integer,0);

    select value into existing
    from jsonb_array_elements(result)
    where value->>'name'=card_name
    limit 1;

    old_count := coalesce((existing->>'count')::integer,0);
    new_count := old_count + change_count;
    if new_count < 0 then raise exception 'Stock de carte insuffisant : %.',card_name; end if;

    if existing is null and new_count > 0 then
      result := result || jsonb_build_array(jsonb_build_object('name',card_name,'rarity',rarity,'count',new_count));
    else
      select coalesce(jsonb_agg(
        case
          when value->>'name'=card_name and new_count>0
            then jsonb_set(value,'{count}',to_jsonb(new_count),true)
          else value
        end
      ),'[]'::jsonb)
      into result
      from jsonb_array_elements(result)
      where value->>'name'<>card_name or new_count>0;
    end if;
  end loop;
  return result;
end $$;

create or replace function public.gen_legends_refresh_trade_profile(p_user uuid,p_cards jsonb)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  copies integer;
  creatures integer;
  rare_count integer;
  monarch_count integer;
begin
  select
    coalesce(sum((value->>'count')::integer),0),
    count(*),
    count(*) filter (where lower(coalesce(value->>'rarity','')) in ('rare','epic','legendary','mythic','divine','secret','monarque','éternel','primordial')),
    count(*) filter (where lower(coalesce(value->>'rarity',''))='monarque')
  into copies,creatures,rare_count,monarch_count
  from jsonb_array_elements(coalesce(p_cards,'[]'::jsonb))
  where coalesce((value->>'count')::integer,0)>0;

  update public.profiles
  set public_cards=coalesce(p_cards,'[]'::jsonb),
      total_card_copies=copies,
      creatures_count=creatures,
      rare_cards_count=rare_count,
      monarque_count=monarch_count,
      updated_at=now()
  where id=p_user;
end $$;

create or replace function public.gen_legends_create_trade(
  p_recipient_tag text, p_offer jsonb, p_request jsonb
) returns uuid
language plpgsql security definer
set search_path = public, auth, pg_temp
as $$
declare
  sender uuid := auth.uid();
  recipient uuid;
  sender_tag_value text;
  recipient_tag_value text;
  sender_cards jsonb;
  recipient_cards jsonb;
  trade_id uuid;
begin
  if sender is null then raise exception 'Connecte-toi pour échanger.'; end if;

  select id,player_tag into recipient,recipient_tag_value
  from public.profiles
  where upper(player_tag)=upper(trim(p_recipient_tag))
  limit 1;
  if recipient is null then raise exception 'Identifiant joueur introuvable.'; end if;
  if recipient=sender then raise exception 'Tu ne peux pas échanger avec toi-même.'; end if;

  select player_tag,coalesce(public_cards,'[]'::jsonb)
  into sender_tag_value,sender_cards
  from public.profiles where id=sender for update;
  select coalesce(public_cards,'[]'::jsonb)
  into recipient_cards
  from public.profiles where id=recipient;

  perform public.gen_legends_trade_delta(sender_cards,p_offer,-1);
  perform public.gen_legends_trade_delta(recipient_cards,p_request,-1);

  insert into public.trade_requests(sender_id,recipient_id,sender_tag,recipient_tag,offer,request)
  values(sender,recipient,sender_tag_value,recipient_tag_value,p_offer,p_request)
  returning id into trade_id;

  return trade_id;
end $$;

create or replace function public.gen_legends_respond_trade(
  p_trade_id uuid, p_accept boolean
) returns text
language plpgsql security definer
set search_path = public, auth, pg_temp
as $$
declare
  trade public.trade_requests%rowtype;
  sender_cards jsonb;
  recipient_cards jsonb;
  sender_out jsonb;
  recipient_out jsonb;
  sender_in jsonb;
  recipient_in jsonb;
  new_sender jsonb;
  new_recipient jsonb;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour répondre.'; end if;

  select * into trade from public.trade_requests
  where id=p_trade_id for update;
  if not found then raise exception 'Proposition introuvable.'; end if;
  if trade.recipient_id<>auth.uid() then raise exception 'Seul le destinataire peut répondre.'; end if;
  if trade.status<>'pending' then raise exception 'Cette proposition a déjà été traitée.'; end if;

  if not p_accept then
    update public.trade_requests set status='declined',responded_at=now() where id=trade.id;
    return 'declined';
  end if;

  select coalesce(public_cards,'[]'::jsonb) into sender_cards
  from public.profiles where id=trade.sender_id for update;
  select coalesce(public_cards,'[]'::jsonb) into recipient_cards
  from public.profiles where id=trade.recipient_id for update;

  sender_out := public.gen_legends_trade_delta(sender_cards,trade.offer,-1);
  recipient_out := public.gen_legends_trade_delta(recipient_cards,trade.request,-1);
  recipient_in := public.gen_legends_trade_delta(sender_cards,trade.offer,1);
  sender_in := public.gen_legends_trade_delta(recipient_cards,trade.request,1);

  new_sender := public.gen_legends_apply_trade_delta(
    public.gen_legends_apply_trade_delta(sender_cards,sender_out),sender_in);
  new_recipient := public.gen_legends_apply_trade_delta(
    public.gen_legends_apply_trade_delta(recipient_cards,recipient_out),recipient_in);

  perform public.gen_legends_refresh_trade_profile(trade.sender_id,new_sender);
  perform public.gen_legends_refresh_trade_profile(trade.recipient_id,new_recipient);

  update public.trade_requests set status='accepted',responded_at=now() where id=trade.id;
  return 'accepted';
end $$;

revoke all on function public.gen_legends_trade_delta(jsonb,jsonb,integer) from public;
revoke all on function public.gen_legends_apply_trade_delta(jsonb,jsonb) from public;
revoke all on function public.gen_legends_refresh_trade_profile(uuid,jsonb) from public;
revoke all on function public.gen_legends_create_trade(text,jsonb,jsonb) from public;
revoke all on function public.gen_legends_respond_trade(uuid,boolean) from public;
grant execute on function public.gen_legends_create_trade(text,jsonb,jsonb) to authenticated;
grant execute on function public.gen_legends_respond_trade(uuid,boolean) to authenticated;
grant select on public.trade_requests to authenticated;
