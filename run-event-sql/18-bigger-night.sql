-- PRIMUS live database, file 18 (600-team branch only). Run AFTER 17-sealed-crisis.sql.
-- Raises the team limit to 200 per track and runs Round 3's draft in waves. Lifts schema 20261129000063 -> 20261130000064.
-- Only for a deployment that will run more than 150 teams; the standard 150-team event does not need it.

begin;

-- A bigger night: up to 200 teams per track (600 in all, 200 companies), instead of exactly 50.
--
-- Two things were sized for 50. The first is seed_event, which refused any live event that was not exactly 50 teams
-- per track. The second, and the real work, is Round 3's draft. Product teams picked their problem statement strictly
-- one at a time, 20 seconds each, and start_draft even stretched the schedule to fit 20 s times the whole field, so
-- 50 teams took about 17 minutes and 200 would have taken 67 - more than half of Round 3 spent watching other people
-- choose.
--
-- The draft now runs in waves. A wave of teams is on the clock together, in the same order as before (lowest score
-- first), and the next wave starts as soon as the one before it finishes or its 20 seconds run out. A statement still
-- fills first-come, and a team that misses its turn still gets the least-crowded one, so nothing about fairness
-- changes except that a wave of teams chooses at once instead of one team. A field of 60 companies or fewer keeps a
-- wave of one - today's exact behaviour - so the 150-team night is untouched. At 200 companies the wave is ten, so
-- the draft is 20 waves: under seven minutes, and the schedule is stretched to that, not to 67.

-- How many companies are on the clock together: one up to 60 companies, then a twentieth of the field, capped at ten.
create or replace function app.draft_wave(p_event uuid)
returns int
language sql
stable
as $$
  select case when n <= 60 then 1 else least(10, greatest(2, ceil(n / 20.0)::int)) end
    from (select count(*) as n from public.companies c where c.event_id = p_event and c.squad_id is not null) q
$$;
revoke all on function app.draft_wave(uuid) from public, anon, authenticated;

-- The picks on the clock now: the first wave-many that have not picked, in draft order.
create or replace function app.open_picks(p_event uuid)
returns setof public.draft_picks
language sql
stable
as $$
  select d.* from public.draft_picks d
   where d.event_id = p_event and d.statement_id is null
   order by d.pick_no
   limit app.draft_wave(p_event)
$$;
revoke all on function app.open_picks(uuid) from public, anon, authenticated;

-- Opening the next wave: every pick now on the clock whose 20 seconds have not started yet gets them. A pick already
-- running keeps its window, so a neighbour finishing early never shortens anyone.
create or replace function app.advance_draft(p_event uuid)
returns void
language sql
as $$
  update public.draft_picks d set opens_at = now(), closes_at = now() + interval '20 seconds'
   where d.company_id in (select company_id from app.open_picks(p_event)) and d.opens_at > now()
$$;

-- The heartbeat: every pick on the clock whose time has run out (or every pick left, once DRAFT has passed) gets the
-- least-crowded open statement, until the room runs out.
create or replace function app.draft_tick(p_event uuid)
returns int
language plpgsql
as $$
declare
  v_pick public.draft_picks;
  v_statement uuid;
  n int := 0;
begin
  loop
    select p.* into v_pick from app.open_picks(p_event) p
     where p.closes_at <= now() or app.deadline_passed(p_event, 'DRAFT')
     order by p.pick_no limit 1;
    exit when v_pick.company_id is null;
    v_statement := app.open_statement(p_event, v_pick.company_id); -- two-arg: prefers the company's own sector (migration 042)
    exit when v_statement is null; -- no room left
    update public.draft_picks set statement_id = v_statement, picked_at = now(), by_default = true
     where company_id = v_pick.company_id;
    perform app.advance_draft(p_event);
    n := n + 1;
  end loop;
  if n > 0 then
    perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'pick', 'by_default', true, 'next_product', app.on_the_clock(p_event)));
  end if;
  return n;
end
$$;
revoke all on function app.draft_tick(uuid) from public, anon, authenticated;

