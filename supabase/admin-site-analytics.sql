
create schema if not exists private;

create table if not exists private.site_visits (
  visit_id uuid primary key,
  visited_at timestamptz not null default now()
);
create index if not exists site_visits_visited_at_idx on private.site_visits(visited_at);
alter table private.site_visits enable row level security;
revoke all on private.site_visits from public, anon, authenticated;

create or replace function private.log_site_visit(p_visit_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_visit_id is null then raise exception 'INVALID_VISIT_ID'; end if;
  insert into private.site_visits(visit_id) values(p_visit_id)
  on conflict (visit_id) do nothing;
end;
$$;
revoke all on function private.log_site_visit(uuid) from public;
grant usage on schema private to anon, authenticated;
grant execute on function private.log_site_visit(uuid) to anon, authenticated;

create or replace function public.log_site_visit(p_visit_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $$
  select private.log_site_visit(p_visit_id);
$$;
revoke all on function public.log_site_visit(uuid) from public;
grant execute on function public.log_site_visit(uuid) to anon, authenticated;

create or replace function private.creator_get_site_analytics()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_is_creator boolean;
  v_total_visits bigint;
  v_total_accounts bigint;
  v_daily jsonb;
begin
  if v_uid is null then raise exception 'ADMIN_LOGIN_REQUIRED'; end if;
  select coalesce(p.creator_role,false) and upper(p.player_tag) in ('GL-C04E2936', 'GL-03F8A32A')
    into v_is_creator
  from public.profiles p where p.id=v_uid;
  if not coalesce(v_is_creator,false) then raise exception 'ADMIN_ONLY'; end if;

  select count(*) into v_total_visits from private.site_visits;
  select count(*) into v_total_accounts from auth.users;

  select coalesce(jsonb_agg(jsonb_build_object(
    'date',to_char(day,'YYYY-MM-DD'),
    'visits',visits,
    'accounts',accounts
  ) order by day),'[]'::jsonb)
  into v_daily
  from (
    select days.day,
      (select count(*) from private.site_visits v
       where (v.visited_at at time zone 'Europe/Paris')::date=days.day) as visits,
      (select count(*) from auth.users u
       where (u.created_at at time zone 'Europe/Paris')::date=days.day) as accounts
    from generate_series(
      (now() at time zone 'Europe/Paris')::date - 29,
      (now() at time zone 'Europe/Paris')::date,
      interval '1 day'
    ) as days(day)
  ) daily_rows;

  return jsonb_build_object(
    'total_visits',v_total_visits,
    'total_accounts',v_total_accounts,
    'daily',v_daily
  );
end;
$$;
revoke all on function private.creator_get_site_analytics() from public, anon;
grant execute on function private.creator_get_site_analytics() to authenticated;

create or replace function public.creator_get_site_analytics()
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.creator_get_site_analytics();
$$;
revoke all on function public.creator_get_site_analytics() from public, anon;
grant execute on function public.creator_get_site_analytics() to authenticated;