-- The draft is laid out in waves: pick n sits in wave (n-1)/wave, every pick in a wave shares its 20 seconds, and the
-- schedule is stretched to the number of waves rather than to the number of picks.
create or replace function app.start_draft(p_event uuid)
returns boolean
language plpgsql
as $$
declare
  v_event public.events;
  v_n int;
  v_room int;
  v_wave int;
  v_waves int;
  v_end timestamptz;
  v_draft timestamptz;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> 'PRIMUS' or v_event.current_phase <> 'SATURATION'
     or exists (select 1 from public.draft_picks where event_id = p_event) then
    return false;
  end if;
  select count(*) into v_n from public.companies c where c.event_id = p_event and c.squad_id is not null;
  select coalesce(sum(cap), 0) into v_room from public.problem_statements where event_id = p_event;
  if v_n = 0 or v_room < v_n or app.sector_room_short(p_event) is not null then
    return false;
  end if;
  v_wave := app.draft_wave(p_event);
  -- Lowest score so far first (ties: the lower ticker, then the company id); 20 s per wave, the first wave live now.
  insert into public.draft_picks (event_id, company_id, pick_no, score_avg, opens_at, closes_at)
  select p_event, c.id, n, a,
         now() + make_interval(secs => 20 * ((n - 1) / v_wave)),
         now() + make_interval(secs => 20 * ((n - 1) / v_wave + 1))
    from (select c.id, app.score_so_far(c.id) as a,
                 row_number() over (order by app.score_so_far(c.id), c.ticker collate "C", c.id) as n
            from public.companies c where c.event_id = p_event and c.squad_id is not null) c;
  -- Every wave gets its 20 seconds: if the schedule left too little time, the draft's deadline moves later and the
  -- rest of Round 3 with it (hiring, the due time and the rating keep their planned gaps).
  v_waves := ceil(v_n::numeric / v_wave)::int;
  v_end := now() + make_interval(secs => 20 * v_waves + 20);
  select at into v_draft from public.deadlines where event_id = p_event and code = 'DRAFT';
  if v_draft is not null and v_draft < v_end then
    perform app.shift_schedule(p_event, v_draft, v_end - v_draft);
  end if;
  perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'start', 'next_product', app.on_the_clock(p_event)));
  return true;
end
$$;
revoke all on function app.start_draft(uuid) from public, anon, authenticated;

-- A team may pick while its own pick is on the clock, not only when it leads the wave.
select app.patch_functions(
$old$  v_pick := app.current_pick(v_team.event_id);
  if v_pick.company_id is null or v_pick.company_id <> (select id from public.companies where product_team_id = v_team.id) then
    return app.fail('NOT_YOUR_TURN', 'Wait for your turn in the draft.');
  end if;$old$,
$new$  select p.* into v_pick from app.open_picks(v_team.event_id) p
    where p.company_id = (select id from public.companies where product_team_id = v_team.id);
  if v_pick.company_id is null then
    return app.fail('NOT_YOUR_TURN', 'Wait for your turn in the draft.');
  end if;$new$);

-- A squad is numbered for its draw position, capped at the field size. Lift it to 200 so the draw of a 200-company
-- field can number every squad.
alter table public.squads drop constraint if exists squads_number_check;
alter table public.squads add constraint squads_number_check check (number between 1 and 200);

-- Up to 200 teams per track, live or rehearsal. A live night still may not be tiny: the market needs its depth.
select app.patch_functions(
$old$  if v_n_product not between 3 and 50 then
    raise exception 'between 3 and 50 teams per track are needed (got %)', v_n_product;
  end if;
  if not v_rehearsal and v_n_product <> 50 then
    raise exception 'the live event needs exactly 50 teams per track (got %)', v_n_product;
  end if;$old$,
$new$  if v_n_product not between 3 and 200 then
    raise exception 'between 3 and 200 teams per track are needed (got %)', v_n_product;
  end if;
  if not v_rehearsal and v_n_product < 50 then
    raise exception 'a live event needs at least 50 teams per track (got %)', v_n_product;
  end if;$new$);

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261130000064'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;

insert into supabase_migrations.schema_migrations (version, name) values ('20261130000064','bigger_night') on conflict do nothing;

commit;

select 'bigger night ready' as result, public.schema_version() as version;
