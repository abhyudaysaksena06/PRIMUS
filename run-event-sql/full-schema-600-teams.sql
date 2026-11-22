-- PRIMUS full schema, 600-team (200-per-track) version. Schema 20261130000064.
--
-- Every migration, in order, for a FRESH Supabase project (the auth schema that Supabase Auth provides must already
-- exist - it does on any Supabase project). Paste the whole file into the SQL editor and run it once. Each migration
-- runs in its own transaction, exactly as `supabase db push` applies them, so enum changes commit before later
-- migrations use them. It does NOT seed an event: afterwards run your event file (pnpm event-sql, up to 200/track).
--
-- Do NOT run this on the live 150-team database - it is for a NEW project. For an existing database, apply only the
-- smaller numbered run-event files.

create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text primary key, name text, statements text[]);

-- ========== 20261007000001_foundation.sql ==========
begin;
-- Foundation: schemas, extensions, enums.
-- Money is integer cents (bigint), prices are integer cents, tiers are basis points.

create schema if not exists app;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create type public.track as enum ('PRODUCT', 'CONSULTING', 'FINANCE');

create type public.account_role as enum ('TEAM', 'ORGANISER', 'FAIRNESS', 'DISPLAY');

-- Declaration order is the order of the night; enum comparison (<, >=) relies on it.
create type public.phase_code as enum (
  'SETUP',
  'CHECKIN',
  'BRIEFING',
  'SQUAD_DRAW',
  'BUILD',
  'READING',
  'IPO',
  'ROUNDS_1_4',
  'CRISIS',
  'RESCUE_1',
  'BREAK',
  'RESCUE_2',
  'PLANS_PUBLISHED',
  'VERDICTS',
  'ROUNDS_13_21',
  'CLOSE',
  'SETTLEMENT',
  'APPEALS',
  'AWARDS'
);

create type public.round_status as enum ('SCHEDULED', 'OPEN', 'CLOSED', 'CLEARED');

create type public.order_type as enum ('BUY', 'SELL', 'SHORT', 'COVER');

create type public.order_status as enum ('PENDING', 'FILLED', 'CANCELLED');

-- RETAINED: Product team's locked shares. SQUAD: fund's seed + rescue lot (outside the long limit).
-- EXCHANGE: fund's long position bought at the IPO or on the exchange. SHORT: fund's short quantity
-- (stored as a positive number). FEE: consultant's fee shares.
create type public.lot_type as enum ('RETAINED', 'SQUAD', 'EXCHANGE', 'SHORT', 'FEE');

create type public.submission_type as enum ('PITCH', 'PLAN', 'FLASH');

create type public.score_status as enum ('PENDING', 'SCORING', 'SEALED', 'RELEASED');

create type public.judge_run_status as enum ('QUEUED', 'RUNNING', 'DONE', 'FAILED');

create type public.call_dir as enum ('BUY', 'SELL');

create type public.flag_status as enum ('OPEN', 'CLEARED', 'DISQUALIFIED');

create type public.price_kind as enum ('IPO', 'CLEARING', 'CRISIS', 'PLAN_TIER', 'FLASH_TIER', 'CLOSE');

create type public.deadline_code as enum (
  'PROBLEM_PICK',
  'PITCH',
  'CALL_1',
  'IPO_BIDS',
  'FEE',
  'DEAL_BONUS',
  'DEAL',
  'PLAN',
  'CALL_2',
  'FLASH_BULLETIN',
  'FLASH',
  'FLASH_TIER',
  'CALL_3'
);

create type public.bulletin_kind as enum ('GENERAL', 'CRISIS', 'FLASH', 'FAIRNESS', 'SYSTEM');

create type public.ledger_kind as enum (
  'STARTING_CASH',
  'ISSUE',
  'SEED',
  'IPO_ALLOCATION',
  'TRADE',
  'FEE',
  'FEE_DEFAULT',
  'DEAL',
  'SHORT_CLOSE',
  'BONUS_PLAN',
  'BONUS_DEAL',
  'CALL_EARNINGS',
  'CORRECTION'
);

create type public.correction_status as enum ('PENDING', 'APPROVED', 'REJECTED');
insert into supabase_migrations.schema_migrations (version, name) values ('20261007000001', 'foundation') on conflict (version) do nothing;
commit;

-- ========== 20261007000002_tables.sql ==========
begin;
-- All tables. Every game table carries event_id so a rehearsal event can live beside the real one.
-- Hard limits from the rules are repeated here as CHECK constraints (defence in depth);
-- the game functions validate them first and return friendly errors.

-- ───────────────────────────── Event and schedule ─────────────────────────────

create table public.events (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,39}$'),
  name text not null,
  is_rehearsal boolean not null default false,
  clock_speed integer not null default 1 check (clock_speed between 1 and 60),
  timezone text not null default 'Asia/Kolkata',
  starts_at timestamptz not null,                       -- real time of event 20:00
  seed_commitment text check (seed_commitment ~ '^[0-9a-f]{64}$'),
  seed_revealed text,
  dice text,
  drawn_at timestamptz,
  current_phase public.phase_code not null default 'SETUP',
  phase_started_at timestamptz,
  paused boolean not null default false,
  paused_at timestamptz,
  auto_advance boolean not null default false,
  judge_model_slot text not null default 'PRIMARY' check (judge_model_slot in ('PRIMARY', 'BACKUP')),
  exchange_cash_cents bigint not null default 0,
  created_at timestamptz not null default now(),
  check ((paused and paused_at is not null) or (not paused and paused_at is null))
);

-- The secret lottery seed between its entry (21:00) and its reveal. Staff only.
create table public.event_secrets (
  event_id uuid primary key references public.events (id) on delete cascade,
  seed text not null,
  entered_at timestamptz not null default now(),
  entered_by uuid
);

create table public.phases (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  seq smallint not null,
  code public.phase_code not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  started_at timestamptz,
  ended_at timestamptz,
  unique (event_id, code),
  unique (event_id, seq),
  check (ends_at >= starts_at)
);

create table public.deadlines (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  code public.deadline_code not null,
  at timestamptz not null,
  unique (event_id, code)
);

create table public.rounds (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  number smallint not null check (number between 1 and 21),
  phase public.phase_code not null check (phase in ('ROUNDS_1_4', 'RESCUE_1', 'RESCUE_2', 'ROUNDS_13_21')),
  opens_at timestamptz not null,
  closes_at timestamptz not null,
  status public.round_status not null default 'SCHEDULED',
  opened_at timestamptz,
  closed_at timestamptz,
  cleared_at timestamptz,
  unique (event_id, number),
  check (closes_at > opens_at)
);

-- ───────────────────────────── People and accounts ─────────────────────────────

create table public.teams (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  code text not null unique check (code ~ '^[A-Z]{1,3}[0-9]{2,3}$'),
  track public.track not null,
  name text not null check (length(name) between 1 and 80),
  cash_cents bigint not null default 0,
  collateral_cents bigint not null default 0 check (collateral_cents >= 0),
  disqualified boolean not null default false,
  disqualified_reason text,
  created_at timestamptz not null default now(),
  unique (id, track)
);
create index teams_event_track_idx on public.teams (event_id, track);

create table public.members (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  full_name text not null check (length(full_name) between 1 and 120),
  roll_number text,
  unique (event_id, roll_number)
);
create index members_team_idx on public.members (team_id);

-- One row per login. A staff account can never belong to a team.
create table public.accounts (
  user_id uuid primary key references auth.users (id) on delete cascade,
  role public.account_role not null,
  team_id uuid unique references public.teams (id) on delete cascade,
  display_name text not null,
  roll_number text,
  created_at timestamptz not null default now(),
  constraint staff_never_in_team check ((role = 'TEAM') = (team_id is not null))
);

-- ───────────────────────────── Content decks ─────────────────────────────

create table public.problem_cards (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  number smallint not null check (number between 1 and 999),
  sector text not null,
  title text not null,
  body text not null,
  unique (event_id, number)
);

create table public.crisis_cards (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  category text not null,
  number smallint not null default 1,
  title text not null,
  body text not null,
  unique (event_id, category, number)
);

-- ───────────────────────────── Squads and companies ─────────────────────────────

create table public.squads (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  number smallint not null check (number between 1 and 50),
  product_team_id uuid not null unique,
  product_track public.track not null default 'PRODUCT' check (product_track = 'PRODUCT'),
  consulting_team_id uuid not null unique,
  consulting_track public.track not null default 'CONSULTING' check (consulting_track = 'CONSULTING'),
  finance_team_id uuid not null unique,
  finance_track public.track not null default 'FINANCE' check (finance_track = 'FINANCE'),
  dealt_card_ids uuid[] not null default '{}' check (cardinality(dealt_card_ids) in (0, 3)),
  chosen_card_id uuid references public.problem_cards (id),
  chosen_at timestamptz,
  chosen_by_default boolean not null default false,
  unique (event_id, number),
  foreign key (product_team_id, product_track) references public.teams (id, track) on delete cascade,
  foreign key (consulting_team_id, consulting_track) references public.teams (id, track) on delete cascade,
  foreign key (finance_team_id, finance_track) references public.teams (id, track) on delete cascade
);

-- One company per Product team. Prices may only change through the game functions
-- (see the price guard trigger).
create table public.companies (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  product_team_id uuid not null unique,
  product_track public.track not null default 'PRODUCT' check (product_track = 'PRODUCT'),
  squad_id uuid unique references public.squads (id) on delete set null,
  name text check (length(name) between 1 and 60),
  ticker text check (ticker ~ '^[A-Z]{3,4}$'),
  ipo_price integer check (ipo_price > 0),
  market_price integer check (market_price > 0),
  ai_price integer check (ai_price > 0),
  post_crisis_price integer check (post_crisis_price > 0),
  closing_market_price integer check (closing_market_price > 0),
  closing_price integer check (closing_price > 0),
  crisis_card_id uuid references public.crisis_cards (id),
  exchange_inventory integer not null default 0,
  created_at timestamptz not null default now(),
  unique (event_id, ticker),
  foreign key (product_team_id, product_track) references public.teams (id, track) on delete cascade
);

-- Which two companies each consultant covers (set by the lottery).
create table public.coverage (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  consultant_team_id uuid not null,
  consultant_track public.track not null default 'CONSULTING' check (consultant_track = 'CONSULTING'),
  company_id uuid not null references public.companies (id) on delete cascade,
  unique (consultant_team_id, company_id),
  foreign key (consultant_team_id, consultant_track) references public.teams (id, track) on delete cascade
);

-- ───────────────────────────── Positions and trading ─────────────────────────────

create table public.holdings (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  lot public.lot_type not null,
  qty integer not null default 0 check (qty >= 0),
  cost_cents bigint not null default 0,          -- cost basis (long lots) or proceeds (SHORT lot)
  updated_at timestamptz not null default now(),
  unique (team_id, company_id, lot)
);
create index holdings_company_idx on public.holdings (company_id, lot);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  round_id uuid not null references public.rounds (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.order_type not null,
  qty integer not null check (qty > 0 and qty <= 100000),
  status public.order_status not null default 'PENDING',
  entry_price integer not null check (entry_price > 0),
  reserve_cents bigint not null default 0 check (reserve_cents >= 0),
  fill_price integer check (fill_price > 0),
  filled_at timestamptz,
  cancelled_at timestamptz,
  client_ref text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (team_id, client_ref)
);
create index orders_round_status_idx on public.orders (round_id, status);
create index orders_team_status_idx on public.orders (team_id, status);

create table public.ipo_bids (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  qty_requested integer not null check (qty_requested between 0 and 4000),
  qty_allocated integer check (qty_allocated >= 0 and qty_allocated <= qty_requested),
  price integer not null check (price > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (team_id, company_id)
);

-- Every price change: one CLEARING row per company per round (even with no trades),
-- plus one row per one-off adjustment (IPO, CRISIS, PLAN_TIER, FLASH_TIER, CLOSE).
create table public.round_prices (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  round_id uuid references public.rounds (id) on delete cascade,
  kind public.price_kind not null,
  market_before integer,
  market_after integer not null check (market_after > 0),
  ai_before integer,
  ai_after integer,
  buy_qty integer not null default 0,
  sell_qty integer not null default 0,
  short_qty integer not null default 0,
  cover_qty integer not null default 0,
  net_qty integer not null default 0,
  capped_net integer not null default 0 check (capped_net between -10000 and 10000),
  tier_bp integer,
  created_at timestamptz not null default now(),
  check ((kind = 'CLEARING') = (round_id is not null))
);
create unique index round_prices_clearing_uq on public.round_prices (round_id, company_id) where kind = 'CLEARING';
create unique index round_prices_once_uq on public.round_prices (company_id, kind) where kind <> 'CLEARING';
create index round_prices_event_idx on public.round_prices (event_id, created_at);

-- ───────────────────────────── Rescue agreements ─────────────────────────────

create table public.fees (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  squad_id uuid not null unique references public.squads (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  consulting_team_id uuid not null references public.teams (id) on delete cascade,
  cash_cents bigint not null default 0 check (cash_cents between 0 and 3500000),
  shares integer not null default 0 check (shares between 0 and 3000),
  value_cents bigint not null default 0 check (value_cents between 0 and 3500000),
  version integer not null default 1,
  product_confirmed_at timestamptz,
  consulting_confirmed_at timestamptz,
  executed_at timestamptz,
  is_default boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by_team uuid
);

create table public.deals (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  squad_id uuid not null unique references public.squads (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  finance_team_id uuid not null references public.teams (id) on delete cascade,
  amount_cents bigint check (amount_cents between 4000000 and 8000000),
  price_cents integer check (price_cents > 0),
  shares integer check (shares > 0),
  cash_moved_cents bigint check (cash_moved_cents > 0),
  version integer not null default 1,
  signed_product_at timestamptz,
  signed_consulting_at timestamptz,
  signed_finance_at timestamptz,
  executed_at timestamptz,
  updated_at timestamptz not null default now(),
  updated_by_team uuid
);

-- ───────────────────────────── Submissions and the AI judge ─────────────────────────────

-- Working drafts, private to the squad. Optimistic locking through version.
create table public.submission_drafts (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  squad_id uuid not null references public.squads (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  content jsonb not null default '{}',
  version integer not null default 0,
  updated_at timestamptz not null default now(),
  updated_by_team uuid,
  unique (squad_id, type)
);

-- Submitted versions. Immutable except that a newer on-time submission marks the older one superseded.
create table public.submissions (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  squad_id uuid not null references public.squads (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  content jsonb not null,
  body_text text not null,
  word_count integer not null check (word_count >= 0),
  submitted_at timestamptz not null default now(),
  submitted_by_team uuid not null,
  superseded_at timestamptz
);
create index submissions_company_type_idx on public.submissions (company_id, type, submitted_at desc);
create unique index submissions_current_uq on public.submissions (company_id, type) where superseded_at is null;

create table public.judge_runs (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  submission_id uuid not null references public.submissions (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  generation smallint not null default 1,            -- increases on a technical-appeal re-run
  run_no smallint not null check (run_no between 1 and 5),
  model text,
  prompt_sha text,
  status public.judge_run_status not null default 'QUEUED',
  attempts smallint not null default 0,
  locked_at timestamptz,
  request_text text,
  raw_response text,
  breakdown jsonb,
  total smallint check (total between 0 and 100),
  rationale text,
  error text,
  latency_ms integer,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (submission_id, generation, run_no)
);
create index judge_runs_status_idx on public.judge_runs (event_id, status);

create table public.scores (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  submission_id uuid references public.submissions (id),
  generation smallint not null default 1,
  status public.score_status not null default 'PENDING',
  run_totals smallint[] not null default '{}',
  median smallint check (median between 0 and 100),
  missing boolean not null default false,
  late boolean not null default false,
  capped boolean not null default false,
  penalty smallint not null default 0,
  final_score smallint check (final_score between 0 and 100),
  tier_bp integer,
  breakdown jsonb,
  rationale text,
  released_at timestamptz,
  released_by uuid,
  updated_at timestamptz not null default now(),
  unique (company_id, type)
);

create table public.injection_logs (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  submission_id uuid not null references public.submissions (id) on delete cascade,
  squad_id uuid not null references public.squads (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  line text not null,
  pattern text not null,
  created_at timestamptz not null default now()
);

-- ───────────────────────────── Consultant calls ─────────────────────────────

create table public.calls (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  consultant_team_id uuid not null references public.teams (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  call_no smallint not null check (call_no between 1 and 3),
  direction public.call_dir,
  made_at timestamptz,
  baseline_price integer,
  judged_price integer,
  correct boolean,
  earnings_cents bigint not null default 0,
  unique (consultant_team_id, company_id, call_no)
);

-- ───────────────────────────── Q&A and bulletins ─────────────────────────────

create table public.qa_questions (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  asker_team_id uuid not null references public.teams (id) on delete cascade,  -- hidden from teams
  body text not null check (length(body) between 1 and 2000),
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);
create index qa_questions_company_idx on public.qa_questions (company_id, created_at);

create table public.qa_answers (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  question_id uuid not null references public.qa_questions (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  body text not null check (length(body) between 1 and 1500),
  word_count integer not null check (word_count between 1 and 100),
  created_at timestamptz not null default now()
);
create index qa_answers_question_idx on public.qa_answers (question_id);

create table public.bulletins (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  kind public.bulletin_kind not null default 'GENERAL',
  title text not null check (length(title) between 1 and 140),
  body text not null default '',
  published_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index bulletins_event_idx on public.bulletins (event_id, published_at desc);

-- ───────────────────────────── Ledger ─────────────────────────────

-- Append-only. One row per party per leg; team_id NULL means the exchange.
-- Invariant: teams.cash_cents = sum(cash_delta_cents) and holdings.qty = sum(share_delta) per lot.
create table public.ledger_entries (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  txn_id uuid not null,
  kind public.ledger_kind not null,
  team_id uuid references public.teams (id) on delete cascade,
  company_id uuid references public.companies (id) on delete cascade,
  lot public.lot_type,
  cash_delta_cents bigint not null default 0,
  share_delta integer not null default 0,
  price_cents integer,
  round_id uuid references public.rounds (id) on delete cascade,
  ref_table text,
  ref_id uuid,
  memo text,
  created_at timestamptz not null default now(),
  created_by uuid,
  check (share_delta = 0 or (company_id is not null and lot is not null))
);
create index ledger_team_idx on public.ledger_entries (team_id, id);
create index ledger_event_idx on public.ledger_entries (event_id, id);
create index ledger_txn_idx on public.ledger_entries (txn_id);

-- What every team may see: transfers labelled by squad and role (never team names),
-- per-round market totals, price adjustments and published corrections.
create table public.public_ledger (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  txn_id uuid,
  kind text not null,
  label text not null,
  company_id uuid references public.companies (id) on delete cascade,
  ticker text,
  cash_cents bigint,
  shares integer,
  price_cents integer,
  round_number smallint,
  details jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index public_ledger_event_idx on public.public_ledger (event_id, id);

create table public.corrections (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  requested_by uuid not null,
  requested_at timestamptz not null default now(),
  reason text not null check (length(reason) >= 10),
  entries jsonb not null,
  status public.correction_status not null default 'PENDING',
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  applied_txn_id uuid,
  published_at timestamptz,
  check (decided_by is null or decided_by <> requested_by)
);

-- ───────────────────────────── Fairness and results ─────────────────────────────

create table public.flags (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  kind smallint not null check (kind between 1 and 3),
  company_id uuid references public.companies (id) on delete cascade,
  team_ids uuid[] not null default '{}',
  details jsonb not null default '{}',
  status public.flag_status not null default 'OPEN',
  decided_by uuid,
  decided_at timestamptz,
  reason text,
  created_at timestamptz not null default now(),
  check (status = 'OPEN' or (decided_by is not null and length(coalesce(reason, '')) >= 5))
);

create table public.results (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  team_id uuid not null unique references public.teams (id) on delete cascade,
  track public.track not null,
  final_value_cents bigint not null,
  start_value_cents bigint not null,
  return_bp bigint,
  tiebreak jsonb not null default '{}',
  rank integer,
  eligible boolean not null default true,
  details jsonb not null default '{}',
  computed_at timestamptz not null default now()
);

create table public.awards (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  code text not null,
  place smallint not null default 1,
  team_id uuid references public.teams (id) on delete cascade,
  company_id uuid references public.companies (id) on delete cascade,
  metric jsonb not null default '{}',
  unique (event_id, code, place)
);

-- ───────────────────────────── Operations ─────────────────────────────

-- Append-only record of every change: who, what, before, after, when.
create table public.audit_log (
  id bigserial primary key,
  event_id uuid,
  at timestamptz not null default clock_timestamp(),
  actor_user_id uuid,
  actor_role text,
  actor_team_id uuid,
  action text not null,
  entity text not null,
  entity_id text,
  before jsonb,
  after jsonb
);
create index audit_log_event_idx on public.audit_log (event_id, id);
create index audit_log_entity_idx on public.audit_log (entity, entity_id);

create table public.rate_limits (
  team_id uuid not null references public.teams (id) on delete cascade,
  bucket text not null,
  window_start timestamptz not null,
  count integer not null default 0,
  primary key (team_id, bucket)
);

create table public.error_log (
  id bigserial primary key,
  event_id uuid references public.events (id) on delete cascade,
  at timestamptz not null default now(),
  source text not null,
  message text not null,
  context jsonb not null default '{}'
);
insert into supabase_migrations.schema_migrations (version, name) values ('20261007000002', 'tables') on conflict (version) do nothing;
commit;

-- ========== 20261007000003_access.sql ==========
begin;
-- Access control.
--   • Clients (anon, authenticated) get SELECT only, filtered by Row Level Security.
--   • Every write goes through a SECURITY DEFINER game function (added in later migrations).
--   • Helpers live in schema app, which PostgREST does not expose.

-- ───────────────────────────── Identity helpers ─────────────────────────────

create or replace function app.my_role()
returns public.account_role
language sql stable security definer set search_path = ''
as $$
  select a.role from public.accounts a where a.user_id = auth.uid()
$$;

create or replace function app.my_team_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select a.team_id from public.accounts a where a.user_id = auth.uid()
$$;

-- Event of the calling team; NULL for staff and display accounts.
create or replace function app.my_event_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select t.event_id
  from public.accounts a
  join public.teams t on t.id = a.team_id
  where a.user_id = auth.uid()
$$;

create or replace function app.my_squad_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select s.id
  from public.accounts a
  join public.squads s
    on a.team_id in (s.product_team_id, s.consulting_team_id, s.finance_team_id)
  where a.user_id = auth.uid()
$$;

create or replace function app.my_dealt_cards()
returns uuid[]
language sql stable security definer set search_path = ''
as $$
  select coalesce(s.dealt_card_ids, '{}')
  from public.squads s
  where s.id = app.my_squad_id()
$$;

create or replace function app.is_staff()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select a.role in ('ORGANISER', 'FAIRNESS') from public.accounts a where a.user_id = auth.uid()),
    false)
$$;

create or replace function app.is_organiser()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select a.role = 'ORGANISER' from public.accounts a where a.user_id = auth.uid()),
    false)
$$;

create or replace function app.is_fairness()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select a.role = 'FAIRNESS' from public.accounts a where a.user_id = auth.uid()),
    false)
$$;

-- Staff and the projector see every event's public data; a team sees only its own event.
create or replace function app.sees_all_events()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select a.role in ('ORGANISER', 'FAIRNESS', 'DISPLAY') from public.accounts a where a.user_id = auth.uid()),
    false)
$$;

create or replace function app.phase_reached(p_event uuid, p_phase public.phase_code)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select e.current_phase >= p_phase from public.events e where e.id = p_event), false)
$$;

create or replace function app.score_released(p_event uuid, p_type public.submission_type)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.scores s
    where s.event_id = p_event and s.type = p_type and s.status = 'RELEASED'
  )
$$;

-- ───────────────────────────── Grants ─────────────────────────────

-- Supabase grants ALL on new objects to anon/authenticated by default. Undo that for this schema.
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
alter default privileges in schema app revoke execute on functions from public, anon, authenticated;

revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
revoke all on all functions in schema app from public, anon, authenticated;

-- Policy expressions run as the querying role, so it needs the helpers.
revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;
grant execute on all functions in schema app to authenticated, service_role;

grant select on
  public.events,
  public.phases,
  public.deadlines,
  public.rounds,
  public.teams,
  public.members,
  public.accounts,
  public.problem_cards,
  public.crisis_cards,
  public.squads,
  public.companies,
  public.coverage,
  public.holdings,
  public.orders,
  public.ipo_bids,
  public.round_prices,
  public.fees,
  public.deals,
  public.submission_drafts,
  public.submissions,
  public.judge_runs,
  public.scores,
  public.injection_logs,
  public.calls,
  public.qa_answers,
  public.bulletins,
  public.ledger_entries,
  public.public_ledger,
  public.corrections,
  public.flags,
  public.results,
  public.awards,
  public.audit_log,
  public.error_log,
  public.event_secrets
to authenticated;

-- The asker of a question is never shown to teams.
grant select (id, event_id, company_id, body, hidden, created_at) on public.qa_questions to authenticated;

-- rate_limits: no client access at all.

-- ───────────────────────────── Row Level Security ─────────────────────────────

do $$
declare t text;
begin
  foreach t in array array[
    'events', 'event_secrets', 'phases', 'deadlines', 'rounds', 'teams', 'members', 'accounts',
    'problem_cards', 'crisis_cards', 'squads', 'companies', 'coverage', 'holdings', 'orders',
    'ipo_bids', 'round_prices', 'fees', 'deals', 'submission_drafts', 'submissions', 'judge_runs',
    'scores', 'injection_logs', 'calls', 'qa_questions', 'qa_answers', 'bulletins',
    'ledger_entries', 'public_ledger', 'corrections', 'flags', 'results', 'awards', 'audit_log',
    'rate_limits', 'error_log'
  ] loop
    -- Not FORCE: the owner (postgres) runs the SECURITY DEFINER game functions and must bypass RLS.
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- "Public" below means: any signed-in account of this event (or staff/display, who see all events).
-- Helpers are wrapped in (select …) so Postgres evaluates them once per statement.

-- Public to the event
create policy events_read on public.events for select to authenticated
  using ((select app.sees_all_events()) or id = (select app.my_event_id()));

create policy phases_read on public.phases for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy deadlines_read on public.deadlines for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy rounds_read on public.rounds for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy round_prices_read on public.round_prices for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy public_ledger_read on public.public_ledger for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy qa_questions_read on public.qa_questions for select to authenticated
  using ((select app.is_staff())
     or (not hidden and ((select app.sees_all_events()) or event_id = (select app.my_event_id()))));

create policy qa_answers_read on public.qa_answers for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

create policy bulletins_read on public.bulletins for select to authenticated
  using ((select app.is_staff())
     or (published_at is not null and published_at <= now()
         and ((select app.sees_all_events()) or event_id = (select app.my_event_id()))));

-- Own team
create policy teams_read on public.teams for select to authenticated
  using ((select app.is_staff()) or id = (select app.my_team_id()));

create policy members_read on public.members for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

create policy accounts_read on public.accounts for select to authenticated
  using ((select app.is_staff()) or user_id = (select auth.uid()));

create policy holdings_read on public.holdings for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

create policy orders_read on public.orders for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

create policy ipo_bids_read on public.ipo_bids for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

create policy ledger_entries_read on public.ledger_entries for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

create policy calls_read on public.calls for select to authenticated
  using ((select app.is_staff()) or consultant_team_id = (select app.my_team_id()));

create policy coverage_read on public.coverage for select to authenticated
  using ((select app.is_staff()) or consultant_team_id = (select app.my_team_id()));

-- Own squad
create policy squads_read on public.squads for select to authenticated
  using ((select app.is_staff()) or id = (select app.my_squad_id()));

create policy fees_read on public.fees for select to authenticated
  using ((select app.is_staff()) or squad_id = (select app.my_squad_id()));

create policy deals_read on public.deals for select to authenticated
  using ((select app.is_staff()) or squad_id = (select app.my_squad_id()));

create policy submission_drafts_read on public.submission_drafts for select to authenticated
  using ((select app.is_staff()) or squad_id = (select app.my_squad_id()));

create policy problem_cards_read on public.problem_cards for select to authenticated
  using ((select app.is_staff()) or id = any (app.my_dealt_cards()));

-- Unlocked by phase or release
create policy companies_read on public.companies for select to authenticated
  using ((select app.is_staff())
     or squad_id = (select app.my_squad_id())
     or (((select app.sees_all_events()) or event_id = (select app.my_event_id()))
         and app.phase_reached(event_id, 'READING')));

create policy submissions_read on public.submissions for select to authenticated
  using ((select app.is_staff())
     or squad_id = (select app.my_squad_id())
     or (superseded_at is null
         and ((select app.sees_all_events()) or event_id = (select app.my_event_id()))
         and ((type = 'PITCH' and app.phase_reached(event_id, 'READING'))
           or (type = 'PLAN' and app.phase_reached(event_id, 'PLANS_PUBLISHED'))
           or (type = 'FLASH' and app.score_released(event_id, 'FLASH')))));

create policy crisis_cards_read on public.crisis_cards for select to authenticated
  using ((select app.is_staff())
     or (((select app.sees_all_events()) or event_id = (select app.my_event_id()))
         and app.phase_reached(event_id, 'CRISIS')));

create policy scores_read on public.scores for select to authenticated
  using ((select app.is_staff())
     or (status = 'RELEASED'
         and ((select app.sees_all_events()) or event_id = (select app.my_event_id()))));

create policy results_read on public.results for select to authenticated
  using ((select app.is_staff())
     or (((select app.sees_all_events()) or event_id = (select app.my_event_id()))
         and app.phase_reached(event_id, 'AWARDS')));

create policy awards_read on public.awards for select to authenticated
  using ((select app.is_staff())
     or (((select app.sees_all_events()) or event_id = (select app.my_event_id()))
         and app.phase_reached(event_id, 'AWARDS')));

-- Staff only
create policy event_secrets_read on public.event_secrets for select to authenticated
  using ((select app.is_staff()));

create policy judge_runs_read on public.judge_runs for select to authenticated
  using ((select app.is_staff()));

create policy injection_logs_read on public.injection_logs for select to authenticated
  using ((select app.is_staff()));

create policy corrections_read on public.corrections for select to authenticated
  using ((select app.is_staff()));

create policy audit_log_read on public.audit_log for select to authenticated
  using ((select app.is_staff()));

create policy error_log_read on public.error_log for select to authenticated
  using ((select app.is_staff()));

-- Fairness officer only
create policy flags_read on public.flags for select to authenticated
  using ((select app.is_fairness()));

-- rate_limits: RLS on, no policy → no rows for any client role.
insert into supabase_migrations.schema_migrations (version, name) values ('20261007000003', 'access') on conflict (version) do nothing;
commit;

-- ========== 20261007000004_integrity.sql ==========
begin;
-- Integrity triggers: audit log, append-only tables, price guard, staff/team separation.

-- ───────────────────────────── Audit log ─────────────────────────────

create or replace function app.audit_actor(out user_id uuid, out role text, out team_id uuid)
language plpgsql stable security definer set search_path = ''
as $$
begin
  user_id := auth.uid();
  if user_id is not null then
    select a.role::text, a.team_id into role, team_id from public.accounts a where a.user_id = auth.uid();
  end if;
  role := coalesce(role, nullif(current_setting('app.actor', true), ''), 'system');
end
$$;

create or replace function app.audit_row()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid;
  v_role text;
  v_team uuid;
  v_before jsonb;
  v_after jsonb;
begin
  if current_setting('app.allow_purge', true) = 'on' then
    return null;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then v_before := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_after := to_jsonb(new); end if;
  if tg_op = 'UPDATE' and v_before = v_after then
    return null;
  end if;
  select a.user_id, a.role, a.team_id into v_user, v_role, v_team from app.audit_actor() a;
  insert into public.audit_log (event_id, actor_user_id, actor_role, actor_team_id, action, entity, entity_id, before, after)
  values (
    coalesce(v_after ->> 'event_id', v_before ->> 'event_id',
             case when tg_table_name = 'events' then coalesce(v_after ->> 'id', v_before ->> 'id') end)::uuid,
    v_user, v_role, v_team,
    lower(tg_op), tg_table_name,
    coalesce(v_after ->> 'id', v_before ->> 'id', v_after ->> 'user_id', v_before ->> 'user_id',
             v_after ->> 'event_id', v_before ->> 'event_id'),
    v_before, v_after);
  return null;
end
$$;

do $$
declare t text;
begin
  foreach t in array array[
    'events', 'event_secrets', 'phases', 'deadlines', 'rounds', 'teams', 'members', 'accounts',
    'problem_cards', 'crisis_cards', 'squads', 'companies', 'coverage', 'holdings', 'orders',
    'ipo_bids', 'fees', 'deals', 'submission_drafts', 'submissions', 'scores', 'calls',
    'qa_questions', 'qa_answers', 'bulletins', 'corrections', 'flags', 'results', 'awards'
  ] loop
    execute format(
      'create trigger audit after insert or update or delete on public.%I for each row execute function app.audit_row()', t);
  end loop;
end $$;

-- ───────────────────────────── Append-only tables ─────────────────────────────

create or replace function app.forbid_change()
returns trigger
language plpgsql
as $$
begin
  if current_setting('app.allow_purge', true) = 'on' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  raise exception '% is append-only', tg_table_name using errcode = '42501';
end
$$;

do $$
declare t text;
begin
  foreach t in array array['audit_log', 'ledger_entries', 'public_ledger', 'round_prices', 'injection_logs'] loop
    execute format(
      'create trigger append_only before update or delete on public.%I for each row execute function app.forbid_change()', t);
    execute format(
      'create trigger append_only_truncate before truncate on public.%I for each statement execute function app.forbid_change()', t);
  end loop;
end $$;

-- Submissions are immutable, except that a newer on-time submission marks the older one superseded.
create or replace function app.submissions_guard()
returns trigger
language plpgsql
as $$
begin
  if current_setting('app.allow_purge', true) = 'on' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'UPDATE'
     and old.superseded_at is null and new.superseded_at is not null
     and (to_jsonb(new) - 'superseded_at') = (to_jsonb(old) - 'superseded_at') then
    return new;
  end if;
  raise exception 'submissions are immutable once submitted' using errcode = '42501';
end
$$;

create trigger immutable before update or delete on public.submissions
  for each row execute function app.submissions_guard();
create trigger immutable_truncate before truncate on public.submissions
  for each statement execute function app.submissions_guard();

-- ───────────────────────────── Price guard ─────────────────────────────
-- Prices change only through clearing, the crisis shock and score tiers. Those functions set the
-- transaction-local setting app.price_writer; anything else (including the service role and the
-- dashboard table editor) is rejected.

create or replace function app.companies_price_guard()
returns trigger
language plpgsql
as $$
declare
  v_writer text := coalesce(current_setting('app.price_writer', true), '');
begin
  if tg_op = 'INSERT' then
    if row(new.ipo_price, new.market_price, new.ai_price, new.post_crisis_price,
           new.closing_market_price, new.closing_price) is distinct from row(null::int, null::int, null::int, null::int, null::int, null::int)
       and v_writer = '' then
      raise exception 'a company is created without prices; prices are set by the game engine' using errcode = '42501';
    end if;
  elsif row(new.ipo_price, new.market_price, new.ai_price, new.post_crisis_price,
            new.closing_market_price, new.closing_price)
        is distinct from
        row(old.ipo_price, old.market_price, old.ai_price, old.post_crisis_price,
            old.closing_market_price, old.closing_price)
        and v_writer not in ('IPO', 'CLEARING', 'CRISIS', 'TIER', 'CLOSE', 'APPEAL') then
    raise exception 'prices can only change through clearing, the crisis shock or a score tier' using errcode = '42501';
  end if;
  return new;
end
$$;

create trigger price_guard before insert or update on public.companies
  for each row execute function app.companies_price_guard();

-- ───────────────────────────── Staff never belong to a team ─────────────────────────────
-- accounts.staff_never_in_team stops a staff login from being a team login. These triggers also stop
-- a staff member (identified by roll number) from being listed as a member of any team.

create or replace function app.members_roll_check()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.roll_number is not null and exists (
    select 1 from public.accounts a where a.role <> 'TEAM' and a.roll_number = new.roll_number
  ) then
    raise exception 'roll number % belongs to an organiser account; organisers cannot belong to a team', new.roll_number
      using errcode = '23514';
  end if;
  return new;
end
$$;

create trigger staff_not_member before insert or update on public.members
  for each row execute function app.members_roll_check();

create or replace function app.accounts_roll_check()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.role <> 'TEAM' and new.roll_number is not null and exists (
    select 1 from public.members m where m.roll_number = new.roll_number
  ) then
    raise exception 'roll number % is a team member; organisers cannot belong to a team', new.roll_number
      using errcode = '23514';
  end if;
  return new;
end
$$;

create trigger staff_not_member before insert or update on public.accounts
  for each row execute function app.accounts_roll_check();

revoke all on all functions in schema app from public, anon;
grant execute on all functions in schema app to authenticated, service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261007000004', 'integrity') on conflict (version) do nothing;
commit;

-- ========== 20261007000005_seed.sql ==========
begin;
-- Event seeding (service role only). The seed script creates the auth users first through the
-- Supabase Admin API, then calls seed_event() once: everything below runs in one transaction.

create or replace function public.seed_event(p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_e jsonb := p -> 'event';
  v_event uuid;
  v_rehearsal boolean := coalesce((v_e ->> 'is_rehearsal')::boolean, false);
  v_team jsonb;
  v_staff jsonb;
  v_team_id uuid;
  v_n_product int;
  v_n_consulting int;
  v_n_finance int;
  v_start bigint;
  v_txn uuid;
begin
  perform set_config('app.actor', 'seed', true);

  select count(*) filter (where x ->> 'track' = 'PRODUCT'),
         count(*) filter (where x ->> 'track' = 'CONSULTING'),
         count(*) filter (where x ->> 'track' = 'FINANCE')
    into v_n_product, v_n_consulting, v_n_finance
    from jsonb_array_elements(coalesce(p -> 'teams', '[]')) x;

  if not (v_n_product = v_n_consulting and v_n_consulting = v_n_finance) then
    raise exception 'each track needs the same number of teams (got % product, % consulting, % finance)',
      v_n_product, v_n_consulting, v_n_finance;
  end if;
  if v_n_product not between 3 and 50 then
    raise exception 'between 3 and 50 teams per track are needed (got %)', v_n_product;
  end if;
  if not v_rehearsal and v_n_product <> 50 then
    raise exception 'the live event needs exactly 50 teams per track (got %)', v_n_product;
  end if;

  insert into public.events (slug, name, is_rehearsal, clock_speed, timezone, starts_at, seed_commitment)
  values (
    v_e ->> 'slug',
    v_e ->> 'name',
    v_rehearsal,
    coalesce((v_e ->> 'clock_speed')::int, 1),
    coalesce(v_e ->> 'timezone', 'Asia/Kolkata'),
    (v_e ->> 'starts_at')::timestamptz,
    nullif(v_e ->> 'seed_commitment', '')
  )
  returning id into v_event;

  insert into public.phases (event_id, seq, code, starts_at, ends_at)
  select v_event, (x ->> 'seq')::smallint, (x ->> 'code')::public.phase_code,
         (x ->> 'starts_at')::timestamptz, (x ->> 'ends_at')::timestamptz
    from jsonb_array_elements(p -> 'schedule' -> 'phases') x;

  insert into public.rounds (event_id, number, phase, opens_at, closes_at)
  select v_event, (x ->> 'number')::smallint, (x ->> 'phase')::public.phase_code,
         (x ->> 'opens_at')::timestamptz, (x ->> 'closes_at')::timestamptz
    from jsonb_array_elements(p -> 'schedule' -> 'rounds') x;

  insert into public.deadlines (event_id, code, at)
  select v_event, (x ->> 'code')::public.deadline_code, (x ->> 'at')::timestamptz
    from jsonb_array_elements(p -> 'schedule' -> 'deadlines') x;

  for v_team in select * from jsonb_array_elements(p -> 'teams') loop
    insert into public.teams (event_id, code, track, name)
    values (v_event, v_team ->> 'code', (v_team ->> 'track')::public.track, v_team ->> 'name')
    returning id into v_team_id;

    insert into public.accounts (user_id, role, team_id, display_name)
    values ((v_team ->> 'user_id')::uuid, 'TEAM', v_team_id, v_team ->> 'code');

    insert into public.members (event_id, team_id, full_name, roll_number)
    select v_event, v_team_id, m ->> 'full_name', nullif(m ->> 'roll_number', '')
      from jsonb_array_elements(coalesce(v_team -> 'members', '[]')) m;

    if v_team ->> 'track' = 'PRODUCT' then
      insert into public.companies (event_id, product_team_id) values (v_event, v_team_id);
    end if;

    v_start := coalesce((p -> 'starting_cash_cents' ->> (v_team ->> 'track'))::bigint, 0);
    if v_start <> 0 then
      v_txn := gen_random_uuid();
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
      values (v_event, v_txn, 'STARTING_CASH', v_team_id, v_start, 'Starting cash'),
             (v_event, v_txn, 'STARTING_CASH', null, -v_start, 'Starting cash');
      update public.teams set cash_cents = cash_cents + v_start where id = v_team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents - v_start where id = v_event;
    end if;
  end loop;

  -- Staff accounts are global (they also run the rehearsal event).
  for v_staff in select * from jsonb_array_elements(coalesce(p -> 'staff', '[]')) loop
    if (v_staff ->> 'role') not in ('ORGANISER', 'FAIRNESS', 'DISPLAY') then
      raise exception 'staff role must be ORGANISER, FAIRNESS or DISPLAY (got %)', v_staff ->> 'role';
    end if;
    if exists (select 1 from public.accounts a
               where a.user_id = (v_staff ->> 'user_id')::uuid and a.role = 'TEAM') then
      raise exception 'staff account % is already a team login', v_staff ->> 'display_name';
    end if;
    insert into public.accounts (user_id, role, display_name, roll_number)
    values ((v_staff ->> 'user_id')::uuid, (v_staff ->> 'role')::public.account_role,
            v_staff ->> 'display_name', nullif(v_staff ->> 'roll_number', ''))
    on conflict (user_id) do update
      set role = excluded.role, display_name = excluded.display_name, roll_number = excluded.roll_number;
  end loop;

  insert into public.problem_cards (event_id, number, sector, title, body)
  select v_event, (x ->> 'number')::smallint, x ->> 'sector', x ->> 'title', x ->> 'body'
    from jsonb_array_elements(coalesce(p -> 'problem_cards', '[]')) x;

  insert into public.crisis_cards (event_id, category, number, title, body)
  select v_event, x ->> 'category', coalesce((x ->> 'number')::smallint, 1), x ->> 'title', x ->> 'body'
    from jsonb_array_elements(coalesce(p -> 'crisis_cards', '[]')) x;

  return v_event;
end
$$;

-- Deletes a rehearsal event, or a live event that has not started, with everything in it.
-- Auth users are kept so the seed script can reuse them.
create or replace function public.purge_event(p_slug text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_rehearsal boolean;
  v_phase public.phase_code;
begin
  select id, is_rehearsal, current_phase into v_id, v_rehearsal, v_phase
    from public.events where slug = p_slug;
  if v_id is null then
    return;
  end if;
  if not (v_rehearsal or v_phase = 'SETUP') then
    raise exception 'only a rehearsal event or an event still in SETUP can be purged';
  end if;
  insert into public.audit_log (event_id, actor_role, action, entity, entity_id, before)
  values (v_id, coalesce(nullif(current_setting('app.actor', true), ''), 'system'), 'purge', 'events', v_id::text,
          jsonb_build_object('slug', p_slug, 'phase', v_phase));
  perform set_config('app.allow_purge', 'on', true);
  delete from public.accounts a using public.teams t where a.team_id = t.id and t.event_id = v_id;
  delete from public.events where id = v_id;
  perform set_config('app.allow_purge', 'off', true);
end
$$;

revoke all on function public.seed_event(jsonb) from public, anon, authenticated;
revoke all on function public.purge_event(text) from public, anon, authenticated;
grant execute on function public.seed_event(jsonb) to service_role;
grant execute on function public.purge_event(text) to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261007000005', 'seed') on conflict (version) do nothing;
commit;

-- ========== 20261008000006_engine_rules.sql ==========
begin;
-- The game engine's rules in SQL. Each function is a direct port of a function in packages/engine/src and is
-- checked against it by supabase/tests/parity.test.ts on thousands of generated cases. All arithmetic is in
-- integers / exact numeric; rounding is half-up (ties away from zero) after every multiplication.

-- ───────────────────────────── money.ts ─────────────────────────────

-- round(num ÷ den), ties away from zero.
create or replace function app.div_round_half_up(num numeric, den numeric)
returns bigint
language sql immutable strict parallel safe
as $$
  select (sign(num) * sign(den) * div(2 * abs(num) + abs(den), 2 * abs(den)))::bigint
$$;

create or replace function app.floor_div(num numeric, den numeric)
returns bigint
language sql immutable strict parallel safe
as $$
  select div(num, den)::bigint
$$;

-- amount × num ÷ den, rounded half-up at once.
create or replace function app.mul_rate(amount numeric, num numeric, den numeric)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.div_round_half_up(amount * num, den)
$$;

create or replace function app.avg_half_up(a numeric, b numeric)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.div_round_half_up(a + b, 2)
$$;

-- ───────────────────────────── prices.ts ─────────────────────────────

create or replace function app.tier_bp(p_type public.submission_type, p_score integer)
returns integer
language plpgsql immutable strict parallel safe
as $$
begin
  if p_score < 0 or p_score > 100 then
    raise exception 'score must be 0–100, got %', p_score;
  end if;
  return case p_type
    when 'PITCH' then case when p_score >= 80 then 1000 when p_score >= 60 then 500 when p_score >= 50 then 0
                           when p_score >= 40 then -500 else -1000 end
    when 'PLAN' then case when p_score >= 90 then 2500 when p_score >= 80 then 2000 when p_score >= 70 then 1000
                          when p_score >= 60 then 500 when p_score >= 50 then 0 when p_score >= 40 then -1000 else -2000 end
    else case when p_score >= 70 then 500 when p_score >= 50 then 0 else -500 end
  end;
end
$$;

create or replace function app.apply_tier(p_price bigint, p_bp integer)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(p_price, 10000 + p_bp, 10000)
$$;

create or replace function app.ipo_price(p_pitch_score integer)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.apply_tier(1000, app.tier_bp('PITCH', p_pitch_score))
$$;

create or replace function app.capped_net(p_net bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select greatest(-10000, least(10000, p_net))
$$;

-- new = old × (100,000 + clamp(net, −10,000, 10,000)) ÷ 100,000, rounded half-up.
create or replace function app.clearing_price(p_old bigint, p_net bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(p_old, 100000 + app.capped_net(p_net), 100000)
$$;

create or replace function app.crisis_shock(p_price bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(p_price, 85, 100)
$$;

-- ───────────────────────────── ipo.ts ─────────────────────────────

create or replace function app.ipo_allocation(p_qty bigint, p_available bigint, p_total bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select case when p_total <= p_available then p_qty
              else app.floor_div(p_qty::numeric * p_available, p_total::numeric * 10) * 10 end
$$;

-- ───────────────────────────── trading.ts ─────────────────────────────

create or replace function app.buy_reserve(p_qty bigint, p_price bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(p_qty::numeric * p_price, 110, 100)
$$;

create or replace function app.short_reserve(p_qty bigint, p_price bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(app.mul_rate(p_qty::numeric * p_price, 150, 100), 110, 100)
$$;

create or replace function app.short_collateral(p_qty bigint, p_price bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.mul_rate(p_qty::numeric * p_price, 150, 100)
$$;

-- validateOrder(ctx, order) with the same JSON shapes as the engine's OrderContext and OrderRequest.
-- Returns {"ok":true,"reserve":…,"entryPrice":…} or {"ok":false,"code":…}. The order of checks is part of
-- the contract.
create or replace function app.check_order(ctx jsonb, ord jsonb)
returns jsonb
language plpgsql immutable parallel safe
as $$
declare
  fund jsonb := ctx -> 'fund';
  prices jsonb := ctx -> 'prices';
  repl text := ctx ->> 'replacingOrderId';
  company text := ord ->> 'companyId';
  typ text := ord ->> 'type';
  qty numeric;
  price bigint;
  pos jsonb;
  ex numeric;
  sh numeric;
  cash numeric := (fund ->> 'cash')::numeric;
  coll numeric := (fund ->> 'collateral')::numeric;
  pend_same numeric;
  reserved numeric;
  reserve bigint;
  exposure numeric;
begin
  if typ not in ('BUY', 'SELL', 'SHORT', 'COVER') then
    raise exception 'unknown order type %', typ;
  end if;
  if fund ->> 'track' is distinct from 'FINANCE' then return jsonb_build_object('ok', false, 'code', 'NOT_A_FUND'); end if;
  if ctx ->> 'trading' = 'PAUSED' then return jsonb_build_object('ok', false, 'code', 'TRADING_PAUSED'); end if;
  if ctx ->> 'trading' is distinct from 'OPEN' then return jsonb_build_object('ok', false, 'code', 'TRADING_HALTED'); end if;
  if jsonb_typeof(ord -> 'qty') is distinct from 'number' then return jsonb_build_object('ok', false, 'code', 'BAD_QUANTITY'); end if;
  qty := (ord ->> 'qty')::numeric;
  if qty <> trunc(qty) or qty < 1 or qty > 100000 then return jsonb_build_object('ok', false, 'code', 'BAD_QUANTITY'); end if;
  if company = fund ->> 'squadCompanyId' then return jsonb_build_object('ok', false, 'code', 'INSIDER'); end if;
  price := (prices ->> company)::bigint;
  if price is null then return jsonb_build_object('ok', false, 'code', 'NOT_LISTED'); end if;

  pos := coalesce(fund -> 'positions' -> company, '{}'::jsonb);
  ex := coalesce((pos ->> 'exchangeQty')::numeric, 0);
  sh := coalesce((pos ->> 'shortQty')::numeric, 0);

  if typ in ('BUY', 'SHORT') and cash < coll then
    return jsonb_build_object('ok', false, 'code', 'COLLATERAL_DEFICIT');
  end if;

  select coalesce(sum((p ->> 'qty')::numeric), 0) into pend_same
    from jsonb_array_elements(coalesce(fund -> 'pending', '[]'::jsonb)) p
   where p ->> 'companyId' = company and p ->> 'type' = typ and (repl is null or p ->> 'id' <> repl);
  select coalesce(sum((p ->> 'reserve')::numeric), 0) into reserved
    from jsonb_array_elements(coalesce(fund -> 'pending', '[]'::jsonb)) p
   where repl is null or p ->> 'id' <> repl;

  if typ = 'BUY' then
    if ex + pend_same + qty > 4000 then return jsonb_build_object('ok', false, 'code', 'LONG_LIMIT'); end if;
    reserve := app.buy_reserve(qty::bigint, price);
    if reserve > cash - coll - reserved then return jsonb_build_object('ok', false, 'code', 'INSUFFICIENT_CASH'); end if;
    return jsonb_build_object('ok', true, 'reserve', reserve, 'entryPrice', price);
  elsif typ = 'SELL' then
    if qty > ex - pend_same then return jsonb_build_object('ok', false, 'code', 'NOT_ENOUGH_SHARES'); end if;
    return jsonb_build_object('ok', true, 'reserve', 0, 'entryPrice', price);
  elsif typ = 'SHORT' then
    if sh + pend_same + qty > 2000 then return jsonb_build_object('ok', false, 'code', 'SHORT_LIMIT'); end if;
    with companies as (
      select key as c from jsonb_object_keys(coalesce(fund -> 'positions', '{}'::jsonb)) key
      union
      select p ->> 'companyId' from jsonb_array_elements(coalesce(fund -> 'pending', '[]'::jsonb)) p
    ), q as (
      select c,
             coalesce((fund -> 'positions' -> c ->> 'shortQty')::numeric, 0)
             + coalesce((select sum((p ->> 'qty')::numeric)
                           from jsonb_array_elements(coalesce(fund -> 'pending', '[]'::jsonb)) p
                          where p ->> 'companyId' = c and p ->> 'type' = 'SHORT'
                            and (repl is null or p ->> 'id' <> repl)), 0) as short_qty
        from companies
    )
    select qty * price + coalesce(sum(short_qty * (prices ->> c)::numeric) filter (where short_qty > 0), 0)
      into exposure
      from q;
    if exposure > 25000000 then return jsonb_build_object('ok', false, 'code', 'SHORT_EXPOSURE'); end if;
    reserve := app.short_reserve(qty::bigint, price);
    if reserve > cash - coll - reserved then return jsonb_build_object('ok', false, 'code', 'INSUFFICIENT_CASH'); end if;
    return jsonb_build_object('ok', true, 'reserve', reserve, 'entryPrice', price);
  else
    if qty > sh - pend_same then return jsonb_build_object('ok', false, 'code', 'NOT_ENOUGH_SHORT'); end if;
    return jsonb_build_object('ok', true, 'reserve', 0, 'entryPrice', price);
  end if;
end
$$;

-- ───────────────────────────── rescue.ts ─────────────────────────────

-- validateFee: returns null when valid, else the rejection code.
create or replace function app.check_fee(p_cash bigint, p_shares bigint, p_ipo_price bigint, p_company_cash bigint, p_retained bigint)
returns text
language sql immutable strict parallel safe
as $$
  select case
    when p_cash < 0 or p_shares < 0 then 'BAD_TERMS'
    when p_shares > 3000 then 'TOO_MANY_SHARES'
    when p_cash + p_shares * p_ipo_price not between 1000000 and 3500000 then 'FEE_RANGE'
    when p_cash > p_company_cash then 'NOT_ENOUGH_CASH'
    when p_shares > p_retained then 'NOT_ENOUGH_SHARES'
  end
$$;

create or replace function app.fee_value(p_cash bigint, p_shares bigint, p_ipo_price bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select p_cash + p_shares * p_ipo_price
$$;

create or replace function app.deal_band_min(p_post_crisis bigint)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.floor_div(p_post_crisis + 1, 2)
$$;

-- validateDealTerms: null when valid, else the rejection code.
create or replace function app.check_deal_terms(p_amount bigint, p_price bigint, p_post_crisis bigint)
returns text
language sql immutable strict parallel safe
as $$
  select case
    when p_price <= 0 then 'BAD_TERMS'
    when p_amount < 4000000 or p_amount > 8000000 then 'AMOUNT_RANGE'
    when p_price * 2 < p_post_crisis or p_price > p_post_crisis then 'PRICE_RANGE'
    when app.floor_div(p_amount, p_price) < 1 then 'NO_SHARES'
  end
$$;

-- validateDeal (terms + balances): null when valid, else the rejection code.
create or replace function app.check_deal(p_amount bigint, p_price bigint, p_post_crisis bigint, p_fund_available bigint, p_retained bigint)
returns text
language sql immutable strict parallel safe
as $$
  select coalesce(
    app.check_deal_terms(p_amount, p_price, p_post_crisis),
    case
      when app.floor_div(p_amount, p_price) * p_price > p_fund_available then 'FUND_CASH'
      when app.floor_div(p_amount, p_price) > p_retained then 'COMPANY_SHARES'
    end)
$$;

-- ───────────────────────────── calls.ts ─────────────────────────────

create or replace function app.judge_call(p_direction public.call_dir, p_baseline bigint, p_judged bigint)
returns boolean
language sql immutable parallel safe
as $$
  select coalesce(case p_direction when 'BUY' then p_judged > p_baseline when 'SELL' then p_judged < p_baseline end, false)
$$;

-- ───────────────────────────── judge.ts ─────────────────────────────

create or replace function app.median_score(p_totals integer[])
returns integer
language plpgsql immutable strict parallel safe
as $$
declare
  n int := coalesce(array_length(p_totals, 1), 0);
begin
  if n = 0 or n % 2 = 0 then
    raise exception 'median needs an odd number of runs';
  end if;
  return (select t from unnest(p_totals) t order by t offset (n - 1) / 2 limit 1);
end
$$;

-- The judge's rubric (RUBRICS): line → maximum points. Each rubric totals 100.
create or replace function app.rubric(p_type public.submission_type)
returns jsonb
language sql immutable strict parallel safe
as $$
  select case p_type
    when 'PITCH' then '{"problem": 25, "solution": 25, "business_model": 25, "advantage": 25}'::jsonb
    when 'PLAN' then '{"solves_crisis": 25, "money_logic": 20, "funding_and_deal": 20, "time_to_recovery": 15,
                       "new_risks": 10, "next_steps": 10}'::jsonb
    else '{"responds_to_news": 50, "realistic": 30, "clear": 20}'::jsonb
  end
$$;

-- validateJudgeOutput for a stored run: exactly the rubric's lines, each a whole number from 0 to its maximum,
-- a total equal to their sum, and a rationale.
create or replace function app.judge_run_valid(p_type public.submission_type, p_breakdown jsonb, p_total integer, p_rationale text)
returns boolean
language plpgsql immutable parallel safe
as $$
declare
  r record;
  v numeric;
  v_sum numeric := 0;
begin
  if p_type is null or p_breakdown is null or jsonb_typeof(p_breakdown) <> 'object' or p_total is null
     or p_rationale is null or p_rationale !~ '[^[:space:]]' then
    return false;
  end if;
  if exists (select 1 from jsonb_object_keys(p_breakdown) k where not app.rubric(p_type) ? k) then
    return false;
  end if;
  for r in select key, value::text::int as max from jsonb_each(app.rubric(p_type)) loop
    if jsonb_typeof(p_breakdown -> r.key) is distinct from 'number' then
      return false;
    end if;
    v := (p_breakdown ->> r.key)::numeric;
    if v <> trunc(v) or v < 0 or v > r.max then
      return false;
    end if;
    v_sum := v_sum + v;
  end loop;
  return v_sum = p_total;
end
$$;

create or replace function app.needs_extra_runs(p_totals integer[])
returns boolean
language sql immutable strict parallel safe
as $$
  select coalesce(array_length(p_totals, 1), 0) = 3
     and (select max(t) - min(t) from unnest(p_totals) t) > 10
$$;

-- injectionPenalty: the second (and later) offence of a squad costs 10 points (order PITCH → PLAN → FLASH).
create or replace function app.injection_penalty(p_type public.submission_type, p_pitch boolean, p_plan boolean, p_flash boolean)
returns integer
language sql immutable parallel safe
as $$
  select case
    when not coalesce(case p_type when 'PITCH' then p_pitch when 'PLAN' then p_plan else p_flash end, false) then 0
    when (coalesce(p_pitch, false)::int
          + (p_type in ('PLAN', 'FLASH') and coalesce(p_plan, false))::int
          + (p_type = 'FLASH' and coalesce(p_flash, false))::int) >= 2 then 10
    else 0
  end
$$;

-- finalScore: {"final","missing","capped","penalty"}. Missing/late → 0; else clamp(min(median, cap) − penalty, 0, 100).
create or replace function app.final_score(p_type public.submission_type, p_median integer, p_deal_signed boolean, p_penalty integer)
returns jsonb
language sql immutable parallel safe
as $$
  select case
    when p_median is null then jsonb_build_object('final', 0, 'missing', true, 'capped', false, 'penalty', 0)
    else jsonb_build_object(
      'final', greatest(0, least(100,
                 case when p_type = 'PLAN' and not coalesce(p_deal_signed, false) then least(p_median, 50) else p_median end
                 - coalesce(p_penalty, 0))),
      'missing', false,
      'capped', p_type = 'PLAN' and not coalesce(p_deal_signed, false),
      'penalty', coalesce(p_penalty, 0))
  end
$$;

-- ───────────────────────────── scoring.ts ─────────────────────────────

create or replace function app.plan_bonus(p_score integer)
returns bigint
language sql immutable strict parallel safe
as $$
  select greatest(-1000000, least(2500000, 50000::bigint * (p_score - 50)))
$$;

create or replace function app.return_bp(p_final numeric, p_start numeric)
returns bigint
language sql immutable strict parallel safe
as $$
  select app.div_round_half_up((p_final - p_start)::numeric * 10000, p_start)
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000006', 'engine_rules') on conflict (version) do nothing;
commit;

-- ========== 20261008000007_lottery_rng.sql ==========
begin;
-- The verifiable lottery's generator and draws in SQL: a port of packages/engine/src/lottery.ts, checked
-- against it draw for draw by supabase/tests/parity.test.ts.
--   root  = hex(SHA-256(seed || dice))
--   block i of a stream = SHA-256(root || ':' || stream || ':' || i), read as 8 big-endian uint32 words
--   int(n) = rejection sampling below 2^32 − (2^32 mod n); shuffle = Fisher–Yates from the end

create or replace function app.sha256_hex(p_text text)
returns text
language sql immutable strict parallel safe
as $$
  select encode(extensions.digest(convert_to(p_text, 'UTF8'), 'sha256'), 'hex')
$$;

create type app.rng_state as (root text, stream text, block integer, words bigint[]);

create or replace function app.rng_new(p_root text, p_stream text)
returns app.rng_state
language sql immutable strict parallel safe
as $$
  select row(p_root, p_stream, 0, '{}'::bigint[])::app.rng_state
$$;

create or replace function app.rng_uint32(inout st app.rng_state, out val bigint)
language plpgsql immutable parallel safe
as $$
declare
  h bytea;
  i int;
begin
  if coalesce(array_length(st.words, 1), 0) = 0 then
    h := extensions.digest(convert_to(st.root || ':' || st.stream || ':' || st.block, 'UTF8'), 'sha256');
    st.block := st.block + 1;
    st.words := '{}'::bigint[];
    for i in 0..7 loop
      st.words := st.words || ((get_byte(h, 4 * i)::bigint << 24) | (get_byte(h, 4 * i + 1)::bigint << 16)
                               | (get_byte(h, 4 * i + 2)::bigint << 8) | get_byte(h, 4 * i + 3)::bigint);
    end loop;
  end if;
  val := st.words[1];
  st.words := st.words[2:];
end
$$;

-- Uniform integer in [0, n).
create or replace function app.rng_int(inout st app.rng_state, n bigint, out val bigint)
language plpgsql immutable parallel safe
as $$
declare
  lim bigint;
  u bigint;
  rec record;
begin
  if n < 1 or n > 4294967296 then
    raise exception 'bad range %', n;
  end if;
  lim := 4294967296 - (4294967296 % n);
  loop
    select * into rec from app.rng_uint32(st);
    st := rec.st; u := rec.val;
    if u < lim then
      val := u % n;
      return;
    end if;
  end loop;
end
$$;

create or replace function app.rng_shuffle(inout st app.rng_state, items text[], out result text[])
language plpgsql immutable parallel safe
as $$
declare
  i int;
  j bigint;
  tmp text;
  rec record;
begin
  result := items;
  for i in reverse coalesce(array_length(items, 1), 0)..2 loop
    select * into rec from app.rng_int(st, i);
    st := rec.st; j := rec.val;
    tmp := result[i];
    result[i] := result[j + 1];
    result[j + 1] := tmp;
  end loop;
end
$$;

-- drawLottery minus the root: squads (sorted inputs, shuffled per track), 3 distinct problem cards per squad
-- with each card used at most 3 times, and coverage (random cycle, next two squads). Card keys must be given in
-- deck order. Output matches the engine's LotteryResult.squads.
create or replace function app.lottery_draw(p_root text, p_product text[], p_consulting text[], p_finance text[], p_cards text[])
returns jsonb
language plpgsql immutable parallel safe
as $$
declare
  n int := coalesce(array_length(p_product, 1), 0);
  st app.rng_state;
  p text[];
  c text[];
  f text[];
  hands text[][];
  left_count int[];
  candidates text[];
  hand text[];
  pick bigint;
  cycle text[];
  covers int[][];
  out jsonb := '[]'::jsonb;
  s int;
  k int;
  idx int;
  pos int;
  squad int;
  rec record;
begin
  if coalesce(array_length(p_consulting, 1), 0) <> n or coalesce(array_length(p_finance, 1), 0) <> n then
    raise exception 'tracks must be the same size';
  end if;
  if n < 3 then
    raise exception 'coverage needs at least 3 squads';
  end if;
  if (select count(distinct x) from unnest(p_cards) x) <> coalesce(array_length(p_cards, 1), 0) then
    raise exception 'duplicate card ids';
  end if;
  if coalesce(array_length(p_cards, 1), 0) < n + 2 then
    raise exception 'the deck needs at least 2 more cards than there are squads';
  end if;

  -- Squads.
  st := app.rng_new(p_root, 'squads');
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_product) x order by x collate "C"));
    st := rec.st; p := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_consulting) x order by x collate "C"));
    st := rec.st; c := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_finance) x order by x collate "C"));
    st := rec.st; f := rec.result;

  -- Problem cards.
  st := app.rng_new(p_root, 'problems');
  left_count := array_fill(3, array[array_length(p_cards, 1)]);
  hands := array_fill(null::text, array[n, 3]);
  for s in 1..n loop
    hand := '{}';
    for k in 1..3 loop
      candidates := '{}';
      for idx in 1..array_length(p_cards, 1) loop
        if left_count[idx] > 0 and not (p_cards[idx] = any (hand)) then
          candidates := candidates || p_cards[idx];
        end if;
      end loop;
      if coalesce(array_length(candidates, 1), 0) = 0 then
        raise exception 'the deck cannot deal 3 distinct cards to every squad';
      end if;
      select * into rec from app.rng_int(st, array_length(candidates, 1));
    st := rec.st; pick := rec.val;
      hand := hand || candidates[pick + 1];
      idx := array_position(p_cards, candidates[pick + 1]);
      left_count[idx] := left_count[idx] - 1;
    end loop;
    hands[s][1] := hand[1];
    hands[s][2] := hand[2];
    hands[s][3] := hand[3];
  end loop;

  -- Coverage: squads in a random cycle; each consultant covers the next two squads' companies.
  st := app.rng_new(p_root, 'coverage');
  select * into rec from app.rng_shuffle(st, array(select g::text from generate_series(0, n - 1) g));
    st := rec.st; cycle := rec.result;
  covers := array_fill(0, array[n, 2]);
  for pos in 1..n loop
    squad := cycle[pos]::int + 1;
    covers[squad][1] := cycle[(pos % n) + 1]::int + 1;
    covers[squad][2] := cycle[((pos + 1) % n) + 1]::int + 1;
  end loop;

  for s in 1..n loop
    out := out || jsonb_build_object(
      'number', s,
      'product', p[s],
      'consulting', c[s],
      'finance', f[s],
      'cards', jsonb_build_array(hands[s][1], hands[s][2], hands[s][3]),
      'covers', jsonb_build_array(p[covers[s][1]], p[covers[s][2]]));
  end loop;
  return out;
end
$$;

-- assignCrises: for squad index i (1-based here), the crisis card. Deck: [{"id","category","number"}].
create or replace function app.lottery_crises(p_root text, p_squads integer, p_deck jsonb)
returns text[]
language plpgsql immutable parallel safe
as $$
declare
  categories text[];
  st app.rng_state;
  ord text[];
  result text[] := array_fill(null::text, array[p_squads]);
  k int;
  squad int;
  cards text[];
  pick bigint;
  rec record;
begin
  categories := array(select d.cat from (select distinct x ->> 'category' as cat from jsonb_array_elements(p_deck) x) d
                        order by d.cat collate "C");
  if coalesce(array_length(categories, 1), 0) = 0 then
    raise exception 'the crisis deck is empty';
  end if;
  st := app.rng_new(p_root, 'crisis');
  select * into rec from app.rng_shuffle(st, array(select g::text from generate_series(0, p_squads - 1) g));
    st := rec.st; ord := rec.result;
  for k in 1..p_squads loop
    squad := ord[k]::int + 1;
    cards := array(select x ->> 'id' from jsonb_array_elements(p_deck) x
                    where x ->> 'category' = categories[((k - 1) % array_length(categories, 1)) + 1]
                    order by (x ->> 'number')::int);
    if array_length(cards, 1) = 1 then
      result[squad] := cards[1];
    else
      select * into rec from app.rng_int(st, array_length(cards, 1));
    st := rec.st; pick := rec.val;
      result[squad] := cards[pick + 1];
    end if;
  end loop;
  return result;
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000007', 'lottery_rng') on conflict (version) do nothing;
commit;

-- ========== 20261008000008_game_core.sql ==========
begin;
-- Game core: caller identity, results, deadlines, trading state, broadcasting, submission text, and a few
-- event columns the engine functions need.
--
-- Conventions for game functions (public schema, SECURITY DEFINER, search_path = ''):
--   • A team action returns jsonb: {"ok":true,…} or {"ok":false,"code":…,"message":…}. A rejected attempt is
--     written to audit_log (action "rejected") so every attempt is on record, including late submissions.
--   • Organiser/system actions raise on permission errors and on misuse; they also return jsonb.
--   • The clock is now() (the database server's clock) everywhere.

alter table public.events
  add column ipo_allocated_at timestamptz,
  add column crisis_applied_at timestamptz,
  add column market_closed_at timestamptz,
  add column settled_at timestamptz;

comment on column public.ledger_entries.share_delta is
  'Shares received (+) or delivered (−) by the party. A short sale delivers shares, so a SHORT lot''s quantity is −Σ share_delta of that lot; every other lot''s quantity is +Σ share_delta.';

alter table public.ledger_entries drop constraint ledger_entries_check;
alter table public.ledger_entries add constraint ledger_entries_shares_need_company
  check (share_delta = 0 or company_id is not null);
alter table public.ledger_entries add constraint ledger_entries_team_shares_need_lot
  check (share_delta = 0 or team_id is null or lot is not null);

-- ───────────────────────────── Results ─────────────────────────────

create or replace function app.ok(p_data jsonb default '{}'::jsonb)
returns jsonb
language sql immutable
as $$
  select jsonb_build_object('ok', true) || coalesce(p_data, '{}'::jsonb)
$$;

create or replace function app.fail(p_code text, p_message text, p_data jsonb default '{}'::jsonb)
returns jsonb
language sql immutable
as $$
  select jsonb_build_object('ok', false, 'code', p_code, 'message', p_message) || coalesce(p_data, '{}'::jsonb)
$$;

-- Records a rejected attempt and returns the failure.
create or replace function app.reject(p_event uuid, p_action text, p_code text, p_message text, p_details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
as $$
declare
  v_user uuid;
  v_role text;
  v_team uuid;
begin
  select a.user_id, a.role, a.team_id into v_user, v_role, v_team from app.audit_actor() a;
  insert into public.audit_log (event_id, actor_user_id, actor_role, actor_team_id, action, entity, entity_id, after)
  values (p_event, v_user, v_role, v_team, 'rejected', p_action, null,
          jsonb_build_object('code', p_code, 'message', p_message, 'at', clock_timestamp()) || coalesce(p_details, '{}'::jsonb));
  return app.fail(p_code, p_message);
end
$$;

-- ───────────────────────────── Who is calling ─────────────────────────────

-- The calling team (locked FOR UPDATE: a team's actions are serialised). NULL if the caller is not a team.
create or replace function app.lock_caller_team()
returns public.teams
language sql
as $$
  select t.* from public.accounts a join public.teams t on t.id = a.team_id
   where a.user_id = auth.uid()
   for no key update of t
$$;

-- System = no signed-in user and not the anon role: the service role (judge worker, seed) or the database
-- itself (pg_cron).
create or replace function app.is_system()
returns boolean
language sql stable
as $$
  select auth.uid() is null and coalesce(auth.role(), 'service_role') = 'service_role'
$$;

create or replace function app.require_organiser()
returns void
language plpgsql stable
as $$
begin
  if not (app.is_organiser() or app.is_system()) then
    raise exception 'only an organiser can do this' using errcode = '42501';
  end if;
end
$$;

create or replace function app.require_fairness()
returns void
language plpgsql stable
as $$
begin
  if not (app.is_fairness() or app.is_system()) then
    raise exception 'only the fairness officer can do this' using errcode = '42501';
  end if;
end
$$;

create or replace function app.squad_of_team(p_team uuid)
returns public.squads
language sql stable
as $$
  select s.* from public.squads s where p_team in (s.product_team_id, s.consulting_team_id, s.finance_team_id)
$$;

-- ───────────────────────────── Time ─────────────────────────────

create or replace function app.deadline(p_event uuid, p_code public.deadline_code)
returns timestamptz
language sql stable
as $$
  select at from public.deadlines where event_id = p_event and code = p_code
$$;

-- Passed, by the server clock. While the event is paused, deadlines after the pause began are frozen.
create or replace function app.deadline_passed(p_event uuid, p_code public.deadline_code)
returns boolean
language sql stable
as $$
  select case
    when d.at is null then false
    when e.paused and d.at > e.paused_at then false
    else now() > d.at
  end
  from public.events e left join public.deadlines d on d.event_id = e.id and d.code = p_code
  where e.id = p_event
$$;

create or replace function app.event_label(p_squad_number int, p_role text)
returns text
language sql immutable
as $$
  select 'Squad ' || lpad(p_squad_number::text, 2, '0') || ' · ' || p_role
$$;

-- The round currently accepting orders (status OPEN and before its close), if any.
create or replace function app.open_round(p_event uuid)
returns public.rounds
language sql stable
as $$
  select r.* from public.rounds r join public.events e on e.id = r.event_id
   where r.event_id = p_event and r.status = 'OPEN' and now() < r.closes_at and r.phase = e.current_phase
   order by r.number limit 1
$$;

-- OPEN, PAUSED or HALTED, exactly as the display badge shows it.
create or replace function app.trading_state(p_event uuid)
returns text
language sql stable
as $$
  select case
    when e.paused or e.current_phase = 'BREAK' then 'PAUSED'
    when (app.open_round(p_event)).id is not null then 'OPEN'
    else 'HALTED'
  end
  from public.events e where e.id = p_event
$$;

-- ───────────────────────────── Realtime ─────────────────────────────

-- Public broadcast on topic event:<id>. Sent through realtime.send inside the transaction, so it goes out on
-- commit only. Clients refetch their own private rows through RLS when they receive it.
-- Sent on a private channel: only signed-in accounts of the event (and staff and the display) may receive, and no
-- client may send (see the realtime.messages policy in 20261008000014). Clients treat a message as a signal to
-- re-fetch through RLS.
create or replace function app.broadcast(p_event uuid, p_kind text, p_payload jsonb default '{}'::jsonb)
returns void
language plpgsql
as $$
begin
  perform realtime.send(
    coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('kind', p_kind, 'event_id', p_event, 'at', now()),
    p_kind,
    'event:' || p_event::text,
    true);
end
$$;

-- ───────────────────────────── Submissions text (engine submissions.ts) ─────────────────────────────

create or replace function app.template_fields(p_type public.submission_type)
returns table (ord int, key text, label text)
language sql immutable
as $$
  select t.ord, t.key, t.label from (values
    ('PITCH'::public.submission_type, 1, 'problem', 'The problem'),
    ('PITCH', 2, 'solution', 'The solution'),
    ('PITCH', 3, 'customers', 'Customers'),
    ('PITCH', 4, 'business_model', 'How we make money'),
    ('PITCH', 5, 'advantage', 'Our advantage'),
    ('PITCH', 6, 'use_of_seed', 'Use of seed money'),
    ('PLAN', 1, 'crisis', 'The crisis'),
    ('PLAN', 2, 'new_plan', 'The new plan'),
    ('PLAN', 3, 'money', 'The money'),
    ('PLAN', 4, 'deal', 'The rescue deal'),
    ('PLAN', 5, 'time_to_recovery', 'Time to recovery'),
    ('PLAN', 6, 'risks', 'Risks'),
    ('PLAN', 7, 'next_steps', 'Next three steps'),
    ('FLASH', 1, 'answer', 'Our answer')
  ) t(type, ord, key, label)
  where t.type = p_type
$$;

-- Same definition as the engine (submissions.ts wordCount): invisible format characters count as spaces; a word is
-- a token between ASCII whitespace with at least one character that is not punctuation.
create or replace function app.word_count(p_text text)
returns integer
language sql immutable strict
as $$
  select count(*)::int
    from regexp_split_to_table(
           btrim(regexp_replace(p_text, E'[\u00AD\u200B-\u200F\u2028-\u202E\u2060-\u2064\uFEFF]', ' ', 'g'), E' \t\n\r\f\x0B'),
           E'[ \t\n\r\f\x0B]+') w
   where w <> '' and w ~ E'[^ \t\n\r\f\x0B!-/:-@[-`{-~\u00A0-\u00BF\u00D7\u00F7\u2010-\u2027]'
$$;

create or replace function app.content_field(p_content jsonb, p_key text)
returns text
language sql immutable
as $$
  select case when jsonb_typeof(p_content -> p_key) = 'string' then btrim(p_content ->> p_key, E' \t\n\r\f\x0B') else '' end
$$;

create or replace function app.submission_words(p_type public.submission_type, p_content jsonb)
returns integer
language sql immutable
as $$
  select coalesce(sum(app.word_count(app.content_field(p_content, f.key))), 0)::int from app.template_fields(p_type) f
$$;

create or replace function app.submission_text(p_type public.submission_type, p_content jsonb)
returns text
language sql immutable
as $$
  select concat_ws(E'\n\n',
    case when p_type = 'PITCH' then
      app.content_field(p_content, 'company_name') || ' (' || upper(app.content_field(p_content, 'ticker')) || ')' end,
    (select string_agg(f.label || E':\n' || app.content_field(p_content, f.key), E'\n\n' order by f.ord)
       from app.template_fields(p_type) f where app.content_field(p_content, f.key) <> ''))
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000008', 'game_core') on conflict (version) do nothing;
commit;

-- ========== 20261008000009_trading.sql ==========
begin;
-- Trading: order entry (validated by app.check_order, the port of the engine's validateOrder), the IPO book
-- and allocation, and round clearing (the port of the engine's clearRound), each in one transaction.

-- ───────────────────────────── Fund context for validation ─────────────────────────────

-- The fund's company in its own squad (insider rule), or NULL.
create or replace function app.squad_company_of(p_team uuid)
returns uuid
language sql stable
as $$
  select c.id from public.squads s join public.companies c on c.squad_id = s.id
   where p_team in (s.product_team_id, s.consulting_team_id, s.finance_team_id)
$$;

-- The engine's OrderContext as JSON (fund view, prices, trading state) for a team in its event.
create or replace function app.order_context(p_team public.teams, p_replacing uuid default null)
returns jsonb
language sql stable
as $$
  select jsonb_build_object(
    'trading', app.trading_state(p_team.event_id),
    'prices', coalesce((select jsonb_object_agg(c.id::text, c.market_price) from public.companies c
                         where c.event_id = p_team.event_id and c.market_price is not null), '{}'::jsonb),
    'fund', jsonb_build_object(
      'track', p_team.track,
      'cash', p_team.cash_cents,
      'collateral', p_team.collateral_cents,
      'squadCompanyId', app.squad_company_of(p_team.id)::text,
      'positions', coalesce((
        select jsonb_object_agg(p.company_id::text, jsonb_build_object('exchangeQty', p.ex, 'shortQty', p.sh))
          from (select h.company_id,
                       coalesce(sum(h.qty) filter (where h.lot = 'EXCHANGE'), 0) as ex,
                       coalesce(sum(h.qty) filter (where h.lot = 'SHORT'), 0) as sh
                  from public.holdings h
                 where h.team_id = p_team.id and h.lot in ('EXCHANGE', 'SHORT')
                 group by h.company_id) p), '{}'::jsonb),
      'pending', coalesce((
        select jsonb_agg(jsonb_build_object('id', o.id::text, 'companyId', o.company_id::text, 'type', o.type,
                                            'qty', o.qty, 'reserve', o.reserve_cents) order by o.created_at)
          from public.orders o join public.rounds r on r.id = o.round_id
         where o.team_id = p_team.id and o.status = 'PENDING' and r.status = 'OPEN'), '[]'::jsonb)))
  || case when p_replacing is null then '{}'::jsonb else jsonb_build_object('replacingOrderId', p_replacing::text) end
$$;

-- Sliding-window rate limit per team and bucket. Returns true when the call is allowed (and counts it).
create or replace function app.rate_limit(p_team uuid, p_bucket text, p_max int, p_window interval)
returns boolean
language plpgsql
as $$
declare
  v public.rate_limits;
begin
  insert into public.rate_limits (team_id, bucket, window_start, count) values (p_team, p_bucket, now(), 0)
  on conflict (team_id, bucket) do nothing;
  select * into v from public.rate_limits where team_id = p_team and bucket = p_bucket for no key update;
  if v.window_start + p_window <= now() then
    update public.rate_limits set window_start = now(), count = 1 where team_id = p_team and bucket = p_bucket;
    return true;
  end if;
  if v.count >= p_max then
    return false;
  end if;
  update public.rate_limits set count = count + 1 where team_id = p_team and bucket = p_bucket;
  return true;
end
$$;

-- Every other team action shares one generous bucket (60 per 10 seconds), so a script cannot flood the tables or
-- the audit log. A throttled call writes nothing.
create or replace function app.too_fast(p_team uuid)
returns boolean
language sql
as $$
  select not app.rate_limit(p_team, 'actions', 60, interval '10 seconds')
$$;

create or replace function app.too_fast_message()
returns text
language sql immutable
as $$
  select 'Too many actions in a few seconds. Wait a moment and try again.'
$$;

-- ───────────────────────────── Orders ─────────────────────────────

create or replace function public.place_order(p_company uuid, p_type public.order_type, p_qty integer, p_client_ref text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_round public.rounds;
  v_check jsonb;
  v_order public.orders;
  v_details jsonb := jsonb_build_object('company_id', p_company, 'type', p_type, 'qty', p_qty);
begin
  -- A team action locks only its own team row (after the throttle, which touches nothing else). A clearing locks
  -- every fund of the event before it reads the orders, so an order either commits before the clearing reads
  -- the book or waits for it and then finds the round closed.
  if app.my_team_id() is null then
    raise exception 'only a team can place orders' using errcode = '42501';
  end if;
  if not app.rate_limit(app.my_team_id(), 'orders', 20, interval '10 seconds') then
    return app.fail('RATE_LIMITED', 'Too many order actions. Wait a few seconds.');
  end if;
  v_team := app.lock_caller_team();
  if p_client_ref is not null then
    select * into v_order from public.orders where team_id = v_team.id and client_ref = p_client_ref;
    if v_order.id is not null then
      return app.ok(jsonb_build_object('order', to_jsonb(v_order), 'duplicate', true));
    end if;
  end if;
  v_round := app.open_round(v_team.event_id);

  v_check := app.check_order(app.order_context(v_team),
                             jsonb_build_object('companyId', p_company::text, 'type', p_type, 'qty', p_qty));
  if not (v_check ->> 'ok')::boolean then
    return app.reject(v_team.event_id, 'place_order', v_check ->> 'code', app.order_message(v_check ->> 'code'), v_details);
  end if;
  if v_round.id is null or v_round.status <> 'OPEN' or now() >= v_round.closes_at then
    return app.reject(v_team.event_id, 'place_order', 'TRADING_HALTED', app.order_message('TRADING_HALTED'), v_details);
  end if;

  insert into public.orders (event_id, round_id, team_id, company_id, type, qty, entry_price, reserve_cents, client_ref)
  values (v_team.event_id, v_round.id, v_team.id, p_company, p_type, p_qty,
          (v_check ->> 'entryPrice')::int, (v_check ->> 'reserve')::bigint, p_client_ref)
  returning * into v_order;
  return app.ok(jsonb_build_object('order', to_jsonb(v_order)));
end
$$;

create or replace function public.edit_order(p_order uuid, p_qty integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_order public.orders;
  v_round public.rounds;
  v_check jsonb;
  v_details jsonb := jsonb_build_object('order_id', p_order, 'qty', p_qty);
begin
  if app.my_team_id() is null then
    raise exception 'only a team can edit orders' using errcode = '42501';
  end if;
  if not app.rate_limit(app.my_team_id(), 'orders', 20, interval '10 seconds') then
    return app.fail('RATE_LIMITED', 'Too many order actions. Wait a few seconds.');
  end if;
  v_team := app.lock_caller_team();
  select * into v_order from public.orders where id = p_order and team_id = v_team.id for no key update;
  if v_order.id is null or v_order.status <> 'PENDING' then
    return app.reject(v_team.event_id, 'edit_order', 'NOT_EDITABLE', 'That order can no longer be changed.', v_details);
  end if;
  select * into v_round from public.rounds where id = v_order.round_id;
  if v_round.status <> 'OPEN' or now() >= v_round.closes_at then
    return app.reject(v_team.event_id, 'edit_order', 'TRADING_HALTED', app.order_message('TRADING_HALTED'), v_details);
  end if;
  v_check := app.check_order(app.order_context(v_team, v_order.id),
                             jsonb_build_object('companyId', v_order.company_id::text, 'type', v_order.type, 'qty', p_qty));
  if not (v_check ->> 'ok')::boolean then
    return app.reject(v_team.event_id, 'edit_order', v_check ->> 'code', app.order_message(v_check ->> 'code'), v_details);
  end if;
  update public.orders
     set qty = p_qty, reserve_cents = (v_check ->> 'reserve')::bigint, entry_price = (v_check ->> 'entryPrice')::int,
         updated_at = now()
   where id = v_order.id
  returning * into v_order;
  return app.ok(jsonb_build_object('order', to_jsonb(v_order)));
end
$$;

create or replace function public.cancel_order(p_order uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_order public.orders;
  v_round public.rounds;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can cancel orders' using errcode = '42501';
  end if;
  if not app.rate_limit(app.my_team_id(), 'orders', 20, interval '10 seconds') then
    return app.fail('RATE_LIMITED', 'Too many order actions. Wait a few seconds.');
  end if;
  v_team := app.lock_caller_team();
  select * into v_order from public.orders where id = p_order and team_id = v_team.id for no key update;
  if v_order.id is null or v_order.status <> 'PENDING' then
    return app.reject(v_team.event_id, 'cancel_order', 'NOT_EDITABLE', 'That order can no longer be changed.',
                      jsonb_build_object('order_id', p_order));
  end if;
  select * into v_round from public.rounds where id = v_order.round_id;
  if v_round.status <> 'OPEN' or now() >= v_round.closes_at then
    return app.reject(v_team.event_id, 'cancel_order', 'TRADING_HALTED', app.order_message('TRADING_HALTED'),
                      jsonb_build_object('order_id', p_order));
  end if;
  update public.orders set status = 'CANCELLED', cancelled_at = now(), updated_at = now() where id = v_order.id
  returning * into v_order;
  return app.ok(jsonb_build_object('order', to_jsonb(v_order)));
end
$$;

create or replace function app.order_message(p_code text)
returns text
language sql immutable
as $$
  select case p_code
    when 'NOT_A_FUND' then 'Only Finance teams can trade.'
    when 'TRADING_PAUSED' then 'Trading is paused.'
    when 'TRADING_HALTED' then 'Trading is closed right now.'
    when 'BAD_QUANTITY' then 'Enter a whole number of shares (1 to 100,000).'
    when 'INSIDER' then 'A fund cannot trade its own squad''s company.'
    when 'NOT_LISTED' then 'That company is not trading.'
    when 'COLLATERAL_DEFICIT' then 'Your collateral is short: buys and new shorts are blocked until cash covers it.'
    when 'LONG_LIMIT' then 'That would take you over 4,000 shares of this company (including pending buys).'
    when 'NOT_ENOUGH_SHARES' then 'You can only sell shares you own (minus pending sells).'
    when 'SHORT_LIMIT' then 'That would take you over 2,000 shares short in this company (including pending shorts).'
    when 'SHORT_EXPOSURE' then 'That would take your total short exposure over $250,000.'
    when 'INSUFFICIENT_CASH' then 'Not enough available cash for this order.'
    when 'NOT_ENOUGH_SHORT' then 'You can only cover shares you are short (minus pending covers).'
    else p_code
  end
$$;

-- ───────────────────────────── IPO ─────────────────────────────

-- validateIpoBids: {"ok":true,"totalCost":…} or {"ok":false,"code":…,"companyId":…}. Book: [{"companyId","qty"}],
-- a later entry for the same company replaces an earlier one.
create or replace function app.check_ipo_book(p_cash bigint, p_squad_company text, p_book jsonb, p_prices jsonb)
returns jsonb
language plpgsql immutable
as $$
declare
  v_total numeric := 0;
  v_qty numeric;
  b record;
begin
  -- One entry per company, in the order each company first appears, carrying its last quantity (as the engine's Map).
  for b in
    select x.company, x.qty from (
      select e.x ->> 'companyId' as company, e.x -> 'qty' as qty,
             min(e.i) over (partition by e.x ->> 'companyId') as first_pos,
             row_number() over (partition by e.x ->> 'companyId' order by e.i desc) as rn
        from jsonb_array_elements(p_book) with ordinality as e(x, i)) x
     where x.rn = 1
     order by x.first_pos
  loop
    if jsonb_typeof(b.qty) is distinct from 'number' then
      return jsonb_build_object('ok', false, 'code', 'BAD_QUANTITY', 'companyId', b.company);
    end if;
    v_qty := (b.qty #>> '{}')::numeric;
    if v_qty <> trunc(v_qty) or v_qty < 0 or v_qty > 4000 then
      return jsonb_build_object('ok', false, 'code', 'BAD_QUANTITY', 'companyId', b.company);
    end if;
    continue when v_qty = 0;
    if b.company = p_squad_company then
      return jsonb_build_object('ok', false, 'code', 'INSIDER', 'companyId', b.company);
    end if;
    if p_prices ->> b.company is null then
      return jsonb_build_object('ok', false, 'code', 'NOT_LISTED', 'companyId', b.company);
    end if;
    v_total := v_total + v_qty * (p_prices ->> b.company)::numeric;
  end loop;
  if v_total > p_cash then
    return jsonb_build_object('ok', false, 'code', 'INSUFFICIENT_CASH');
  end if;
  return jsonb_build_object('ok', true, 'totalCost', v_total::bigint);
end
$$;

create or replace function public.place_ipo_bid(p_company uuid, p_qty integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_book jsonb;
  v_prices jsonb;
  v_check jsonb;
  v_details jsonb := jsonb_build_object('company_id', p_company, 'qty', p_qty);
begin
  -- Only the caller's team row is locked; the allocation locks every fund before it reads the bids, so a bid
  -- either commits first or then finds the IPO allocated.
  if app.my_team_id() is null then
    raise exception 'only a team can bid' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select * into v_event from public.events where id = v_team.event_id;
  if v_team.track <> 'FINANCE' then
    return app.reject(v_team.event_id, 'place_ipo_bid', 'NOT_A_FUND', 'Only Finance teams can bid at the IPO.', v_details);
  end if;
  if v_event.current_phase <> 'IPO' or v_event.paused or v_event.ipo_allocated_at is not null
     or app.deadline_passed(v_event.id, 'IPO_BIDS') then
    return app.reject(v_team.event_id, 'place_ipo_bid', 'IPO_CLOSED', 'IPO bids are not open.', v_details);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('companyId', b.company_id::text, 'qty', b.qty_requested)), '[]'::jsonb)
    into v_book from public.ipo_bids b where b.team_id = v_team.id;
  v_book := v_book || jsonb_build_array(jsonb_build_object('companyId', p_company::text, 'qty', p_qty));
  select coalesce(jsonb_object_agg(c.id::text, c.ipo_price), '{}'::jsonb) into v_prices
    from public.companies c where c.event_id = v_team.event_id and c.ipo_price is not null;
  v_check := app.check_ipo_book(v_team.cash_cents, app.squad_company_of(v_team.id)::text, v_book, v_prices);
  if not (v_check ->> 'ok')::boolean then
    return app.reject(v_team.event_id, 'place_ipo_bid', v_check ->> 'code',
      case v_check ->> 'code'
        when 'BAD_QUANTITY' then 'Request 0 to 4,000 shares per company.'
        when 'INSIDER' then 'A fund cannot bid for its own squad''s company.'
        when 'NOT_LISTED' then 'That company has no IPO price.'
        else 'Your total requests cost more than your cash at IPO prices.' end,
      v_details);
  end if;
  insert into public.ipo_bids (event_id, team_id, company_id, qty_requested, price)
  values (v_team.event_id, v_team.id, p_company, p_qty, (v_prices ->> p_company::text)::int)
  on conflict (team_id, company_id) do update set qty_requested = excluded.qty_requested, updated_at = now();
  return app.ok(jsonb_build_object('company_id', p_company, 'qty', p_qty, 'total_cost', (v_check ->> 'totalCost')::bigint));
end
$$;

-- Allocates every company's IPO (pro rata, rounded down to 10 shares when oversubscribed). Idempotent.
create or replace function app.allocate_ipo(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_total_cash bigint;
begin
  perform 1 from public.events where id = p_event and ipo_allocated_at is null for no key update;
  if not found then
    return;
  end if;
  -- Every fund, in id order, before reading the bids: a bid in flight commits first.
  perform 1 from public.teams where event_id = p_event and track = 'FINANCE' order by id for no key update;

  with totals as (
    select company_id, sum(qty_requested) as total from public.ipo_bids where event_id = p_event group by company_id
  )
  update public.ipo_bids b
     set qty_allocated = app.ipo_allocation(b.qty_requested, 35000, t.total), updated_at = now()
    from totals t
   where b.company_id = t.company_id and b.event_id = p_event;

  insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents)
  select p_event, b.team_id, b.company_id, 'EXCHANGE', 0, 0
    from public.ipo_bids b where b.event_id = p_event and b.qty_allocated > 0
  on conflict (team_id, company_id, lot) do nothing;

  update public.holdings h
     set qty = h.qty + b.qty_allocated, cost_cents = h.cost_cents + b.qty_allocated::bigint * b.price, updated_at = now()
    from public.ipo_bids b
   where b.event_id = p_event and b.qty_allocated > 0
     and h.team_id = b.team_id and h.company_id = b.company_id and h.lot = 'EXCHANGE';

  update public.teams t set cash_cents = t.cash_cents - x.cost
    from (select team_id, sum(qty_allocated::bigint * price) as cost from public.ipo_bids
           where event_id = p_event and qty_allocated > 0 group by team_id) x
   where t.id = x.team_id;

  update public.companies c set exchange_inventory = c.exchange_inventory - x.alloc
    from (select company_id, sum(qty_allocated) as alloc from public.ipo_bids
           where event_id = p_event and qty_allocated > 0 group by company_id) x
   where c.id = x.company_id;

  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, price_cents, ref_table, ref_id, memo)
  select p_event, v_txn, 'IPO_ALLOCATION', b.team_id, b.company_id, 'EXCHANGE', -(b.qty_allocated::bigint * b.price),
         b.qty_allocated, b.price, 'ipo_bids', b.id, 'IPO allocation'
    from public.ipo_bids b where b.event_id = p_event and b.qty_allocated > 0;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, share_delta, price_cents, memo)
  select p_event, v_txn, 'IPO_ALLOCATION', null, b.company_id, sum(b.qty_allocated::bigint * b.price), -sum(b.qty_allocated),
         min(b.price), 'IPO allocation (exchange)'
    from public.ipo_bids b where b.event_id = p_event and b.qty_allocated > 0 group by b.company_id;

  select coalesce(sum(qty_allocated::bigint * price), 0) into v_total_cash
    from public.ipo_bids where event_id = p_event and qty_allocated > 0;
  update public.events set exchange_cash_cents = exchange_cash_cents + v_total_cash, ipo_allocated_at = now() where id = p_event;

  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, ticker, cash_cents, shares, price_cents, details)
  select p_event, v_txn, 'IPO', 'IPO allocation', c.id, c.ticker, sum(b.qty_allocated::bigint * b.price), sum(b.qty_allocated),
         c.ipo_price, jsonb_build_object('requested', sum(b.qty_requested), 'available', 35000, 'bidders', count(*))
    from public.ipo_bids b join public.companies c on c.id = b.company_id
   where b.event_id = p_event and b.qty_requested > 0
   group by c.id, c.ticker, c.ipo_price;

  perform app.broadcast(p_event, 'ipo_allocated');
end
$$;

-- ───────────────────────────── Clearing ─────────────────────────────

-- Clears one round, all companies at once, in one transaction; idempotent (a cleared round is left as is).
-- Without p_force the round must have reached its closing time. Rounds clear in order.
create or replace function app.clear_round(p_round uuid, p_force boolean default false)
returns jsonb
language plpgsql
as $$
declare
  v_round public.rounds;
  v_prev public.rounds;
  v_txn uuid := gen_random_uuid();
  v_exchange_cash bigint;
  v_started timestamptz := clock_timestamp();
begin
  select * into v_round from public.rounds where id = p_round for no key update;
  if v_round.id is null then
    raise exception 'no such round';
  end if;
  if v_round.status = 'CLEARED' then
    return app.ok(jsonb_build_object('already', true, 'round', v_round.number));
  end if;
  if not p_force and now() < v_round.closes_at then
    raise exception 'round % has not reached its closing time', v_round.number;
  end if;
  if v_round.number > 1 then
    select * into v_prev from public.rounds where event_id = v_round.event_id and number = v_round.number - 1;
    if v_prev.status <> 'CLEARED' then
      raise exception 'round % must be cleared before round %', v_prev.number, v_round.number;
    end if;
  end if;

  -- Every fund, in id order, before reading the book: an order in flight commits first, and a later one finds
  -- the round closed.
  perform 1 from public.teams where event_id = v_round.event_id and track = 'FINANCE' order by id for no key update;

  perform set_config('app.price_writer', 'CLEARING', true);

  -- Prices: one row for every listed company, traded or not.
  insert into public.round_prices (event_id, company_id, round_id, kind, market_before, market_after, ai_before, ai_after,
                                   buy_qty, sell_qty, short_qty, cover_qty, net_qty, capped_net)
  select c.event_id, c.id, v_round.id, 'CLEARING', c.market_price,
         app.clearing_price(c.market_price, coalesce(a.buy, 0) + coalesce(a.cover, 0) - coalesce(a.sell, 0) - coalesce(a.short, 0)),
         c.ai_price, c.ai_price,
         coalesce(a.buy, 0), coalesce(a.sell, 0), coalesce(a.short, 0), coalesce(a.cover, 0),
         coalesce(a.buy, 0) + coalesce(a.cover, 0) - coalesce(a.sell, 0) - coalesce(a.short, 0),
         app.capped_net(coalesce(a.buy, 0) + coalesce(a.cover, 0) - coalesce(a.sell, 0) - coalesce(a.short, 0))
    from public.companies c
    left join (select o.company_id,
                      sum(o.qty) filter (where o.type = 'BUY') as buy,
                      sum(o.qty) filter (where o.type = 'SELL') as sell,
                      sum(o.qty) filter (where o.type = 'SHORT') as short,
                      sum(o.qty) filter (where o.type = 'COVER') as cover
                 from public.orders o where o.round_id = v_round.id and o.status = 'PENDING'
                group by o.company_id) a on a.company_id = c.id
   where c.event_id = v_round.event_id and c.market_price is not null;

  update public.companies c
     set market_price = rp.market_after, exchange_inventory = c.exchange_inventory - rp.net_qty
    from public.round_prices rp
   where rp.round_id = v_round.id and rp.kind = 'CLEARING' and rp.company_id = c.id;

  -- Every valid order fills at its company's new price.
  update public.orders o
     set status = 'FILLED', fill_price = c.market_price, filled_at = now(), updated_at = now()
    from public.companies c
   where o.round_id = v_round.id and o.status = 'PENDING' and c.id = o.company_id;

  -- Positions, per fund and company, in the engine's order: SELL then BUY on the exchange lot (sells leave at
  -- average cost), COVER then SHORT on the short lot (covers release proceeds pro rata).
  create temporary table if not exists _fills (team_id uuid, company_id uuid, price int, s int, b int, sh int, cv int) on commit drop;
  truncate _fills;
  insert into _fills
  select o.team_id, o.company_id, min(o.fill_price),
         coalesce(sum(o.qty) filter (where o.type = 'SELL'), 0), coalesce(sum(o.qty) filter (where o.type = 'BUY'), 0),
         coalesce(sum(o.qty) filter (where o.type = 'SHORT'), 0), coalesce(sum(o.qty) filter (where o.type = 'COVER'), 0)
    from public.orders o where o.round_id = v_round.id and o.status = 'FILLED'
   group by o.team_id, o.company_id;

  insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents)
  select v_round.event_id, f.team_id, f.company_id, l.lot, 0, 0
    from _fills f cross join (values ('EXCHANGE'::public.lot_type), ('SHORT'::public.lot_type)) l(lot)
   where (l.lot = 'EXCHANGE' and f.s + f.b > 0) or (l.lot = 'SHORT' and f.sh + f.cv > 0)
  on conflict (team_id, company_id, lot) do nothing;

  if exists (select 1 from _fills f join public.holdings h on h.team_id = f.team_id and h.company_id = f.company_id
              where (h.lot = 'EXCHANGE' and f.s > h.qty) or (h.lot = 'SHORT' and f.cv > h.qty)) then
    raise exception 'a fund sells or covers more than it holds; refusing to clear round %', v_round.number;
  end if;

  update public.holdings h
     set qty = h.qty - f.s + f.b,
         cost_cents = h.cost_cents - case when f.s > 0 then app.mul_rate(h.cost_cents, f.s, h.qty) else 0 end
                      + f.b::bigint * f.price,
         updated_at = now()
    from _fills f
   where h.team_id = f.team_id and h.company_id = f.company_id and h.lot = 'EXCHANGE' and f.s + f.b > 0;

  update public.holdings h
     set qty = h.qty - f.cv + f.sh,
         cost_cents = h.cost_cents - case when f.cv > 0 then app.mul_rate(h.cost_cents, f.cv, h.qty) else 0 end
                      + f.sh::bigint * f.price,
         updated_at = now()
    from _fills f
   where h.team_id = f.team_id and h.company_id = f.company_id and h.lot = 'SHORT' and f.sh + f.cv > 0;

  update public.teams t
     set cash_cents = t.cash_cents + x.delta
    from (select team_id, sum((s - b + sh - cv)::bigint * price) as delta from _fills group by team_id) x
   where t.id = x.team_id;

  -- Ledger: one row per filled order for the fund, one row per company for the exchange. share_delta is shares
  -- received (+) or delivered (−): a short sale delivers shares, so a SHORT lot's quantity is −Σ its share_delta.
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta,
                                     price_cents, round_id, ref_table, ref_id, memo)
  select o.event_id, v_txn, 'TRADE', o.team_id, o.company_id,
         case when o.type in ('BUY', 'SELL') then 'EXCHANGE' else 'SHORT' end::public.lot_type,
         case when o.type in ('SELL', 'SHORT') then 1 else -1 end * o.qty::bigint * o.fill_price,
         case when o.type in ('BUY', 'COVER') then o.qty else -o.qty end,
         o.fill_price, o.round_id, 'orders', o.id, o.type::text || ' round ' || v_round.number
    from public.orders o where o.round_id = v_round.id and o.status = 'FILLED';
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, share_delta, price_cents, round_id, memo)
  select rp.event_id, v_txn, 'TRADE', null, rp.company_id, rp.net_qty::bigint * rp.market_after, -rp.net_qty,
         rp.market_after, v_round.id, 'Exchange, round ' || v_round.number
    from public.round_prices rp
   where rp.round_id = v_round.id and rp.kind = 'CLEARING' and (rp.buy_qty + rp.sell_qty + rp.short_qty + rp.cover_qty) > 0;

  select coalesce(sum(net_qty::bigint * market_after), 0) into v_exchange_cash
    from public.round_prices where round_id = v_round.id and kind = 'CLEARING';
  update public.events set exchange_cash_cents = exchange_cash_cents + v_exchange_cash where id = v_round.event_id;

  -- Collateral: 150% of every open short at the new prices.
  perform app.recalculate_collateral(v_round.event_id);

  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, ticker, shares, price_cents, round_number, details)
  select rp.event_id, v_txn, 'ROUND', 'Round ' || v_round.number, rp.company_id, c.ticker, rp.net_qty, rp.market_after,
         v_round.number,
         jsonb_build_object('buy', rp.buy_qty, 'sell', rp.sell_qty, 'short', rp.short_qty, 'cover', rp.cover_qty,
                            'net', rp.net_qty, 'before', rp.market_before)
    from public.round_prices rp join public.companies c on c.id = rp.company_id
   where rp.round_id = v_round.id and rp.kind = 'CLEARING' and (rp.buy_qty + rp.sell_qty + rp.short_qty + rp.cover_qty) > 0;

  update public.rounds set status = 'CLEARED', closed_at = coalesce(closed_at, now()), cleared_at = now()
   where id = v_round.id;

  if v_round.number = 4 then
    perform app.judge_calls(v_round.event_id, 1);
  end if;

  perform app.broadcast(v_round.event_id, 'round_cleared', jsonb_build_object(
    'round', v_round.number,
    'prices', (select jsonb_object_agg(company_id::text, jsonb_build_array(market_before, market_after))
                 from public.round_prices where round_id = v_round.id and kind = 'CLEARING')));

  return app.ok(jsonb_build_object('round', v_round.number,
                                   'orders', (select count(*) from public.orders where round_id = v_round.id and status = 'FILLED'),
                                   'ms', round(extract(epoch from clock_timestamp() - v_started) * 1000)));
end
$$;

-- Collateral of every fund of the event, or only of the given teams (a correction moves no price).
create or replace function app.recalculate_collateral(p_event uuid, p_teams uuid[] default null)
returns void
language sql
as $$
  update public.teams t
     set collateral_cents = coalesce((
           select sum(app.short_collateral(h.qty, c.market_price))
             from public.holdings h join public.companies c on c.id = h.company_id
            where h.team_id = t.id and h.lot = 'SHORT' and h.qty > 0), 0)
   where t.event_id = p_event and t.track = 'FINANCE' and (p_teams is null or t.id = any (p_teams))
$$;

revoke all on function public.place_order(uuid, public.order_type, integer, text) from public, anon;
revoke all on function public.edit_order(uuid, integer) from public, anon;
revoke all on function public.cancel_order(uuid) from public, anon;
revoke all on function public.place_ipo_bid(uuid, integer) from public, anon;
grant execute on function public.place_order(uuid, public.order_type, integer, text) to authenticated;
grant execute on function public.edit_order(uuid, integer) to authenticated;
grant execute on function public.cancel_order(uuid) to authenticated;
grant execute on function public.place_ipo_bid(uuid, integer) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000009', 'trading') on conflict (version) do nothing;
commit;

-- ========== 20261008000010_squads.sql ==========
begin;
-- Squad life: the 21:00 lottery, problem cards, drafts and submissions, the advisor's fee, the rescue deal,
-- consultant calls, the Q&A board and bulletins.

-- ───────────────────────────── Lottery ─────────────────────────────

create or replace function public.set_seed_commitment(p_event uuid, p_commitment text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  if lower(btrim(p_commitment)) !~ '^[0-9a-f]{64}$' then
    raise exception 'the commitment must be a SHA-256 hex digest (64 hex characters)';
  end if;
  -- The commitment is published the day before (the brief): once the event has started it is fixed, so the
  -- seed check on the projector proves the draw was not chosen on the night.
  update public.events set seed_commitment = lower(btrim(p_commitment))
   where id = p_event and drawn_at is null and current_phase = 'SETUP';
  if not found then
    raise exception 'the seed commitment is fixed once the event has started';
  end if;
  return app.ok();
end
$$;

-- The 21:00 draw: verifies the seed against the published commitment, forms the squads, deals the problem cards,
-- assigns coverage, pays the seed money and sets up every squad's workspace. One transaction.
create or replace function public.run_lottery(p_event uuid, p_seed text, p_dice text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_root text;
  v_draw jsonb;
  s jsonb;
  v_squad uuid;
  v_product uuid;
  v_consulting uuid;
  v_finance uuid;
  v_company uuid;
  v_txn uuid := gen_random_uuid();
  v_cover text;
  v_number int;
  v_pick timestamptz;
  v_need timestamptz;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.current_phase <> 'SQUAD_DRAW' then
    raise exception 'the lottery runs in the SQUAD_DRAW phase';
  end if;
  if v_event.drawn_at is not null then
    raise exception 'the lottery has already been drawn';
  end if;
  if v_event.seed_commitment is null then
    raise exception 'no seed commitment was published';
  end if;
  if btrim(coalesce(p_dice, '')) !~ '^[0-9]{1,6}$' then
    raise exception 'the dice roll must be a number';
  end if;
  -- A short or guessable seed could be found from its published hash, revealing the crisis draw early.
  if coalesce(p_seed, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'the seed must be 64 lower-case hex characters (32 random bytes: pnpm new-seed)';
  end if;
  if app.sha256_hex(p_seed) <> v_event.seed_commitment then
    return app.fail('COMMITMENT_MISMATCH', 'SHA-256 of that seed does not match the published commitment.');
  end if;

  v_root := app.sha256_hex(p_seed || btrim(p_dice));
  v_draw := app.lottery_draw(
    v_root,
    array(select code from public.teams where event_id = p_event and track = 'PRODUCT'),
    array(select code from public.teams where event_id = p_event and track = 'CONSULTING'),
    array(select code from public.teams where event_id = p_event and track = 'FINANCE'),
    array(select pc.number::text from public.problem_cards pc where pc.event_id = p_event order by pc.number));

  for s in select * from jsonb_array_elements(v_draw) loop
    select id into v_product from public.teams where event_id = p_event and code = s ->> 'product';
    select id into v_consulting from public.teams where event_id = p_event and code = s ->> 'consulting';
    select id into v_finance from public.teams where event_id = p_event and code = s ->> 'finance';
    v_number := (s ->> 'number')::int;
    insert into public.squads (event_id, number, product_team_id, consulting_team_id, finance_team_id, dealt_card_ids)
    values (p_event, v_number, v_product, v_consulting, v_finance,
            array(select pc.id from jsonb_array_elements_text(s -> 'cards') with ordinality as k(num, i)
                    join public.problem_cards pc on pc.event_id = p_event and pc.number = k.num::int order by k.i))
    returning id into v_squad;
    update public.companies set squad_id = v_squad, exchange_inventory = 35000 where product_team_id = v_product
    returning id into v_company;

    insert into public.fees (event_id, squad_id, company_id, consulting_team_id) values (p_event, v_squad, v_company, v_consulting);
    insert into public.deals (event_id, squad_id, company_id, finance_team_id) values (p_event, v_squad, v_company, v_finance);
    insert into public.submission_drafts (event_id, squad_id, company_id, type)
    select p_event, v_squad, v_company, t from unnest(enum_range(null::public.submission_type)) t;

    -- Shares: 60,000 retained by the company, 5,000 to the squad's fund at $10.00, 35,000 to the exchange for the IPO.
    insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents) values
      (p_event, v_product, v_company, 'RETAINED', 60000, 0),
      (p_event, v_finance, v_company, 'SQUAD', 5000, 5000000);
    update public.teams set cash_cents = cash_cents + 5000000 where id = v_product;
    update public.teams set cash_cents = cash_cents - 5000000 where id = v_finance;
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, price_cents, memo) values
      (p_event, v_txn, 'ISSUE', v_product, v_company, 'RETAINED', 0, 60000, null, 'Company shares held by the Product team'),
      (p_event, v_txn, 'ISSUE', null, v_company, null, 0, 35000, null, 'Shares offered at the IPO'),
      (p_event, v_txn, 'SEED', v_finance, v_company, 'SQUAD', -5000000, 5000, 1000, 'Seed money: 5,000 shares at $10.00'),
      (p_event, v_txn, 'SEED', v_product, v_company, null, 5000000, 0, 1000, 'Seed money received');
    insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, shares, price_cents, details)
    values (p_event, v_txn, 'SEED', app.event_label(v_number, 'Finance → company'), v_company, 5000000, 5000, 1000,
            jsonb_build_object('squad', v_number));
  end loop;

  -- Coverage and the empty call slots (3 calls per covered company).
  for s in select * from jsonb_array_elements(v_draw) loop
    select id into v_consulting from public.teams where event_id = p_event and code = s ->> 'consulting';
    for v_cover in select * from jsonb_array_elements_text(s -> 'covers') loop
      select c.id into v_company from public.companies c join public.teams t on t.id = c.product_team_id
       where t.event_id = p_event and t.code = v_cover;
      insert into public.coverage (event_id, consultant_team_id, company_id) values (p_event, v_consulting, v_company);
      insert into public.calls (event_id, consultant_team_id, company_id, call_no)
      select p_event, v_consulting, v_company, n from generate_series(1, 3) n;
    end loop;
  end loop;

  insert into public.event_secrets (event_id, seed, entered_by) values (p_event, p_seed, auth.uid())
  on conflict (event_id) do update set seed = excluded.seed, entered_at = now(), entered_by = excluded.entered_by;
  update public.events set dice = btrim(p_dice), drawn_at = now() where id = p_event;

  -- The Product team has 10 event minutes from the draw to pick its card, even when the draw runs late: the pick
  -- deadline (and the end of SQUAD_DRAW and everything after it) moves later if needed.
  v_pick := app.deadline(p_event, 'PROBLEM_PICK');
  v_need := now() + make_interval(secs => 600.0 / v_event.clock_speed);
  if v_pick is not null and v_pick < v_need then
    perform app.shift_schedule(p_event, v_pick, v_need - v_pick);
  end if;
  -- SQUAD_DRAW runs until BUILD is due (a pause while the draw was awaited moves BUILD but not the overdue
  -- SQUAD_DRAW end), so BUILD starts on time and keeps its 80 minutes.
  update public.phases sd set ends_at = b.starts_at
    from public.phases b
   where sd.event_id = p_event and sd.code = 'SQUAD_DRAW' and b.event_id = p_event and b.code = 'BUILD'
     and b.started_at is null and sd.ends_at < b.starts_at;

  perform app.broadcast(p_event, 'squad_draw', jsonb_build_object(
    'commitment', v_event.seed_commitment, 'dice', btrim(p_dice), 'verified', true,
    'squads', jsonb_array_length(v_draw)));
  return app.ok(jsonb_build_object('squads', jsonb_array_length(v_draw), 'root_sha256', app.sha256_hex(v_root)));
end
$$;

create or replace function public.pick_problem_card(p_card uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can pick a problem card' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  v_squad := app.squad_of_team(v_team.id);
  if v_team.track <> 'PRODUCT' or v_squad.id is null then
    return app.reject(v_team.event_id, 'pick_problem_card', 'NOT_ALLOWED', 'The Product team picks the squad''s problem card.');
  end if;
  if app.deadline_passed(v_team.event_id, 'PROBLEM_PICK') then
    return app.reject(v_team.event_id, 'pick_problem_card', 'DEADLINE_PASSED', 'The problem card pick has closed.');
  end if;
  if not p_card = any (v_squad.dealt_card_ids) then
    return app.reject(v_team.event_id, 'pick_problem_card', 'NOT_DEALT', 'Pick one of the three cards dealt to your squad.');
  end if;
  update public.squads set chosen_card_id = p_card, chosen_at = now(), chosen_by_default = false where id = v_squad.id;
  return app.ok(jsonb_build_object('card_id', p_card));
end
$$;

-- At the pick deadline, squads that did not pick get their first dealt card. Idempotent.
create or replace function app.default_problem_cards(p_event uuid)
returns void
language sql
as $$
  update public.squads set chosen_card_id = dealt_card_ids[1], chosen_at = now(), chosen_by_default = true
   where event_id = p_event and chosen_card_id is null and cardinality(dealt_card_ids) = 3
$$;

-- At READING, a company without a ticker gets an unused one: Z + three letters. Idempotent.
create or replace function app.default_tickers(p_event uuid)
returns void
language plpgsql
as $$
declare
  c record;
  v_ticker text;
  n int;
begin
  for c in select co.id, s.number from public.companies co join public.squads s on s.id = co.squad_id
            where co.event_id = p_event and co.ticker is null order by s.number loop
    n := c.number;
    loop
      v_ticker := 'Z' || chr(65 + (n / 676) % 26) || chr(65 + (n / 26) % 26) || chr(65 + n % 26);
      exit when not exists (select 1 from public.companies where event_id = p_event and ticker = v_ticker);
      n := n + 1;
    end loop;
    -- A pitch that committed meanwhile keeps its own ticker.
    update public.companies set ticker = v_ticker, name = coalesce(name, 'Company ' || v_ticker) where id = c.id and ticker is null;
  end loop;
end
$$;

-- ───────────────────────────── Drafts and submissions ─────────────────────────────

-- Who may write which submission, and when its window is open.
create or replace function app.submission_window(p_team public.teams, p_type public.submission_type, out allowed boolean, out open boolean, out deadline_code public.deadline_code)
language plpgsql stable
as $$
declare
  v_event public.events;
begin
  select * into v_event from public.events where id = p_team.event_id;
  allowed := case p_type when 'PITCH' then p_team.track = 'PRODUCT' else p_team.track in ('PRODUCT', 'CONSULTING') end;
  deadline_code := case p_type when 'PITCH' then 'PITCH' when 'PLAN' then 'PLAN' else 'FLASH' end;
  -- Open from its start until its deadline, and never once the phase that publishes this work has begun
  -- (an early advance also pulls the deadline in; this is the second lock).
  open := v_event.drawn_at is not null and not app.deadline_passed(v_event.id, deadline_code) and case p_type
    when 'PITCH' then v_event.current_phase between 'SQUAD_DRAW' and 'BUILD'
    when 'PLAN' then v_event.current_phase between 'CRISIS' and 'RESCUE_2'
    else exists (select 1 from public.bulletins b where b.event_id = v_event.id and b.kind = 'FLASH'
                    and b.published_at is not null and b.published_at <= now())
         and not app.score_released(v_event.id, 'FLASH')
  end;
end
$$;

create or replace function public.save_draft(p_type public.submission_type, p_content jsonb, p_expected_version integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_draft public.submission_drafts;
  w record;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can edit a draft' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  v_squad := app.squad_of_team(v_team.id);
  select * into w from app.submission_window(v_team, p_type);
  if v_squad.id is null or not w.allowed then
    return app.reject(v_team.event_id, 'save_draft', 'NOT_ALLOWED', 'Your team cannot edit this submission.');
  end if;
  if not w.open then
    return app.reject(v_team.event_id, 'save_draft', 'DEADLINE_PASSED', 'This submission is closed.',
                      jsonb_build_object('type', p_type));
  end if;
  if jsonb_typeof(p_content) <> 'object' or length(p_content::text) > 20000
     or exists (select 1 from jsonb_each(p_content) x
                 where (x.key in (select f.key from app.template_fields(p_type) f)
                        or (p_type = 'PITCH' and x.key in ('company_name', 'ticker')))
                   and jsonb_typeof(x.value) not in ('string', 'null')) then
    return app.reject(v_team.event_id, 'save_draft', 'BAD_CONTENT', 'The draft is not valid.');
  end if;
  -- Only the template's fields are kept (and the company name and ticker of a pitch).
  p_content := coalesce((select jsonb_object_agg(x.key, x.value) from jsonb_each(p_content) x
                          where x.key in (select f.key from app.template_fields(p_type) f)
                             or (p_type = 'PITCH' and x.key in ('company_name', 'ticker'))), '{}'::jsonb);
  select * into v_draft from public.submission_drafts where squad_id = v_squad.id and type = p_type for no key update;
  if v_draft.version <> p_expected_version then
    return app.fail('VERSION_CONFLICT', 'Someone else in your squad saved a newer version.',
                    jsonb_build_object('draft', to_jsonb(v_draft)));
  end if;
  update public.submission_drafts
     set content = p_content, version = version + 1, updated_at = now(), updated_by_team = v_team.id
   where id = v_draft.id
  returning * into v_draft;
  return app.ok(jsonb_build_object('draft', to_jsonb(v_draft),
                                   'words', app.submission_words(p_type, p_content)));
end
$$;

-- Submits the current draft. A submission after the deadline is refused (and logged); the last on-time
-- submission is the one judged. For a pitch, the company name and ticker are set from it.
create or replace function public.submit_submission(p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_draft public.submission_drafts;
  v_company public.companies;
  v_words int;
  v_limit int := case p_type when 'PITCH' then 400 when 'PLAN' then 500 else 100 end;
  v_ticker text;
  v_name text;
  v_sub public.submissions;
  w record;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can submit' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) or not app.rate_limit(app.my_team_id(), 'submit', 10, interval '1 minute') then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  v_squad := app.squad_of_team(v_team.id);
  select * into w from app.submission_window(v_team, p_type);
  if v_squad.id is null or not w.allowed then
    return app.reject(v_team.event_id, 'submit', 'NOT_ALLOWED', 'Your team cannot submit this.', jsonb_build_object('type', p_type));
  end if;
  -- The draft and the company are locked before the window is checked: an advance that publishes the work locks
  -- every company first, so a submission either commits before it or sees the window closed.
  select * into v_draft from public.submission_drafts where squad_id = v_squad.id and type = p_type for no key update;
  select * into v_company from public.companies where squad_id = v_squad.id for no key update;
  select * into w from app.submission_window(v_team, p_type);
  if not w.open then
    return app.reject(v_team.event_id, 'submit', 'DEADLINE_PASSED', 'The deadline has passed; this submission was not accepted.',
                      jsonb_build_object('type', p_type, 'at', now()));
  end if;
  -- Submitting the same text again changes nothing and stores nothing.
  select * into v_sub from public.submissions where company_id = v_company.id and type = p_type and superseded_at is null;
  if v_sub.id is not null and v_sub.content = v_draft.content then
    return app.ok(jsonb_build_object('submission', to_jsonb(v_sub), 'duplicate', true));
  end if;
  v_words := app.submission_words(p_type, v_draft.content);
  if v_words = 0 then
    return app.reject(v_team.event_id, 'submit', 'EMPTY', 'Write something before submitting.', jsonb_build_object('type', p_type));
  end if;
  if v_words > v_limit then
    return app.reject(v_team.event_id, 'submit', 'TOO_LONG', format('At most %s words (you have %s).', v_limit, v_words),
                      jsonb_build_object('type', p_type, 'words', v_words));
  end if;
  if p_type = 'PITCH' then
    v_name := app.content_field(v_draft.content, 'company_name');
    v_ticker := upper(app.content_field(v_draft.content, 'ticker'));
    if length(v_name) < 1 or length(v_name) > 60 then
      return app.reject(v_team.event_id, 'submit', 'MISSING_NAME', 'Enter the company name (up to 60 characters).');
    end if;
    if v_ticker !~ '^[A-Z]{3,4}$' then
      return app.reject(v_team.event_id, 'submit', 'BAD_TICKER', 'The ticker is 3 or 4 letters, e.g. AQS.');
    end if;
    if exists (select 1 from public.companies where event_id = v_team.event_id and ticker = v_ticker and id <> v_company.id) then
      return app.reject(v_team.event_id, 'submit', 'TICKER_TAKEN', 'Another company already uses that ticker.');
    end if;
    update public.companies set name = v_name, ticker = v_ticker where id = v_company.id;
  end if;

  update public.submissions set superseded_at = now()
   where company_id = v_company.id and type = p_type and superseded_at is null;
  insert into public.submissions (event_id, squad_id, company_id, type, content, body_text, word_count, submitted_by_team)
  values (v_team.event_id, v_squad.id, v_company.id, p_type, v_draft.content,
          app.submission_text(p_type, v_draft.content), v_words, v_team.id)
  returning * into v_sub;
  return app.ok(jsonb_build_object('submission', to_jsonb(v_sub)));
end
$$;

-- ───────────────────────────── The advisor's fee ─────────────────────────────

create or replace function app.fee_window_open(p_event uuid)
returns boolean
language sql stable
as $$
  select e.current_phase >= 'CRISIS' and e.crisis_applied_at is not null and not app.deadline_passed(e.id, 'FEE')
    from public.events e where e.id = p_event
$$;

create or replace function public.propose_fee(p_cash bigint, p_shares integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_fee public.fees;
  v_company public.companies;
  v_product public.teams;
  v_retained int;
  v_code text;
  v_details jsonb := jsonb_build_object('cash', p_cash, 'shares', p_shares);
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can propose a fee' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  select t.* into v_team from public.teams t where t.id = app.my_team_id();
  v_squad := app.squad_of_team(v_team.id);
  if v_squad.id is null or v_team.track not in ('PRODUCT', 'CONSULTING') then
    return app.reject(v_team.event_id, 'propose_fee', 'NOT_ALLOWED', 'The fee is agreed by the Product and Consulting teams.', v_details);
  end if;
  -- Lock order: the squad's fee row, then its teams in id order (PLAN §46); then check the window.
  select * into v_fee from public.fees where squad_id = v_squad.id for no key update;
  perform 1 from public.teams where id in (v_squad.product_team_id, v_squad.consulting_team_id) order by id for no key update;
  if not app.fee_window_open(v_team.event_id) then
    return app.reject(v_team.event_id, 'propose_fee', 'DEADLINE_PASSED', 'The fee can be agreed after the crisis and until 01:05.', v_details);
  end if;
  if v_fee.executed_at is not null then
    return app.reject(v_team.event_id, 'propose_fee', 'ALREADY_AGREED', 'The fee has already been agreed.', v_details);
  end if;
  select * into v_company from public.companies where id = v_fee.company_id;
  select * into v_product from public.teams where id = v_squad.product_team_id;
  select coalesce(sum(qty), 0) into v_retained from public.holdings where team_id = v_product.id and company_id = v_company.id and lot = 'RETAINED';
  v_code := app.check_fee(p_cash, p_shares, v_company.ipo_price, v_product.cash_cents, v_retained);
  if v_code is not null then
    return app.reject(v_team.event_id, 'propose_fee', v_code,
      case v_code
        when 'BAD_TERMS' then 'Cash and shares must be whole, non-negative amounts.'
        when 'TOO_MANY_SHARES' then 'At most 3,000 shares can be part of the fee.'
        when 'FEE_RANGE' then 'The fee must be worth $10,000 to $35,000 (shares at the IPO price).'
        when 'NOT_ENOUGH_CASH' then 'The company does not have that much cash.'
        else 'The company does not hold that many shares.' end,
      v_details);
  end if;
  update public.fees
     set cash_cents = p_cash, shares = p_shares, value_cents = app.fee_value(p_cash, p_shares, v_company.ipo_price),
         version = version + 1, product_confirmed_at = null, consulting_confirmed_at = null,
         updated_at = now(), updated_by_team = v_team.id
   where id = v_fee.id
  returning * into v_fee;
  return app.ok(jsonb_build_object('fee', to_jsonb(v_fee)));
end
$$;

-- Moves an agreed (or default) fee: cash and retained shares from the company to the consultant.
create or replace function app.execute_fee(p_fee uuid, p_default boolean)
returns void
language plpgsql
as $$
declare
  v_fee public.fees;
  v_squad public.squads;
  v_txn uuid := gen_random_uuid();
begin
  select * into v_fee from public.fees where id = p_fee for no key update;
  if v_fee.executed_at is not null then
    return;
  end if;
  select * into v_squad from public.squads where id = v_fee.squad_id;
  perform 1 from public.teams where id in (v_squad.product_team_id, v_squad.consulting_team_id) order by id for no key update;
  if p_default then
    update public.fees set cash_cents = 2250000, shares = 0, value_cents = 2250000, is_default = true where id = v_fee.id
    returning * into v_fee;
  end if;
  update public.teams set cash_cents = cash_cents - v_fee.cash_cents where id = v_squad.product_team_id;
  update public.teams set cash_cents = cash_cents + v_fee.cash_cents where id = v_squad.consulting_team_id;
  if v_fee.shares > 0 then
    update public.holdings set qty = qty - v_fee.shares, updated_at = now()
     where team_id = v_squad.product_team_id and company_id = v_fee.company_id and lot = 'RETAINED';
    insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents)
    values (v_fee.event_id, v_squad.consulting_team_id, v_fee.company_id, 'FEE', v_fee.shares, 0)
    on conflict (team_id, company_id, lot) do update set qty = public.holdings.qty + excluded.qty, updated_at = now();
  end if;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, ref_table, ref_id, memo) values
    (v_fee.event_id, v_txn, case when p_default then 'FEE_DEFAULT' else 'FEE' end::public.ledger_kind, v_squad.product_team_id,
     v_fee.company_id, 'RETAINED', -v_fee.cash_cents, -v_fee.shares, 'fees', v_fee.id, 'Advisor fee paid'),
    (v_fee.event_id, v_txn, case when p_default then 'FEE_DEFAULT' else 'FEE' end::public.ledger_kind, v_squad.consulting_team_id,
     v_fee.company_id, 'FEE', v_fee.cash_cents, v_fee.shares, 'fees', v_fee.id, 'Advisor fee received');
  update public.fees set executed_at = now() where id = v_fee.id;
  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, shares, details)
  values (v_fee.event_id, v_txn, case when p_default then 'FEE_DEFAULT' else 'FEE' end,
          app.event_label(v_squad.number, case when p_default then 'default advisor fee' else 'advisor fee' end),
          v_fee.company_id, v_fee.cash_cents, v_fee.shares, jsonb_build_object('squad', v_squad.number, 'value', v_fee.value_cents));
end
$$;

create or replace function public.confirm_fee(p_version integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_fee public.fees;
  v_product public.teams;
  v_retained int;
  v_code text;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can confirm a fee' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  select t.* into v_team from public.teams t where t.id = app.my_team_id();
  v_squad := app.squad_of_team(v_team.id);
  if v_squad.id is null or v_team.track not in ('PRODUCT', 'CONSULTING') then
    return app.reject(v_team.event_id, 'confirm_fee', 'NOT_ALLOWED', 'The fee is agreed by the Product and Consulting teams.');
  end if;
  -- Lock order: the squad's fee row, then its teams in id order (PLAN §46); then check the window.
  select * into v_fee from public.fees where squad_id = v_squad.id for no key update;
  perform 1 from public.teams where id in (v_squad.product_team_id, v_squad.consulting_team_id) order by id for no key update;
  if not app.fee_window_open(v_team.event_id) then
    return app.reject(v_team.event_id, 'confirm_fee', 'DEADLINE_PASSED', 'The fee deadline (01:05) has passed.');
  end if;
  if v_fee.executed_at is not null then
    return app.reject(v_team.event_id, 'confirm_fee', 'ALREADY_AGREED', 'The fee has already been agreed.');
  end if;
  if v_fee.version <> p_version or v_fee.value_cents = 0 then
    return app.fail('VERSION_CONFLICT', 'The fee proposal has changed; review it before confirming.', jsonb_build_object('fee', to_jsonb(v_fee)));
  end if;
  if v_team.track = 'PRODUCT' then
    update public.fees set product_confirmed_at = now() where id = v_fee.id returning * into v_fee;
  else
    update public.fees set consulting_confirmed_at = now() where id = v_fee.id returning * into v_fee;
  end if;
  if v_fee.product_confirmed_at is not null and v_fee.consulting_confirmed_at is not null then
    -- Balances may have changed since the proposal: check again before moving anything.
    select * into v_product from public.teams where id = v_squad.product_team_id;
    select coalesce(sum(qty), 0) into v_retained from public.holdings where team_id = v_product.id and company_id = v_fee.company_id and lot = 'RETAINED';
    v_code := app.check_fee(v_fee.cash_cents, v_fee.shares, (select ipo_price from public.companies where id = v_fee.company_id),
                            v_product.cash_cents, v_retained);
    if v_code is not null then
      update public.fees set product_confirmed_at = null, consulting_confirmed_at = null where id = v_fee.id;
      return app.reject(v_team.event_id, 'confirm_fee', v_code, 'The company can no longer pay this fee; propose new terms.');
    end if;
    perform app.execute_fee(v_fee.id, false);
    select * into v_fee from public.fees where id = v_fee.id;
  end if;
  return app.ok(jsonb_build_object('fee', to_jsonb(v_fee)));
end
$$;

-- At 01:05, every squad without an agreed fee pays the default $22,500 cash. Idempotent.
create or replace function app.apply_default_fees(p_event uuid)
returns integer
language plpgsql
as $$
declare
  f record;
  n int := 0;
begin
  for f in select id from public.fees where event_id = p_event and executed_at is null loop
    perform app.execute_fee(f.id, true);
    n := n + 1;
  end loop;
  return n;
end
$$;

-- ───────────────────────────── The rescue deal ─────────────────────────────

create or replace function app.deal_window_open(p_event uuid)
returns boolean
language sql stable
as $$
  select e.current_phase between 'CRISIS' and 'RESCUE_2' and e.crisis_applied_at is not null
     and not app.deadline_passed(e.id, 'DEAL')
    from public.events e where e.id = p_event
$$;

-- Consulting proposes the price; Finance sets the amount. Any edit resets all signatures.
create or replace function public.edit_deal(p_amount bigint default null, p_price integer default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_deal public.deals;
  v_post bigint;
  v_details jsonb := jsonb_build_object('amount', p_amount, 'price', p_price);
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can edit the deal' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  select t.* into v_team from public.teams t where t.id = app.my_team_id();
  v_squad := app.squad_of_team(v_team.id);
  if v_squad.id is null
     or (p_price is not null and v_team.track <> 'CONSULTING')
     or (p_amount is not null and v_team.track <> 'FINANCE')
     or (p_price is null and p_amount is null) then
    return app.reject(v_team.event_id, 'edit_deal', 'NOT_ALLOWED',
                      'The Consulting team proposes the price and the Finance team sets the amount.', v_details);
  end if;
  -- The squad's deal row first (PLAN §46); the window is checked under it, so an advance that publishes the
  -- plans (and locks every deal) is seen.
  select * into v_deal from public.deals where squad_id = v_squad.id for no key update;
  if not app.deal_window_open(v_team.event_id) then
    return app.reject(v_team.event_id, 'edit_deal', 'DEADLINE_PASSED', 'The deal can be agreed after the crisis and until 03:00.', v_details);
  end if;
  if v_deal.executed_at is not null then
    return app.reject(v_team.event_id, 'edit_deal', 'ALREADY_SIGNED', 'The deal has been signed by all three teams.', v_details);
  end if;
  select post_crisis_price into v_post from public.companies where id = v_deal.company_id;
  if p_amount is not null and (p_amount < 4000000 or p_amount > 8000000) then
    return app.reject(v_team.event_id, 'edit_deal', 'AMOUNT_RANGE', 'The rescue amount must be $40,000 to $80,000.', v_details);
  end if;
  if p_price is not null and (p_price::bigint * 2 < v_post or p_price > v_post) then
    return app.reject(v_team.event_id, 'edit_deal', 'PRICE_RANGE', 'The price must be 50%–100% of the post-crisis price.', v_details);
  end if;
  update public.deals
     set amount_cents = coalesce(p_amount, amount_cents), price_cents = coalesce(p_price, price_cents),
         version = version + 1, signed_product_at = null, signed_consulting_at = null, signed_finance_at = null,
         updated_at = now(), updated_by_team = v_team.id
   where id = v_deal.id
  returning * into v_deal;
  if v_deal.amount_cents is not null and v_deal.price_cents is not null then
    update public.deals
       set shares = app.floor_div(amount_cents, price_cents), cash_moved_cents = app.floor_div(amount_cents, price_cents) * price_cents
     where id = v_deal.id
    returning * into v_deal;
  end if;
  return app.ok(jsonb_build_object('deal', to_jsonb(v_deal)));
end
$$;

-- All three squad teams sign the same version. The third signature executes the deal at once.
create or replace function public.sign_deal(p_version integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_deal public.deals;
  v_post bigint;
  v_fund public.teams;
  v_reserved bigint;
  v_retained int;
  v_code text;
  v_txn uuid := gen_random_uuid();
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can sign the deal' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  select t.* into v_team from public.teams t where t.id = app.my_team_id();
  v_squad := app.squad_of_team(v_team.id);
  if v_squad.id is null then
    return app.reject(v_team.event_id, 'sign_deal', 'NOT_ALLOWED', 'Only the squad''s teams sign its deal.');
  end if;
  -- Lock order: the squad's deal row, then the two balances in id order (PLAN §46); the window is checked under
  -- the deal lock, so an advance that publishes the plans (and locks every deal) is seen.
  select * into v_deal from public.deals where squad_id = v_squad.id for no key update;
  perform 1 from public.teams where id in (v_squad.product_team_id, v_squad.finance_team_id) order by id for no key update;
  if not app.deal_window_open(v_team.event_id) then
    return app.reject(v_team.event_id, 'sign_deal', 'DEADLINE_PASSED', 'The deal deadline (03:00) has passed.');
  end if;
  if v_deal.executed_at is not null then
    return app.reject(v_team.event_id, 'sign_deal', 'ALREADY_SIGNED', 'The deal has already been signed by all three teams.');
  end if;
  if v_deal.version <> p_version or v_deal.amount_cents is null or v_deal.price_cents is null then
    return app.fail('VERSION_CONFLICT', 'The deal terms have changed or are incomplete; review them before signing.',
                    jsonb_build_object('deal', to_jsonb(v_deal)));
  end if;
  select post_crisis_price into v_post from public.companies where id = v_deal.company_id;
  v_code := app.check_deal_terms(v_deal.amount_cents, v_deal.price_cents, v_post);
  if v_code is not null then
    return app.reject(v_team.event_id, 'sign_deal', v_code, 'The deal terms are outside the allowed limits.');
  end if;

  update public.deals
     set signed_product_at = case when v_team.track = 'PRODUCT' then now() else signed_product_at end,
         signed_consulting_at = case when v_team.track = 'CONSULTING' then now() else signed_consulting_at end,
         signed_finance_at = case when v_team.track = 'FINANCE' then now() else signed_finance_at end
   where id = v_deal.id
  returning * into v_deal;

  if v_deal.signed_product_at is not null and v_deal.signed_consulting_at is not null and v_deal.signed_finance_at is not null then
    -- Check both balances again before moving anything.
    select * into v_fund from public.teams where id = v_squad.finance_team_id;
    select coalesce(sum(o.reserve_cents), 0) into v_reserved
      from public.orders o join public.rounds r on r.id = o.round_id
     where o.team_id = v_fund.id and o.status = 'PENDING' and r.status = 'OPEN';
    select coalesce(sum(qty), 0) into v_retained from public.holdings
     where team_id = v_squad.product_team_id and company_id = v_deal.company_id and lot = 'RETAINED';
    v_code := app.check_deal(v_deal.amount_cents, v_deal.price_cents, v_post,
                             v_fund.cash_cents - v_fund.collateral_cents - v_reserved, v_retained);
    if v_code is not null then
      update public.deals set signed_product_at = null, signed_consulting_at = null, signed_finance_at = null where id = v_deal.id;
      return app.reject(v_team.event_id, 'sign_deal', v_code,
        case v_code when 'FUND_CASH' then 'The fund does not have that much available cash; the signatures were reset.'
                    else 'The company does not hold that many shares; the signatures were reset.' end);
    end if;
    update public.teams set cash_cents = cash_cents - v_deal.cash_moved_cents where id = v_squad.finance_team_id;
    update public.teams set cash_cents = cash_cents + v_deal.cash_moved_cents where id = v_squad.product_team_id;
    update public.holdings set qty = qty - v_deal.shares, updated_at = now()
     where team_id = v_squad.product_team_id and company_id = v_deal.company_id and lot = 'RETAINED';
    update public.holdings set qty = qty + v_deal.shares, cost_cents = cost_cents + v_deal.cash_moved_cents, updated_at = now()
     where team_id = v_squad.finance_team_id and company_id = v_deal.company_id and lot = 'SQUAD';
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, price_cents, ref_table, ref_id, memo) values
      (v_deal.event_id, v_txn, 'DEAL', v_squad.finance_team_id, v_deal.company_id, 'SQUAD', -v_deal.cash_moved_cents, v_deal.shares,
       v_deal.price_cents, 'deals', v_deal.id, 'Rescue investment'),
      (v_deal.event_id, v_txn, 'DEAL', v_squad.product_team_id, v_deal.company_id, 'RETAINED', v_deal.cash_moved_cents, -v_deal.shares,
       v_deal.price_cents, 'deals', v_deal.id, 'Rescue money received');
    update public.deals set executed_at = now() where id = v_deal.id returning * into v_deal;
    insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, shares, price_cents, details)
    values (v_deal.event_id, v_txn, 'DEAL', app.event_label(v_squad.number, 'rescue deal'), v_deal.company_id,
            v_deal.cash_moved_cents, v_deal.shares, v_deal.price_cents,
            jsonb_build_object('squad', v_squad.number, 'post_crisis_price', v_post));
  end if;
  return app.ok(jsonb_build_object('deal', to_jsonb(v_deal)));
end
$$;

-- ───────────────────────────── Consultant calls ─────────────────────────────

create or replace function public.make_call(p_company uuid, p_call_no integer, p_direction public.call_dir)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_open boolean;
  v_call public.calls;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can make a call' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select * into v_call from public.calls
   where consultant_team_id = v_team.id and company_id = p_company and call_no = p_call_no for no key update;
  if v_call.id is null then
    return app.reject(v_team.event_id, 'make_call', 'NOT_ASSIGNED', 'You can only call your two assigned companies.');
  end if;
  select * into v_event from public.events where id = v_team.event_id;
  -- Each window closes at its due time, and in any case before the price it is judged at becomes known.
  v_open := case p_call_no
    when 1 then v_event.drawn_at is not null and not app.deadline_passed(v_event.id, 'CALL_1')
                and not app.score_released(v_event.id, 'PITCH')
    when 2 then app.score_released(v_event.id, 'PLAN') and not app.deadline_passed(v_event.id, 'CALL_2')
                and not app.score_released(v_event.id, 'FLASH')
    else app.score_released(v_event.id, 'FLASH') and not app.deadline_passed(v_event.id, 'CALL_3')
         and v_event.market_closed_at is null
  end;
  if not v_open or v_call.judged_price is not null then
    return app.reject(v_team.event_id, 'make_call', 'CALL_CLOSED', 'This call is not open.',
                      jsonb_build_object('call_no', p_call_no, 'company_id', p_company));
  end if;
  update public.calls set direction = p_direction, made_at = now() where id = v_call.id returning * into v_call;
  return app.ok(jsonb_build_object('call', to_jsonb(v_call)));
end
$$;

-- ───────────────────────────── Q&A and bulletins ─────────────────────────────

create or replace function public.post_question(p_company uuid, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_q public.qa_questions;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can ask a question' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'FINANCE' then
    return app.reject(v_team.event_id, 'post_question', 'NOT_ALLOWED', 'Finance teams post questions on the Q&A board.');
  end if;
  select * into v_event from public.events where id = v_team.event_id;
  if v_event.current_phase < 'READING' or v_event.current_phase >= 'CLOSE' then
    return app.reject(v_team.event_id, 'post_question', 'QA_CLOSED', 'The Q&A board is open from 22:30 until the close.');
  end if;
  if not exists (select 1 from public.companies where id = p_company and event_id = v_team.event_id and squad_id is not null) then
    return app.reject(v_team.event_id, 'post_question', 'NOT_LISTED', 'No such company.');
  end if;
  if length(btrim(coalesce(p_body, ''))) = 0 or length(p_body) > 1000 then
    return app.reject(v_team.event_id, 'post_question', 'BAD_LENGTH', 'Questions are 1 to 1,000 characters.');
  end if;
  if not app.rate_limit(v_team.id, 'qa', 10, interval '1 minute') then
    return app.fail('RATE_LIMITED', 'Too many questions in a minute.');
  end if;
  insert into public.qa_questions (event_id, company_id, asker_team_id, body)
  values (v_team.event_id, p_company, v_team.id, btrim(p_body))
  returning * into v_q;
  perform app.broadcast(v_team.event_id, 'qa', jsonb_build_object('company_id', p_company));
  return app.ok(jsonb_build_object('question_id', v_q.id));
end
$$;

create or replace function public.answer_question(p_question uuid, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_q public.qa_questions;
  v_words int;
  v_a public.qa_answers;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can answer' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select q.* into v_q from public.qa_questions q join public.companies c on c.id = q.company_id
   where q.id = p_question and c.product_team_id = v_team.id;
  if v_q.id is null then
    return app.reject(v_team.event_id, 'answer_question', 'NOT_ALLOWED', 'Only the company that was asked can answer.');
  end if;
  if (select current_phase from public.events where id = v_team.event_id) >= 'CLOSE' then
    return app.reject(v_team.event_id, 'answer_question', 'QA_CLOSED', 'The Q&A board has closed.');
  end if;
  v_words := app.word_count(coalesce(p_body, ''));
  if v_words < 1 or v_words > 100 or length(p_body) > 1500 then
    return app.reject(v_team.event_id, 'answer_question', 'BAD_LENGTH', 'Answers are 1 to 100 words.');
  end if;
  -- Every answer is broadcast to every screen, so answers are throttled like questions.
  if not app.rate_limit(v_team.id, 'qa_answer', 10, interval '1 minute') then
    return app.fail('RATE_LIMITED', 'Too many answers in a minute.');
  end if;
  insert into public.qa_answers (event_id, question_id, company_id, body, word_count)
  values (v_team.event_id, v_q.id, v_q.company_id, btrim(p_body), v_words)
  returning * into v_a;
  perform app.broadcast(v_team.event_id, 'qa', jsonb_build_object('company_id', v_q.company_id));
  return app.ok(jsonb_build_object('answer_id', v_a.id));
end
$$;

create or replace function public.publish_bulletin(p_event uuid, p_kind public.bulletin_kind, p_title text, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_b public.bulletins;
begin
  perform app.require_organiser();
  insert into public.bulletins (event_id, kind, title, body, published_at, created_by)
  values (p_event, p_kind, btrim(p_title), coalesce(p_body, ''), now(), auth.uid())
  returning * into v_b;
  perform app.broadcast(p_event, 'bulletin', jsonb_build_object('id', v_b.id, 'bulletin_kind', v_b.kind, 'title', v_b.title, 'body', v_b.body));
  return app.ok(jsonb_build_object('bulletin', to_jsonb(v_b)));
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.pick_problem_card(uuid)', 'public.save_draft(public.submission_type, jsonb, integer)',
    'public.submit_submission(public.submission_type)', 'public.propose_fee(bigint, integer)', 'public.confirm_fee(integer)',
    'public.edit_deal(bigint, integer)', 'public.sign_deal(integer)', 'public.make_call(uuid, integer, public.call_dir)',
    'public.post_question(uuid, text)', 'public.answer_question(uuid, text)',
    'public.set_seed_commitment(uuid, text)', 'public.run_lottery(uuid, text, text)',
    'public.publish_bulletin(uuid, public.bulletin_kind, text, text)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000010', 'squads') on conflict (version) do nothing;
commit;

-- ========== 20261008000011_prices_scores.sql ==========
begin;
-- Price events outside clearing: the crisis shock, score tiers and the close; sealing and releasing scores;
-- judging consultant calls.

-- ───────────────────────────── Scores ─────────────────────────────

-- The judged submission of a company: its last on-time (current) submission of that type.
create or replace function app.current_submission(p_company uuid, p_type public.submission_type)
returns public.submissions
language sql stable
as $$
  select * from public.submissions where company_id = p_company and type = p_type and superseded_at is null
$$;

-- Was the squad's deal fully signed by the 03:00 deadline?
create or replace function app.deal_signed_in_time(p_company uuid)
returns boolean
language sql stable
as $$
  select coalesce(d.executed_at <= app.deadline(d.event_id, 'DEAL'), false)
    from public.deals d where d.company_id = p_company
$$;

-- Offences: judged submissions of the squad from which a line aimed at the judge was stripped.
create or replace function app.offended(p_company uuid, p_type public.submission_type)
returns boolean
language sql stable
as $$
  select exists (select 1 from public.injection_logs l where l.submission_id = (app.current_submission(p_company, p_type)).id)
$$;

-- Scoring of a type is closed once nothing can change what is judged: the submission deadline has passed (and,
-- for a plan, the deal deadline, which decides the cap). An early phase advance pulls these deadlines in.
create or replace function app.scoring_closed(p_event uuid, p_type public.submission_type)
returns boolean
language sql stable
as $$
  select app.deadline_passed(p_event, p_type::text::public.deadline_code)
     and (p_type <> 'PLAN' or app.deadline_passed(p_event, 'DEAL'))
$$;

-- Seals a company's score from the judge's stored runs of its current submission (latest generation): 3 runs, or
-- 5 when the first 3 spread more than 10 points. Median, the plan cap when the deal was not signed by 03:00, the
-- injection penalty and the tier. The published breakdown and rationale are the first run whose total is the
-- median. Called by the judge worker (service role) only: nobody can type in a score.
create or replace function public.seal_score(p_company uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company public.companies;
  v_sub public.submissions;
  v_existing public.scores;
  v_gen smallint;
  v_runs public.judge_runs[];
  v_totals int[];
  v_median int;
  v_rep public.judge_runs;
  v_final jsonb;
  v_penalty int;
  v_run public.judge_runs;
begin
  if not app.is_system() then
    raise exception 'scores are sealed by the judge worker' using errcode = '42501';
  end if;
  select * into v_company from public.companies where id = p_company and squad_id is not null for no key update;
  if v_company.id is null then
    raise exception 'no such company';
  end if;
  if not app.scoring_closed(v_company.event_id, p_type) then
    return app.fail('NOT_READY', format('%s scores are sealed after the %s deadline.', p_type,
                                        case when p_type = 'PLAN' then 'plan and deal' else lower(p_type::text) end));
  end if;
  v_sub := app.current_submission(p_company, p_type);
  if v_sub.id is null then
    return app.fail('NO_SUBMISSION', 'This company has no on-time submission; seal_missing_scores gives it 0.');
  end if;
  select * into v_existing from public.scores where company_id = p_company and type = p_type for no key update;
  if v_existing.status = 'RELEASED' then
    return app.fail('ALREADY_RELEASED', 'This score has been released.');
  end if;

  select max(generation) into v_gen from public.judge_runs where submission_id = v_sub.id;
  select array_agg(j order by j.run_no) into v_runs
    from public.judge_runs j where j.submission_id = v_sub.id and j.generation = v_gen and j.status = 'DONE';
  v_totals := array(select r.total::int from unnest(coalesce(v_runs, '{}')) r order by r.run_no);
  if array(select r.run_no::int from unnest(coalesce(v_runs, '{}')) r order by r.run_no)
       not in (array[1, 2, 3], array[1, 2, 3, 4, 5])
     or (cardinality(v_totals) = 3 and app.needs_extra_runs(v_totals)) then
    return app.fail('RUNS_INCOMPLETE', 'The judge needs 3 runs within 10 points, or 5 runs.',
                    jsonb_build_object('runs', cardinality(v_totals)));
  end if;
  foreach v_run in array v_runs loop
    if not app.judge_run_valid(p_type, v_run.breakdown, v_run.total, v_run.rationale) then
      raise exception 'judge run % of % does not fit the rubric', v_run.run_no, v_company.ticker;
    end if;
  end loop;

  v_median := app.median_score(v_totals);
  select r.* into v_rep from unnest(v_runs) r where r.total = v_median order by r.run_no limit 1;
  v_penalty := app.injection_penalty(p_type, app.offended(p_company, 'PITCH'), app.offended(p_company, 'PLAN'), app.offended(p_company, 'FLASH'));
  v_final := app.final_score(p_type, v_median, app.deal_signed_in_time(p_company), v_penalty);
  insert into public.scores (event_id, company_id, type, submission_id, generation, status, run_totals, median, missing, late,
                             capped, penalty, final_score, tier_bp, breakdown, rationale, updated_at)
  values (v_company.event_id, p_company, p_type, v_sub.id, v_gen, 'SEALED', v_totals::smallint[], v_median, false, false,
          (v_final ->> 'capped')::boolean, v_penalty, (v_final ->> 'final')::int,
          app.tier_bp(p_type, (v_final ->> 'final')::int), v_rep.breakdown, v_rep.rationale, now())
  on conflict (company_id, type) do update
    set submission_id = excluded.submission_id, generation = excluded.generation, status = 'SEALED',
        run_totals = excluded.run_totals, median = excluded.median, missing = false, late = false, capped = excluded.capped,
        penalty = excluded.penalty, final_score = excluded.final_score, tier_bp = excluded.tier_bp,
        breakdown = excluded.breakdown, rationale = excluded.rationale, updated_at = now();
  return app.ok(jsonb_build_object('final', (v_final ->> 'final')::int, 'median', v_median, 'penalty', v_penalty,
                                   'capped', (v_final ->> 'capped')::boolean, 'runs', cardinality(v_totals)));
end
$$;

-- Every company with no on-time submission of this type scores 0 (missing or late). Idempotent.
create or replace function public.seal_missing_scores(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  n int;
begin
  perform app.require_organiser();
  if not app.scoring_closed(p_event, p_type) then
    return app.fail('NOT_READY', 'Missing scores are sealed after the submission deadline.');
  end if;
  insert into public.scores (event_id, company_id, type, status, run_totals, median, missing, late, capped, penalty, final_score, tier_bp, rationale)
  select p_event, c.id, p_type, 'SEALED', '{}', null, true, false, false, 0, 0, app.tier_bp(p_type, 0),
         'No on-time submission.'
    from public.companies c
   where c.event_id = p_event and c.squad_id is not null
     and (app.current_submission(c.id, p_type)).id is null
     and not exists (select 1 from public.scores s where s.company_id = c.id and s.type = p_type)
  on conflict (company_id, type) do nothing;
  get diagnostics n = row_count;
  return app.ok(jsonb_build_object('sealed_missing', n));
end
$$;

-- Releases every company's sealed score of one type at once and applies its tier atomically:
-- PITCH sets IPO prices; PLAN and FLASH move both the market price and the AI price.
create or replace function public.release_scores(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_unsealed int;
  v_movers jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if app.score_released(p_event, p_type) then
    return app.fail('ALREADY_RELEASED', 'These scores have already been released.');
  end if;
  select count(*) into v_unsealed from public.companies c
   where c.event_id = p_event and c.squad_id is not null
     and not exists (select 1 from public.scores s where s.company_id = c.id and s.type = p_type and s.status = 'SEALED');
  if v_unsealed > 0 then
    return app.fail('NOT_READY', format('%s companies have no sealed %s score yet.', v_unsealed, p_type));
  end if;
  -- What was sealed must still be what is judged (defence in depth: sealing waits for the deadline).
  if not app.scoring_closed(p_event, p_type) or exists (
       select 1 from public.scores s where s.event_id = p_event and s.type = p_type
          and s.submission_id is distinct from (app.current_submission(s.company_id, p_type)).id) then
    return app.fail('NOT_READY', 'A submission changed after its score was sealed; judge it again.');
  end if;
  -- The plan cap must still match the deal (a schedule shift can never reopen the deal window, but check anyway).
  if p_type = 'PLAN' and exists (
       select 1 from public.scores s where s.event_id = p_event and s.type = 'PLAN' and not s.missing
          and s.capped is distinct from not app.deal_signed_in_time(s.company_id)) then
    return app.fail('NOT_READY', 'A deal changed after its plan score was sealed; judge it again.');
  end if;
  if p_type = 'PITCH' and not app.deadline_passed(p_event, 'CALL_1') then
    return app.fail('CALL_1_OPEN', 'Pitch scores and IPO prices are released after consultant call 1 closes (23:15).');
  end if;
  if (app.open_round(p_event)).id is not null then
    return app.fail('TRADING_OPEN', 'Release scores between rounds, while trading is closed.');
  end if;
  if p_type = 'PITCH' and v_event.current_phase <> 'READING' then
    return app.fail('WRONG_PHASE', 'Pitch scores are released at the end of READING (23:15).');
  end if;
  if p_type = 'PLAN' and v_event.current_phase not in ('PLANS_PUBLISHED', 'VERDICTS') then
    return app.fail('WRONG_PHASE', 'Plan scores are released at VERDICTS (03:30).');
  end if;
  if p_type = 'FLASH' and (v_event.current_phase <> 'ROUNDS_13_21'
      or not exists (select 1 from public.rounds where event_id = p_event and number = 17 and status = 'CLEARED')) then
    return app.fail('WRONG_PHASE', 'Flash scores are released after round 17 clears (04:20).');
  end if;

  perform set_config('app.price_writer', case when p_type = 'PITCH' then 'IPO' else 'TIER' end, true);
  if p_type = 'PITCH' then
    with s as (select company_id, app.ipo_price(final_score) as price from public.scores where event_id = p_event and type = 'PITCH')
    update public.companies c set ipo_price = s.price, market_price = s.price, ai_price = s.price from s where c.id = s.company_id;
    insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after, tier_bp)
    select p_event, s.company_id, 'IPO', null, c.ipo_price, null, c.ai_price, s.tier_bp
      from public.scores s join public.companies c on c.id = s.company_id where s.event_id = p_event and s.type = 'PITCH';
  else
    insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after, tier_bp)
    select p_event, c.id, case when p_type = 'PLAN' then 'PLAN_TIER' else 'FLASH_TIER' end::public.price_kind,
           c.market_price, app.apply_tier(c.market_price, s.tier_bp), c.ai_price, app.apply_tier(c.ai_price, s.tier_bp), s.tier_bp
      from public.companies c join public.scores s on s.company_id = c.id and s.type = p_type
     where c.event_id = p_event;
    update public.companies c set market_price = rp.market_after, ai_price = rp.ai_after
      from public.round_prices rp
     where c.event_id = p_event and rp.event_id = p_event and rp.company_id = c.id
       and rp.kind = case when p_type = 'PLAN' then 'PLAN_TIER' else 'FLASH_TIER' end::public.price_kind;
    perform app.recalculate_collateral(p_event);
  end if;

  update public.scores set status = 'RELEASED', released_at = now(), released_by = auth.uid()
   where event_id = p_event and type = p_type;

  if p_type = 'FLASH' then
    perform app.judge_calls(p_event, 2);
  end if;

  select jsonb_agg(m order by abs((m ->> 'tier_bp')::int) desc, m ->> 'ticker') into v_movers from (
    select jsonb_build_object('company_id', c.id, 'ticker', c.ticker, 'score', s.final_score, 'tier_bp', s.tier_bp,
                              'price', c.market_price) as m
      from public.scores s join public.companies c on c.id = s.company_id where s.event_id = p_event and s.type = p_type) x;
  perform app.broadcast(p_event, 'verdicts', jsonb_build_object('type', p_type, 'movers', coalesce(v_movers, '[]'::jsonb)));
  return app.ok(jsonb_build_object('released', jsonb_array_length(coalesce(v_movers, '[]'::jsonb))));
end
$$;

-- ───────────────────────────── Consultant calls ─────────────────────────────

-- Call 1: IPO price → round 4 clearing price. Call 2: price after the plan tier → price after the flash tier.
-- Call 3: price after the flash tier → closing price. Missing or equal is wrong. $2,500 per correct call.
create or replace function app.judge_calls(p_event uuid, p_call_no integer)
returns void
language plpgsql
as $$
begin
  update public.calls k
     set baseline_price = x.baseline, judged_price = x.judged,
         correct = app.judge_call(k.direction, x.baseline, x.judged),
         earnings_cents = case when app.judge_call(k.direction, x.baseline, x.judged) then 250000 else 0 end
    from (
      select c.id as company_id,
             case p_call_no
               when 1 then c.ipo_price::bigint
               when 2 then (select market_after from public.round_prices where company_id = c.id and kind = 'PLAN_TIER')
               else (select market_after from public.round_prices where company_id = c.id and kind = 'FLASH_TIER') end as baseline,
             case p_call_no
               when 1 then (select rp.market_after from public.round_prices rp join public.rounds r on r.id = rp.round_id
                             where rp.company_id = c.id and rp.kind = 'CLEARING' and r.number = 4)
               when 2 then (select market_after from public.round_prices where company_id = c.id and kind = 'FLASH_TIER')
               else c.closing_price::bigint end as judged
        from public.companies c where c.event_id = p_event
    ) x
   where k.event_id = p_event and k.call_no = p_call_no and k.company_id = x.company_id;
end
$$;

-- ───────────────────────────── Crisis ─────────────────────────────

-- 00:30: every company gets its crisis card (same generator, stream "crisis"), both prices × 0.85, and the
-- result is stored as the post-crisis price. The seed is revealed now (PLAN.md Q1). Idempotent.
create or replace function app.apply_crisis(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_event public.events;
  v_seed text;
  v_root text;
  v_cards text[];
  v_n int;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.crisis_applied_at is not null then
    return;
  end if;
  select seed into v_seed from public.event_secrets where event_id = p_event;
  if v_seed is null or v_event.dice is null then
    raise exception 'the crisis draw needs the lottery seed and dice';
  end if;
  if not exists (select 1 from public.crisis_cards where event_id = p_event) then
    raise exception 'the crisis deck is empty';
  end if;
  v_root := app.sha256_hex(v_seed || v_event.dice);
  select count(*) into v_n from public.squads where event_id = p_event;
  v_cards := app.lottery_crises(v_root, v_n,
    (select jsonb_agg(jsonb_build_object('id', id::text, 'category', category, 'number', number)) from public.crisis_cards where event_id = p_event));

  perform set_config('app.price_writer', 'CRISIS', true);
  update public.companies c set crisis_card_id = v_cards[s.number]::uuid
    from public.squads s where s.id = c.squad_id and s.event_id = p_event;
  insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after)
  select p_event, c.id, 'CRISIS', c.market_price, app.crisis_shock(c.market_price), c.ai_price, app.crisis_shock(c.ai_price)
    from public.companies c where c.event_id = p_event and c.market_price is not null;
  update public.companies c set market_price = rp.market_after, ai_price = rp.ai_after, post_crisis_price = rp.market_after
    from public.round_prices rp
   where c.event_id = p_event and rp.event_id = p_event and rp.company_id = c.id and rp.kind = 'CRISIS';
  perform app.recalculate_collateral(p_event);

  update public.events set crisis_applied_at = now(), seed_revealed = v_seed where id = p_event;
  insert into public.bulletins (event_id, kind, title, body, published_at)
  values (p_event, 'CRISIS', 'Crisis: every company is hit',
          'Each company has received its crisis card. All share prices fell 15%. Trading resumes at 00:45.', now());
  perform app.broadcast(p_event, 'crisis', jsonb_build_object('seed', v_seed, 'dice', v_event.dice));
end
$$;

-- ───────────────────────────── Close ─────────────────────────────

-- 05:00: market price = average of rounds 20 and 21; closing price = (market + AI) ÷ 2; every short is covered
-- at the closing price; call 3 is judged. Idempotent.
create or replace function app.close_market(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_cover bigint;
begin
  perform 1 from public.events where id = p_event and market_closed_at is null for no key update;
  if not found then
    return;
  end if;
  if exists (select 1 from public.rounds where event_id = p_event and number in (20, 21) and status <> 'CLEARED') then
    raise exception 'rounds 20 and 21 must be cleared before the close';
  end if;
  perform set_config('app.price_writer', 'CLOSE', true);
  with px as (
    select c.id,
           app.avg_half_up((select rp.market_after from public.round_prices rp join public.rounds r on r.id = rp.round_id
                             where rp.company_id = c.id and rp.kind = 'CLEARING' and r.number = 20),
                           (select rp.market_after from public.round_prices rp join public.rounds r on r.id = rp.round_id
                             where rp.company_id = c.id and rp.kind = 'CLEARING' and r.number = 21)) as market
      from public.companies c where c.event_id = p_event and c.market_price is not null
  )
  update public.companies c set closing_market_price = px.market, closing_price = app.avg_half_up(px.market, c.ai_price)
    from px where px.id = c.id;
  insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after)
  select p_event, c.id, 'CLOSE', c.closing_market_price, c.closing_price, c.ai_price, c.ai_price
    from public.companies c where c.event_id = p_event and c.closing_price is not null;

  -- Cover every short at the closing price.
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, price_cents, memo)
  select p_event, v_txn, 'SHORT_CLOSE', h.team_id, h.company_id, 'SHORT', -(h.qty::bigint * c.closing_price), h.qty,
         c.closing_price, 'Short covered at the closing price'
    from public.holdings h join public.companies c on c.id = h.company_id
   where h.event_id = p_event and h.lot = 'SHORT' and h.qty > 0;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, share_delta, price_cents, memo)
  select p_event, v_txn, 'SHORT_CLOSE', null, h.company_id, sum(h.qty::bigint * c.closing_price), -sum(h.qty), min(c.closing_price),
         'Shorts covered at the close (exchange)'
    from public.holdings h join public.companies c on c.id = h.company_id
   where h.event_id = p_event and h.lot = 'SHORT' and h.qty > 0
   group by h.company_id;
  update public.teams t set cash_cents = t.cash_cents - x.cost
    from (select h.team_id, sum(h.qty::bigint * c.closing_price) as cost from public.holdings h
            join public.companies c on c.id = h.company_id
           where h.event_id = p_event and h.lot = 'SHORT' and h.qty > 0 group by h.team_id) x
   where t.id = x.team_id;
  update public.companies c set exchange_inventory = c.exchange_inventory - x.qty
    from (select company_id, sum(qty) as qty from public.holdings where event_id = p_event and lot = 'SHORT' and qty > 0 group by company_id) x
   where c.id = x.company_id;
  select coalesce(sum(h.qty::bigint * c.closing_price), 0) into v_cover
    from public.holdings h join public.companies c on c.id = h.company_id where h.event_id = p_event and h.lot = 'SHORT' and h.qty > 0;
  update public.holdings set qty = 0, cost_cents = 0, updated_at = now() where event_id = p_event and lot = 'SHORT' and qty > 0;
  update public.teams set collateral_cents = 0 where event_id = p_event and track = 'FINANCE';
  update public.events set exchange_cash_cents = exchange_cash_cents + v_cover, market_closed_at = now() where id = p_event;

  perform app.judge_calls(p_event, 3);
  perform app.broadcast(p_event, 'closing_bell', jsonb_build_object(
    'prices', (select jsonb_object_agg(id::text, closing_price) from public.companies where event_id = p_event and closing_price is not null)));
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.seal_missing_scores(uuid, public.submission_type)',
    'public.release_scores(uuid, public.submission_type)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
revoke all on function public.seal_score(uuid, public.submission_type) from public, anon, authenticated;
grant execute on function public.seal_score(uuid, public.submission_type) to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000011', 'prices_scores') on conflict (version) do nothing;
commit;

-- ========== 20261008000012_phases.sql ==========
begin;
-- The phase state machine: advance (with gates), pause, resume, extend, auto-advance and the tick that opens and
-- clears rounds and applies time-based defaults. Times shift so that every team loses the same amount of time.

create or replace function app.phase_after(p_phase public.phase_code)
returns public.phase_code
language sql immutable
as $$
  select x from unnest(enum_range(null::public.phase_code)) x where x > p_phase order by x limit 1
$$;

-- Has the window that this deadline closes opened yet? (A deadline whose window is still to open — the IPO bids
-- before the IPO, call 2 before the plan scores — moves with a late start even if its time has passed; one whose
-- window was open never reopens.)
create or replace function app.window_opened(p_event uuid, p_code public.deadline_code)
returns boolean
language sql stable
as $$
  select case p_code
    when 'PROBLEM_PICK' then e.drawn_at is not null
    when 'PITCH' then e.drawn_at is not null
    when 'CALL_1' then e.drawn_at is not null
    when 'IPO_BIDS' then e.current_phase >= 'IPO'
    when 'FEE' then e.crisis_applied_at is not null
    when 'DEAL_BONUS' then e.crisis_applied_at is not null
    when 'DEAL' then e.crisis_applied_at is not null
    when 'PLAN' then e.crisis_applied_at is not null
    when 'CALL_2' then app.score_released(e.id, 'PLAN')
    when 'FLASH' then exists (select 1 from public.bulletins b where b.event_id = e.id and b.kind = 'FLASH'
                                and b.published_at is not null and b.published_at <= now())
    when 'CALL_3' then app.score_released(e.id, 'FLASH')
    else false
  end
  from public.events e where e.id = p_event
$$;

-- Moves every scheduled time at or after p_from by p_delta (phases, rounds and deadlines). For a late start
-- (p_late), a deadline that has passed while its window was open stays where it is: teams could act until then.
create or replace function app.shift_schedule(p_event uuid, p_from timestamptz, p_delta interval, p_late boolean default false)
returns void
language plpgsql
as $$
begin
  if p_delta <= interval '0' then
    return;
  end if;
  -- Only what has not happened yet moves: a phase that has started keeps its start, a round that has
  -- opened keeps its opening time, and a cleared round never moves.
  update public.phases set ends_at = ends_at + p_delta where event_id = p_event and ends_at >= p_from and ended_at is null;
  update public.phases set starts_at = starts_at + p_delta where event_id = p_event and starts_at >= p_from and started_at is null;
  update public.rounds set closes_at = closes_at + p_delta where event_id = p_event and closes_at >= p_from and status in ('SCHEDULED', 'OPEN');
  update public.rounds set opens_at = opens_at + p_delta where event_id = p_event and opens_at >= p_from and status = 'SCHEDULED';
  update public.deadlines set at = at + p_delta
   where event_id = p_event and at >= p_from
     and (not p_late or at > now() or not app.window_opened(p_event, code));
end
$$;

-- Why the current phase cannot end yet (NULL when it can).
create or replace function app.gate_blocker(p_event uuid)
returns text
language sql stable
as $$
  select case e.current_phase
    when 'SETUP' then case when e.seed_commitment is null then 'Publish the seed commitment before the event starts.' end
    when 'SQUAD_DRAW' then case when e.drawn_at is null then 'The lottery has not been drawn.' end
    when 'READING' then case when not app.score_released(e.id, 'PITCH') then 'Pitch scores have not been released.' end
    when 'VERDICTS' then case when not app.score_released(e.id, 'PLAN') then 'Plan scores have not been released.' end
    when 'ROUNDS_13_21' then case when not app.score_released(e.id, 'FLASH') then 'Flash scores have not been released.' end
    when 'APPEALS' then case when exists (select 1 from public.flags f where f.event_id = e.id and f.status = 'OPEN')
                             then 'Collusion flags are still open for the fairness officer.' end
    when 'AWARDS' then 'The event has ended.'
  end
  from public.events e where e.id = p_event
$$;

-- Leaves the phase p_from (which must still be the current one, so that a tick and an organiser advancing at the
-- same moment cannot skip a phase) and enters the next one, running each transition's actions.
create or replace function app.do_advance(p_event uuid, p_from public.phase_code)
returns jsonb
language plpgsql
as $$
declare
  v_event public.events;
  v_next public.phase_code;
  v_phase public.phases;
  v_blocker text;
  r record;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.current_phase is distinct from p_from then
    return app.fail('STALE', format('The event is already in %s.', v_event.current_phase));
  end if;
  v_blocker := app.gate_blocker(p_event);
  if v_blocker is not null then
    return app.fail('GATE', v_blocker);
  end if;
  v_next := app.phase_after(v_event.current_phase);

  -- A phase that publishes work closes its windows (below). Submissions lock their company and signatures their
  -- deal before checking the window, so lock those first (before any clearing: lock order, PLAN §46): an
  -- in-flight submission or signature either commits before this advance or sees the window closed.
  if v_next in ('READING', 'PLANS_PUBLISHED') then
    perform 1 from public.companies where event_id = p_event and squad_id is not null order by id for no key update;
  end if;
  if v_next = 'PLANS_PUBLISHED' then
    perform 1 from public.deals where event_id = p_event order by id for no key update;
  end if;

  -- Leaving: a trading phase closes and clears all of its rounds (a round that never opened records unchanged prices).
  for r in select id from public.rounds where event_id = p_event and phase = v_event.current_phase and status <> 'CLEARED' order by number loop
    perform app.clear_round(r.id, true);
  end loop;
  if v_event.current_phase = 'IPO' then
    perform app.allocate_ipo(p_event);
  end if;

  -- Late start: if the next phase should already have begun, everything from its planned start moves by the delay.
  select * into v_phase from public.phases where event_id = p_event and code = v_next;
  if v_phase.starts_at < now() - interval '5 seconds' then
    perform app.shift_schedule(p_event, v_phase.starts_at, now() - v_phase.starts_at, true);
  end if;
  -- Early: a phase that publishes work closes the windows for that work, whatever the clock says.
  update public.deadlines set at = least(at, clock_timestamp())
   where event_id = p_event
     and code = any (case v_next when 'READING' then array['PITCH']::public.deadline_code[]
                                 when 'PLANS_PUBLISHED' then array['PLAN', 'DEAL']::public.deadline_code[]
                                 else '{}'::public.deadline_code[] end);
  update public.phases set ended_at = now() where event_id = p_event and code = v_event.current_phase;
  update public.phases set started_at = now() where event_id = p_event and code = v_next;
  update public.events set current_phase = v_next, phase_started_at = now() where id = p_event;

  -- Entering.
  case v_next
    when 'BUILD' then
      -- The pick may still be open after an early advance; the tick applies the defaults at its deadline.
      if app.deadline_passed(p_event, 'PROBLEM_PICK') then
        perform app.default_problem_cards(p_event);
      end if;
    when 'READING' then perform app.default_tickers(p_event);
    when 'CRISIS' then perform app.apply_crisis(p_event);
    when 'CLOSE' then perform app.close_market(p_event);
    when 'SETTLEMENT' then perform app.settle(p_event);
    else null;
  end case;

  perform app.broadcast(p_event, 'phase', jsonb_build_object('phase', v_next, 'from', v_event.current_phase));
  return app.ok(jsonb_build_object('phase', v_next));
end
$$;

-- Organiser: advance from the phase they see (so a double click cannot skip a phase).
create or replace function public.advance_phase(p_event uuid, p_from public.phase_code)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_current public.phase_code;
begin
  perform app.require_organiser();
  select current_phase into v_current from public.events where id = p_event for no key update;
  if v_current is distinct from p_from then
    return app.fail('STALE', format('The event is already in %s.', v_current));
  end if;
  if (select paused from public.events where id = p_event) then
    return app.fail('PAUSED', 'Resume the event before advancing.');
  end if;
  return app.do_advance(p_event, p_from);
end
$$;

create or replace function public.pause_event(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  update public.events set paused = true, paused_at = now() where id = p_event and not paused;
  if not found then
    return app.fail('ALREADY_PAUSED', 'The event is already paused.');
  end if;
  perform app.broadcast(p_event, 'paused');
  return app.ok();
end
$$;

-- Resume: everything that was still ahead when the pause began moves later by the length of the pause.
create or replace function public.resume_event(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_held timestamptz;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if not v_event.paused then
    return app.fail('NOT_PAUSED', 'The event is not paused.');
  end if;
  perform app.shift_schedule(p_event, v_event.paused_at, now() - v_event.paused_at);
  -- Items that were already due when the pause began but had not started (a phase waiting at a gate, a round
  -- waiting for the tick) also move, with the deadlines whose windows they open, or the pause would be counted
  -- again as lateness when they start.
  v_held := least(
    (select min(starts_at) from public.phases
      where event_id = p_event and started_at is null and code > v_event.current_phase and starts_at < v_event.paused_at),
    (select min(opens_at) from public.rounds where event_id = p_event and status = 'SCHEDULED' and opens_at < v_event.paused_at));
  if v_held is not null then
    update public.deadlines set at = at + (now() - v_event.paused_at)
     where event_id = p_event and at >= v_held and at < v_event.paused_at and not app.window_opened(p_event, code);
  end if;
  update public.phases
     set starts_at = starts_at + (now() - v_event.paused_at),
         ends_at = case when ends_at < v_event.paused_at then ends_at + (now() - v_event.paused_at) else ends_at end
   where event_id = p_event and started_at is null and code > v_event.current_phase and starts_at < v_event.paused_at;
  update public.rounds
     set opens_at = opens_at + (now() - v_event.paused_at),
         closes_at = case when closes_at < v_event.paused_at then closes_at + (now() - v_event.paused_at) else closes_at end
   where event_id = p_event and status = 'SCHEDULED' and opens_at < v_event.paused_at;
  update public.events set paused = false, paused_at = null where id = p_event;
  perform app.broadcast(p_event, 'resumed', jsonb_build_object('paused_for_seconds', extract(epoch from now() - v_event.paused_at)::int));
  return app.ok();
end
$$;

-- Extend: the current round (or phase) and everything after it move later by N minutes.
create or replace function public.extend_event(p_event uuid, p_minutes integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  perform app.require_organiser();
  if p_minutes < 1 or p_minutes > 120 then
    raise exception 'extend by 1 to 120 minutes';
  end if;
  select * into v_event from public.events where id = p_event for no key update;
  -- While paused, time stands still at the start of the pause: what was ahead then is what is extended.
  perform app.shift_schedule(p_event, case when v_event.paused then v_event.paused_at else now() end, make_interval(mins => p_minutes));
  perform app.broadcast(p_event, 'extended', jsonb_build_object('minutes', p_minutes));
  return app.ok();
end
$$;

create or replace function public.set_auto_advance(p_event uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  update public.events set auto_advance = p_on where id = p_event;
  return app.ok(jsonb_build_object('auto_advance', p_on));
end
$$;

-- Organiser: close and clear the open round now.
create or replace function public.close_round_now(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_round public.rounds;
begin
  perform app.require_organiser();
  -- Like the tick, hold the event first: a clearing never interleaves with another clearing or a correction.
  perform 1 from public.events where id = p_event for no key update;
  select * into v_round from public.rounds
   where event_id = p_event and status = 'OPEN' order by number limit 1;
  if v_round.id is null then
    return app.fail('NO_OPEN_ROUND', 'No round is open.');
  end if;
  return app.clear_round(v_round.id, true);
end
$$;

-- The heartbeat (pg_cron every 2 s; the admin console calls it too). Idempotent and safe to call any time:
-- clears rounds whose time is up, opens the next round, applies the problem-card and fee defaults at their
-- deadlines, and advances the phase on schedule when auto-advance is on.
create or replace function public.tick(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_phase public.phases;
  r public.rounds;
  v_actions text[] := '{}';
  v_late interval;
  v_res jsonb;
begin
  perform app.require_organiser();
  if not pg_try_advisory_xact_lock(hashtext('tick:' || p_event::text)) then
    return app.ok(jsonb_build_object('skipped', true));
  end if;
  -- Serialise with organiser actions (advance, pause, extend), which lock the event row. NO KEY UPDATE still lets
  -- team actions take their KEY SHARE locks on it.
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null or v_event.paused then
    return app.ok(jsonb_build_object('paused', coalesce(v_event.paused, false)));
  end if;

  -- Rounds of the current phase, in order.
  for r in select * from public.rounds where event_id = p_event and phase = v_event.current_phase order by number loop
    if r.status = 'OPEN' and now() >= r.closes_at then
      perform app.clear_round(r.id);
      v_actions := v_actions || ('cleared ' || r.number);
    elsif r.status = 'SCHEDULED' and now() >= r.opens_at then
      exit when exists (select 1 from public.rounds p where p.event_id = p_event and p.number < r.number and p.status <> 'CLEARED');
      -- Round 18 waits for the flash tier (applied after round 17 clears).
      exit when r.number = 18 and not app.score_released(p_event, 'FLASH');
      v_late := now() - r.opens_at;
      if v_late > interval '5 seconds' then
        perform app.shift_schedule(p_event, r.opens_at, v_late, true);
        select * into r from public.rounds where id = r.id;
      end if;
      update public.rounds set status = 'OPEN', opened_at = now() where id = r.id and status = 'SCHEDULED';
      exit when not found;
      perform app.broadcast(p_event, 'round_open', jsonb_build_object('round', r.number, 'closes_at', r.closes_at));
      v_actions := v_actions || ('opened ' || r.number);
      exit;
    end if;
  end loop;

  if v_event.drawn_at is not null and app.deadline_passed(p_event, 'PROBLEM_PICK') then
    perform app.default_problem_cards(p_event);
  end if;
  if v_event.crisis_applied_at is not null and app.deadline_passed(p_event, 'FEE')
     and exists (select 1 from public.fees where event_id = p_event and executed_at is null) then
    v_actions := v_actions || ('default fees ' || app.apply_default_fees(p_event));
  end if;

  if v_event.auto_advance then
    select * into v_phase from public.phases where event_id = p_event and code = v_event.current_phase;
    if now() >= v_phase.ends_at
       and not exists (select 1 from public.rounds where event_id = p_event and phase = v_event.current_phase
                          and status <> 'CLEARED' and closes_at > now()) then
      v_res := app.do_advance(p_event, v_event.current_phase);
      if (v_res ->> 'ok')::boolean then
        v_actions := v_actions || ('advanced to ' || (v_res ->> 'phase'));
      end if;
    end if;
  end if;
  return app.ok(jsonb_build_object('actions', to_jsonb(v_actions)));
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.advance_phase(uuid, public.phase_code)', 'public.pause_event(uuid)', 'public.resume_event(uuid)',
    'public.extend_event(uuid, integer)', 'public.set_auto_advance(uuid, boolean)', 'public.close_round_now(uuid)',
    'public.tick(uuid)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000012', 'phases') on conflict (version) do nothing;
commit;

-- ========== 20261008000013_settlement.sql ==========
begin;
-- Settlement (05:00–05:30): consultant bonuses, final values, rankings, awards and collusion flags; the fairness
-- officer's decisions; two-person ledger corrections.

alter table public.awards drop constraint awards_event_id_code_place_key;
create unique index awards_unique_winner on public.awards (event_id, code, coalesce(team_id, company_id));

-- ───────────────────────────── Bonuses and final values ─────────────────────────────

create or replace function app.plan_score(p_company uuid)
returns integer
language sql stable
as $$
  select coalesce((select final_score from public.scores where company_id = p_company and type = 'PLAN'), 0)
$$;

-- Pays every consultant its plan bonus, deal bonus and call earnings (from the exchange). Idempotent per event.
create or replace function app.pay_consultant_bonuses(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_total bigint;
begin
  create temporary table if not exists _bonus (team_id uuid, company_id uuid, kind public.ledger_kind, amount bigint, memo text) on commit drop;
  truncate _bonus;
  insert into _bonus
  select s.consulting_team_id, c.id, 'BONUS_PLAN'::public.ledger_kind, app.plan_bonus(app.plan_score(c.id)),
         'Plan bonus: $500 × (' || app.plan_score(c.id) || ' − 50)'
    from public.squads s join public.companies c on c.squad_id = s.id where s.event_id = p_event
  union all
  select s.consulting_team_id, c.id, 'BONUS_DEAL'::public.ledger_kind, 500000, 'Deal bonus: signed by 02:45'
    from public.squads s join public.companies c on c.squad_id = s.id join public.deals d on d.squad_id = s.id
   where s.event_id = p_event and d.executed_at is not null and d.executed_at <= app.deadline(p_event, 'DEAL_BONUS')
  union all
  select k.consultant_team_id, null, 'CALL_EARNINGS'::public.ledger_kind, sum(k.earnings_cents), 'Correct calls: ' || count(*) filter (where k.correct)
    from public.calls k where k.event_id = p_event group by k.consultant_team_id having sum(k.earnings_cents) > 0;

  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, memo)
  select p_event, v_txn, kind, team_id, company_id, amount, memo from _bonus where amount <> 0;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
  select p_event, v_txn, kind, null, -sum(amount), 'Paid by the exchange' from _bonus where amount <> 0 group by kind;
  update public.teams t set cash_cents = t.cash_cents + x.amount
    from (select team_id, sum(amount) as amount from _bonus group by team_id) x where t.id = x.team_id;
  select coalesce(sum(amount), 0) into v_total from _bonus;
  update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, details)
  select p_event, v_txn, b.kind::text, app.event_label(s.number, 'consultant ' || lower(replace(b.kind::text, '_', ' '))),
         b.company_id, b.amount, jsonb_build_object('squad', s.number)
    from _bonus b join public.squads s on s.consulting_team_id = b.team_id where b.amount <> 0;
end
$$;

-- Final value of every team (after shorts were covered at the close and bonuses were paid).
create or replace function app.compute_results(p_event uuid)
returns void
language plpgsql
as $$
begin
  delete from public.results where event_id = p_event;

  -- Product: retained shares × closing price + cash. Tie-break: higher plan score.
  insert into public.results (event_id, team_id, track, final_value_cents, start_value_cents, return_bp, tiebreak, eligible, details)
  select p_event, t.id, 'PRODUCT', coalesce(h.qty, 0)::bigint * c.closing_price + t.cash_cents,
         60000::bigint * c.ipo_price + 5000000,
         app.return_bp(coalesce(h.qty, 0)::bigint * c.closing_price + t.cash_cents, 60000::bigint * c.ipo_price + 5000000),
         jsonb_build_object('plan_score', app.plan_score(c.id)), not t.disqualified,
         jsonb_build_object('retained', coalesce(h.qty, 0), 'cash', t.cash_cents, 'closing_price', c.closing_price, 'company_id', c.id)
    from public.teams t join public.companies c on c.product_team_id = t.id
    left join public.holdings h on h.team_id = t.id and h.company_id = c.id and h.lot = 'RETAINED'
   where t.event_id = p_event and t.track = 'PRODUCT';

  -- Consulting: cash (fee cash and bonuses) + fee shares × closing price. Tie-break: its squad company's plan score.
  insert into public.results (event_id, team_id, track, final_value_cents, start_value_cents, return_bp, tiebreak, eligible, details)
  select p_event, t.id, 'CONSULTING', t.cash_cents + coalesce(h.qty, 0)::bigint * coalesce(c.closing_price, 0), 0, null,
         jsonb_build_object('plan_score', app.plan_score(c.id)), not t.disqualified,
         jsonb_build_object('cash', t.cash_cents, 'fee_shares', coalesce(h.qty, 0), 'closing_price', c.closing_price, 'company_id', c.id)
    from public.teams t join public.squads s on s.consulting_team_id = t.id join public.companies c on c.squad_id = s.id
    left join public.holdings h on h.team_id = t.id and h.company_id = c.id and h.lot = 'FEE'
   where t.event_id = p_event and t.track = 'CONSULTING';

  -- Finance: cash + long shares × closing price − short shares × closing price (shorts were covered at the close,
  -- so they are already in cash). Ranked by return on $500,000; tie-break: smaller largest single position.
  -- The AI-price valuation (best-judging fund) adds back the cost of covering and values every position at the AI price.
  insert into public.results (event_id, team_id, track, final_value_cents, start_value_cents, return_bp, tiebreak, eligible, details)
  select p_event, t.id, 'FINANCE', t.cash_cents + coalesce(p.long_value, 0), 50000000,
         app.return_bp(t.cash_cents + coalesce(p.long_value, 0), 50000000),
         jsonb_build_object('largest_position', coalesce(p.largest, 0)), not t.disqualified,
         jsonb_build_object('cash', t.cash_cents, 'long_value', coalesce(p.long_value, 0),
                            'ai_value', t.cash_cents + coalesce(p.cover_cost, 0) + coalesce(p.long_ai, 0) - coalesce(p.short_ai, 0))
    from public.teams t
    left join (
      select x.team_id,
             sum(x.long_qty::bigint * x.closing) as long_value,
             max(greatest(x.long_qty::bigint * x.closing, x.short_qty::bigint * x.closing)) as largest,
             sum(x.short_qty::bigint * x.closing) as cover_cost,
             sum(x.long_qty::bigint * x.ai) as long_ai,
             sum(x.short_qty::bigint * x.ai) as short_ai
        from (
          select h.team_id, h.company_id, c.closing_price as closing, c.ai_price as ai,
                 coalesce(sum(h.qty) filter (where h.lot in ('EXCHANGE', 'SQUAD')), 0) as long_qty,
                 coalesce(max(sc.qty), 0) as short_qty
            from public.holdings h join public.companies c on c.id = h.company_id
            left join (select l.team_id, l.company_id, sum(l.share_delta) as qty from public.ledger_entries l
                        where l.event_id = p_event and l.kind = 'SHORT_CLOSE' group by l.team_id, l.company_id) sc
                   on sc.team_id = h.team_id and sc.company_id = h.company_id
           where h.event_id = p_event and h.lot in ('EXCHANGE', 'SQUAD', 'SHORT')
           group by h.team_id, h.company_id, c.closing_price, c.ai_price) x
       group by x.team_id) p on p.team_id = t.id
   where t.event_id = p_event and t.track = 'FINANCE';
end
$$;

-- Ranks (competition ranking 1, 2, 2, 4) and awards, over eligible (not disqualified) teams. Re-run after every
-- disqualification or correction.
create or replace function app.compute_rankings(p_event uuid)
returns void
language plpgsql
as $$
begin
  -- Only rows that change are written.
  update public.results r set eligible = not t.disqualified from public.teams t
   where t.id = r.team_id and r.event_id = p_event and r.eligible is distinct from not t.disqualified;
  update public.results r set rank = x.rnk
    from (select id, case when eligible then rank() over (partition by track, eligible order by final_value_cents desc,
                   case when track = 'FINANCE' then -(tiebreak ->> 'largest_position')::numeric
                        else (tiebreak ->> 'plan_score')::numeric end desc) end as rnk
            from public.results where event_id = p_event) x
   where r.id = x.id and r.rank is distinct from x.rnk;

  delete from public.awards where event_id = p_event;
  insert into public.awards (event_id, code, place, team_id, metric)
  select p_event, track || '_TOP3', rank, team_id, jsonb_build_object('final_value', final_value_cents, 'return_bp', return_bp)
    from public.results where event_id = p_event and eligible and rank <= 3;

  -- Best turnaround: highest closing ÷ post-crisis price (compared exactly); tie → higher plan score.
  insert into public.awards (event_id, code, place, company_id, team_id, metric)
  select p_event, 'BEST_TURNAROUND', 1, a.id, a.product_team_id,
         jsonb_build_object('closing_price', a.closing_price, 'post_crisis_price', a.post_crisis_price)
    from public.companies a join public.teams ta on ta.id = a.product_team_id
   where a.event_id = p_event and a.closing_price is not null and not ta.disqualified
     and not exists (
       select 1 from public.companies b join public.teams tb on tb.id = b.product_team_id
        where b.event_id = p_event and b.closing_price is not null and not tb.disqualified
          and (b.closing_price::numeric * a.post_crisis_price > a.closing_price::numeric * b.post_crisis_price
               or (b.closing_price::numeric * a.post_crisis_price = a.closing_price::numeric * b.post_crisis_price
                   and app.plan_score(b.id) > app.plan_score(a.id))));

  -- Best rescue plan: highest final plan score; tie → higher raw median, then the ticker (A before Z).
  insert into public.awards (event_id, code, place, company_id, team_id, metric)
  select p_event, 'BEST_RESCUE_PLAN', 1, s.company_id, c.product_team_id, jsonb_build_object('score', s.final_score, 'median', s.median)
    from public.scores s join public.companies c on c.id = s.company_id join public.teams t on t.id = c.product_team_id
   where s.event_id = p_event and s.type = 'PLAN' and not t.disqualified
     and not exists (
       select 1 from public.scores s2 join public.companies c2 on c2.id = s2.company_id join public.teams t2 on t2.id = c2.product_team_id
        where s2.event_id = p_event and s2.type = 'PLAN' and not t2.disqualified
          and (s2.final_score > s.final_score
               or (s2.final_score = s.final_score and coalesce(s2.median, 0) > coalesce(s.median, 0))
               or (s2.final_score = s.final_score and coalesce(s2.median, 0) = coalesce(s.median, 0)
                   and c2.ticker collate "C" < c.ticker collate "C")));

  -- Best-judging fund: highest value at AI prices only; tie → smaller largest position.
  insert into public.awards (event_id, code, place, team_id, metric)
  select p_event, 'BEST_JUDGING_FUND', 1, r.team_id,
         jsonb_build_object('ai_value', (r.details ->> 'ai_value')::bigint,
                            'return_bp', app.return_bp((r.details ->> 'ai_value')::bigint, 50000000))
    from public.results r
   where r.event_id = p_event and r.track = 'FINANCE' and r.eligible
     and not exists (
       select 1 from public.results r2
        where r2.event_id = p_event and r2.track = 'FINANCE' and r2.eligible
          and ((r2.details ->> 'ai_value')::bigint > (r.details ->> 'ai_value')::bigint
               or ((r2.details ->> 'ai_value')::bigint = (r.details ->> 'ai_value')::bigint
                   and (r2.tiebreak ->> 'largest_position')::bigint < (r.tiebreak ->> 'largest_position')::bigint)));
end
$$;

-- ───────────────────────────── Collusion flags ─────────────────────────────

-- Nested loops are switched off for this one batch query: during the night the order tables grow faster than
-- autovacuum re-analyses them, and with stale row estimates the planner picks a nested-loop self-join over all
-- filled orders (seconds instead of milliseconds for 50 funds).
create or replace function app.generate_flags(p_event uuid)
returns integer
language plpgsql
set enable_nestloop = off
as $$
declare
  n int;
begin
  if exists (select 1 from public.flags where event_id = p_event) then
    return 0;
  end if;

  -- 1. Plan below 50 and 3 or more funds at the 4,000-share long cap.
  insert into public.flags (event_id, kind, company_id, team_ids, details)
  select p_event, 1, c.id, array[c.product_team_id] || array_agg(h.team_id order by h.team_id),
         jsonb_build_object('plan_score', app.plan_score(c.id), 'funds_at_cap', count(*), 'ticker', c.ticker)
    from public.companies c join public.holdings h on h.company_id = c.id and h.lot = 'EXCHANGE' and h.qty = 4000
   where c.event_id = p_event and app.plan_score(c.id) < 50
   group by c.id, c.product_team_id, c.ticker
  having count(*) >= 3;

  -- 2. Pairs of funds with order vectors (round, ticker, signed qty) of cosine similarity ≥ 0.9, ≥ 5 orders each.
  with v as (
    select o.team_id, r.number, o.company_id,
           sum(case when o.type in ('BUY', 'COVER') then o.qty else -o.qty end)::numeric as val
      from public.orders o join public.rounds r on r.id = o.round_id
     where o.event_id = p_event and o.status = 'FILLED'
     group by o.team_id, r.number, o.company_id
  ), active as (
    select team_id, count(*) as orders from public.orders
     where event_id = p_event and status = 'FILLED' group by team_id having count(*) >= 5
  ), norms as (
    select v.team_id, sum(v.val * v.val) as nn from v join active using (team_id) group by v.team_id
  ), dots as (
    select a.team_id as ta, b.team_id as tb, sum(a.val * b.val) as dot
      from v a join v b on a.number = b.number and a.company_id = b.company_id and a.team_id < b.team_id
      join active xa on xa.team_id = a.team_id join active xb on xb.team_id = b.team_id
     group by a.team_id, b.team_id
  )
  insert into public.flags (event_id, kind, team_ids, details)
  select p_event, 2, array[d.ta, d.tb],
         jsonb_build_object('cosine', round(d.dot / sqrt(na.nn * nb.nn), 3), 'orders', jsonb_build_array(xa.orders, xb.orders))
    from dots d join norms na on na.team_id = d.ta join norms nb on nb.team_id = d.tb
    join active xa on xa.team_id = d.ta join active xb on xb.team_id = d.tb
   where d.dot > 0 and na.nn > 0 and nb.nn > 0 and 100 * d.dot * d.dot >= 81 * na.nn * nb.nn;

  -- 3. Fee ≥ $33,000, or deal price ≤ 55% of the post-crisis price, where the plan scored below 50.
  insert into public.flags (event_id, kind, company_id, team_ids, details)
  select p_event, 3, c.id, array[s.product_team_id, s.consulting_team_id, s.finance_team_id],
         jsonb_build_object('plan_score', app.plan_score(c.id), 'fee_value', f.value_cents, 'deal_price', d.price_cents,
                            'post_crisis_price', c.post_crisis_price, 'ticker', c.ticker)
    from public.squads s join public.companies c on c.squad_id = s.id
    left join public.fees f on f.squad_id = s.id and f.executed_at is not null
    left join public.deals d on d.squad_id = s.id and d.executed_at is not null
   where s.event_id = p_event and app.plan_score(c.id) < 50
     and (coalesce(f.value_cents, 0) >= 3300000 or (d.price_cents is not null and d.price_cents::bigint * 100 <= 55 * c.post_crisis_price));

  select count(*) into n from public.flags where event_id = p_event;
  return n;
end
$$;

-- The 05:00 settlement. Idempotent.
create or replace function app.settle(p_event uuid)
returns void
language plpgsql
as $$
begin
  perform 1 from public.events where id = p_event and settled_at is null for no key update;
  if not found then
    return;
  end if;
  if (select market_closed_at from public.events where id = p_event) is null then
    raise exception 'the market must be closed before settlement';
  end if;
  perform app.pay_consultant_bonuses(p_event);
  perform app.compute_results(p_event);
  perform app.generate_flags(p_event);
  perform app.compute_rankings(p_event);
  update public.events set settled_at = now() where id = p_event;
  perform app.broadcast(p_event, 'settled');
end
$$;

-- Fairness officer: clear a flag or disqualify the teams involved, with a logged reason.
create or replace function public.decide_flag(p_flag uuid, p_status public.flag_status, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_flag public.flags;
begin
  perform app.require_fairness();
  if p_status = 'OPEN' then
    raise exception 'decide CLEARED or DISQUALIFIED';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 5 then
    raise exception 'give a reason (at least 5 characters)';
  end if;
  select * into v_flag from public.flags where id = p_flag;
  if v_flag.id is null then
    raise exception 'no such flag';
  end if;
  -- One decision at a time per event (two decisions on overlapping flags must not race the recompute below).
  perform 1 from public.events where id = v_flag.event_id for no key update;
  select * into v_flag from public.flags where id = p_flag for no key update;
  if (select current_phase from public.events where id = v_flag.event_id) >= 'AWARDS' then
    raise exception 'flags are decided before the awards';
  end if;
  update public.flags set status = p_status, reason = btrim(p_reason), decided_by = auth.uid(), decided_at = now()
   where id = p_flag;
  -- A team is disqualified while any flag naming it is DISQUALIFIED, so a decision can be reversed (a mis-click)
  -- without clearing a team that another flag still disqualifies.
  update public.teams t
     set disqualified = d.reason is not null, disqualified_reason = d.reason
    from (select tid, (select f.reason from public.flags f
                        where f.event_id = v_flag.event_id and f.status = 'DISQUALIFIED' and tid = any (f.team_ids)
                        order by f.decided_at desc limit 1) as reason
            from unnest(v_flag.team_ids) tid) d
   where t.id = d.tid and (t.disqualified, t.disqualified_reason) is distinct from (d.reason is not null, d.reason);
  -- Rankings change only when someone's eligibility did.
  if found then
    perform app.compute_rankings(v_flag.event_id);
  end if;
  return app.ok();
end
$$;

-- ───────────────────────────── Ledger corrections (two people) ─────────────────────────────

-- Entries: [{"team_id","cash_delta_cents","company_id"?,"lot"?,"share_delta"?}]. The exchange takes the other side.
-- A correction entry: {team_id, company_id?, lot?, cash_delta_cents?, share_delta?}. share_delta is the change in
-- the lot's quantity (for a SHORT lot: more shares short). Returns why the entries are not acceptable, or null.
-- Checked when requested and again, against the state at that moment, when approved.
create or replace function app.correction_problem(p_event uuid, p_entries jsonb)
returns text
language plpgsql stable
as $$
declare
  e jsonb;
  v_team public.teams;
  v_company public.companies;
  v_cash numeric;
  v_shares numeric;
begin
  if jsonb_typeof(p_entries) is distinct from 'array' or jsonb_array_length(p_entries) not between 1 and 50 then
    return 'a correction needs 1 to 50 entries';
  end if;
  for e in select * from jsonb_array_elements(p_entries) loop
    if jsonb_typeof(e) <> 'object'
       or exists (select 1 from jsonb_object_keys(e) k where k not in ('team_id', 'company_id', 'lot', 'cash_delta_cents', 'share_delta')) then
      return 'each entry has only team_id, company_id, lot, cash_delta_cents and share_delta';
    end if;
    if coalesce(e ->> 'team_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      return 'each entry needs a team_id';
    end if;
    select * into v_team from public.teams where id = (e ->> 'team_id')::uuid and event_id = p_event;
    if v_team.id is null then
      return format('team %s is not in this event', e ->> 'team_id');
    end if;
    if (e ? 'cash_delta_cents' and jsonb_typeof(e -> 'cash_delta_cents') <> 'number')
       or (e ? 'share_delta' and jsonb_typeof(e -> 'share_delta') <> 'number') then
      return 'cash_delta_cents and share_delta are whole numbers';
    end if;
    v_cash := coalesce((e ->> 'cash_delta_cents')::numeric, 0);
    v_shares := coalesce((e ->> 'share_delta')::numeric, 0);
    if v_cash <> trunc(v_cash) or v_shares <> trunc(v_shares) or abs(v_cash) > 100000000 or abs(v_shares) > 100000 then
      return 'cash_delta_cents is a whole number up to ±$1,000,000 and share_delta a whole number up to ±100,000';
    end if;
    if v_cash = 0 and v_shares = 0 then
      return 'each entry changes cash or shares';
    end if;
    v_company := null;
    if e ? 'company_id' then
      if coalesce(e ->> 'company_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        return 'company_id is not a company id';
      end if;
      select * into v_company from public.companies where id = (e ->> 'company_id')::uuid and event_id = p_event and squad_id is not null;
      if v_company.id is null then
        return format('company %s is not in this event', e ->> 'company_id');
      end if;
    end if;
    if e ? 'lot' and (e ->> 'lot' is null or (e ->> 'lot') not in (select x::text from unnest(enum_range(null::public.lot_type)) x)) then
      return format('unknown lot %s', e ->> 'lot');
    end if;
    if v_shares <> 0 then
      if v_company.id is null or not e ? 'lot' then
        return 'a share correction needs a company of this event and a lot';
      end if;
      -- A lot belongs to one kind of team: the company's own Product team (RETAINED), a consultant (FEE), a fund.
      if not (case e ->> 'lot'
                when 'RETAINED' then v_team.id = v_company.product_team_id
                when 'FEE' then v_team.track = 'CONSULTING'
                else v_team.track = 'FINANCE' end) then
        return format('a %s lot cannot belong to team %s', e ->> 'lot', v_team.code);
      end if;
      if e ->> 'lot' = 'SHORT' and (select market_closed_at from public.events where id = p_event) is not null then
        return 'shorts were covered at the close; correct the cash instead';
      end if;
    end if;
  end loop;
  return null;
end
$$;

create or replace function public.request_correction(p_event uuid, p_reason text, p_entries jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_problem text;
begin
  if not app.is_organiser() then
    raise exception 'only an organiser can request a correction' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 10 then
    raise exception 'give a reason (at least 10 characters)';
  end if;
  v_problem := app.correction_problem(p_event, p_entries);
  if v_problem is not null then
    raise exception '%', v_problem;
  end if;
  insert into public.corrections (event_id, requested_by, reason, entries)
  values (p_event, auth.uid(), btrim(p_reason), p_entries) returning id into v_id;
  return app.ok(jsonb_build_object('correction_id', v_id));
end
$$;

-- A second organiser (or the fairness officer) approves or rejects. Approved corrections are applied and published.
create or replace function public.decide_correction(p_correction uuid, p_approve boolean, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_c public.corrections;
  v_txn uuid := gen_random_uuid();
  e jsonb;
  v_lot public.lot_type;
  v_d int;
  v_s int;
  v_cash bigint;
  v_teams uuid[];
  v_problem text;
begin
  if not (app.is_organiser() or app.is_fairness()) then
    raise exception 'only an organiser or the fairness officer can decide a correction' using errcode = '42501';
  end if;
  select * into v_c from public.corrections where id = p_correction;
  if v_c.id is null then
    raise exception 'no pending correction with that id';
  end if;
  -- Lock order: the event first, so a correction never interleaves with a clearing (which holds the event too).
  perform 1 from public.events where id = v_c.event_id for no key update;
  select * into v_c from public.corrections where id = p_correction for no key update;
  if v_c.status <> 'PENDING' then
    raise exception 'no pending correction with that id';
  end if;
  if v_c.requested_by = auth.uid() then
    raise exception 'a correction needs a second person: you requested this one' using errcode = '42501';
  end if;
  if not p_approve then
    update public.corrections set status = 'REJECTED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = v_c.id;
    return app.ok();
  end if;
  v_problem := app.correction_problem(v_c.event_id, v_c.entries);
  if v_problem is not null then
    raise exception '%', v_problem;
  end if;
  v_teams := array(select distinct (x ->> 'team_id')::uuid from jsonb_array_elements(v_c.entries) x);
  perform 1 from public.teams where id = any (v_teams) order by id for no key update;
  for e in select * from jsonb_array_elements(v_c.entries) loop
    v_cash := coalesce((e ->> 'cash_delta_cents')::numeric, 0)::bigint;
    update public.teams set cash_cents = cash_cents + v_cash where id = (e ->> 'team_id')::uuid;
    v_d := coalesce((e ->> 'share_delta')::numeric, 0)::int;
    v_lot := (e ->> 'lot')::public.lot_type;
    -- In the ledger a SHORT lot's quantity is −Σ share_delta: more shares short is shares delivered.
    v_s := case when v_lot = 'SHORT' then -1 else 1 end;
    if v_d <> 0 then
      insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents)
      values (v_c.event_id, (e ->> 'team_id')::uuid, (e ->> 'company_id')::uuid, v_lot, 0, 0)
      on conflict (team_id, company_id, lot) do nothing;
      update public.holdings set qty = qty + v_d, updated_at = now()
       where team_id = (e ->> 'team_id')::uuid and company_id = (e ->> 'company_id')::uuid and lot = v_lot;
      update public.companies set exchange_inventory = exchange_inventory - v_s * v_d where id = (e ->> 'company_id')::uuid;
    end if;
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, ref_table, ref_id, memo) values
      (v_c.event_id, v_txn, 'CORRECTION', (e ->> 'team_id')::uuid, (e ->> 'company_id')::uuid, v_lot,
       v_cash, v_s * v_d, 'corrections', v_c.id, v_c.reason),
      (v_c.event_id, v_txn, 'CORRECTION', null, (e ->> 'company_id')::uuid, null,
       -v_cash, -v_s * v_d, 'corrections', v_c.id, v_c.reason);
    update public.events set exchange_cash_cents = exchange_cash_cents - v_cash where id = v_c.event_id;
  end loop;
  -- A pending sell or cover must still be coverable, or the round could never clear.
  if exists (
    select 1 from public.orders o join public.rounds r on r.id = o.round_id
      left join public.holdings h on h.team_id = o.team_id and h.company_id = o.company_id
                                 and h.lot = case when o.type = 'SELL' then 'EXCHANGE' else 'SHORT' end::public.lot_type
     where r.event_id = v_c.event_id and r.status = 'OPEN' and o.status = 'PENDING' and o.type in ('SELL', 'COVER')
     group by o.team_id, o.company_id, o.type, h.qty
    having sum(o.qty) > coalesce(h.qty, 0)) then
    raise exception 'this correction leaves a pending sell or cover larger than the position; the team must cancel or edit it first';
  end if;
  -- A correction moves no price: only the named funds' collateral can change.
  perform app.recalculate_collateral(v_c.event_id, v_teams);
  update public.corrections set status = 'APPROVED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note,
         applied_txn_id = v_txn, published_at = now() where id = v_c.id;
  insert into public.public_ledger (event_id, txn_id, kind, label, details)
  values (v_c.event_id, v_txn, 'CORRECTION', 'Ledger correction', jsonb_build_object('reason', v_c.reason, 'entries', jsonb_array_length(v_c.entries)));
  if (select settled_at from public.events where id = v_c.event_id) is not null then
    perform app.compute_results(v_c.event_id);
    perform app.compute_rankings(v_c.event_id);
  end if;
  perform app.broadcast(v_c.event_id, 'correction');
  return app.ok(jsonb_build_object('txn_id', v_txn));
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.decide_flag(uuid, public.flag_status, text)', 'public.request_correction(uuid, text, jsonb)',
    'public.decide_correction(uuid, boolean, text)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000013', 'settlement') on conflict (version) do nothing;
commit;

-- ========== 20261008000014_access_and_cron.sql ==========
begin;
-- Access that Phase 2 adds on top of Phase 1: who may hear the realtime channel, flags kept out of the organisers'
-- audit view, lighter audit rows for drafts, and the final grants. Internal app.* functions are callable only by
-- their owner (the SECURITY DEFINER game functions); signed-in users may execute only the helpers that Row Level
-- Security policies call.

-- ───────────────────────────── Realtime ─────────────────────────────

-- May the caller receive messages on this topic? 'event:<id>' of the caller's own event; staff and the display hear
-- every event.
create or replace function app.can_hear(p_topic text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(p_topic like 'event:%' and exists (
    select 1 from public.events e
     where 'event:' || e.id::text = p_topic and (app.sees_all_events() or e.id = app.my_event_id())), false)
$$;

-- Receive only (there is no INSERT policy, so no client can send on an event channel). Turn off "Allow public
-- access" in the project's Realtime settings so only private channels exist (README).
drop policy if exists event_broadcast_read on realtime.messages;
create policy event_broadcast_read on realtime.messages for select to authenticated
  using (realtime.messages.extension = 'broadcast' and (select app.can_hear((select realtime.topic()))));

-- ───────────────────────────── Audit log ─────────────────────────────

-- Collusion flags are for the fairness officer only, including their history in the audit log.
drop policy audit_log_read on public.audit_log;
create policy audit_log_read on public.audit_log for select to authenticated
  using ((select app.is_staff()) and (entity <> 'flags' or (select app.is_fairness())));

-- Drafts and submissions can be long: their audit rows keep a digest of the content, not the content (every
-- submitted version is stored in full, once, in submissions).
create or replace function app.audit_row()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid;
  v_role text;
  v_team uuid;
  v_before jsonb;
  v_after jsonb;
begin
  if current_setting('app.allow_purge', true) = 'on' then
    return null;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then v_before := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_after := to_jsonb(new); end if;
  if tg_op = 'UPDATE' and v_before = v_after then
    return null;
  end if;
  if tg_table_name = 'submissions' then
    v_before := case when v_before is null then null else v_before || jsonb_build_object(
                  'content', jsonb_build_object('md5', md5((v_before -> 'content')::text), 'chars', length((v_before -> 'content')::text)),
                  'body_text', jsonb_build_object('md5', md5(v_before ->> 'body_text'), 'chars', length(v_before ->> 'body_text'))) end;
    v_after := case when v_after is null then null else v_after || jsonb_build_object(
                  'content', jsonb_build_object('md5', md5((v_after -> 'content')::text), 'chars', length((v_after -> 'content')::text)),
                  'body_text', jsonb_build_object('md5', md5(v_after ->> 'body_text'), 'chars', length(v_after ->> 'body_text'))) end;
  end if;
  if tg_table_name = 'submission_drafts' then
    v_before := case when v_before is null then null else v_before || jsonb_build_object('content',
                  jsonb_build_object('md5', md5((v_before -> 'content')::text), 'chars', length((v_before -> 'content')::text))) end;
    v_after := case when v_after is null then null else v_after || jsonb_build_object('content',
                  jsonb_build_object('md5', md5((v_after -> 'content')::text), 'chars', length((v_after -> 'content')::text))) end;
  end if;
  select a.user_id, a.role, a.team_id into v_user, v_role, v_team from app.audit_actor() a;
  insert into public.audit_log (event_id, actor_user_id, actor_role, actor_team_id, action, entity, entity_id, before, after)
  values (
    coalesce(v_after ->> 'event_id', v_before ->> 'event_id',
             case when tg_table_name = 'events' then coalesce(v_after ->> 'id', v_before ->> 'id') end)::uuid,
    v_user, v_role, v_team,
    lower(tg_op), tg_table_name,
    coalesce(v_after ->> 'id', v_before ->> 'id', v_after ->> 'user_id', v_before ->> 'user_id',
             v_after ->> 'event_id', v_before ->> 'event_id'),
    v_before, v_after);
  return null;
end
$$;

-- ───────────────────────────── Grants ─────────────────────────────

revoke all on all functions in schema app from public, anon, authenticated, service_role;
grant execute on function
  app.my_role(),
  app.my_team_id(),
  app.my_event_id(),
  app.my_squad_id(),
  app.my_dealt_cards(),
  app.is_staff(),
  app.is_organiser(),
  app.is_fairness(),
  app.sees_all_events(),
  app.phase_reached(uuid, public.phase_code),
  app.score_released(uuid, public.submission_type),
  app.can_hear(text)
to authenticated;

-- Ticks every running event, each in its own subtransaction: one event's failure (logged to error_log, shown in
-- the admin health view) never stops another event's rounds.
create or replace function app.tick_all()
returns integer
language plpgsql
as $$
declare
  v_id uuid;
  n int := 0;
begin
  -- A tick waits only for short organiser actions; bound the wait so one busy event never holds up the rest.
  perform set_config('lock_timeout', '3s', true);
  for v_id in select id from public.events where current_phase between 'CHECKIN' and 'APPEALS' order by id loop
    begin
      perform public.tick(v_id);
      n := n + 1;
    exception when others then
      insert into public.error_log (event_id, source, message, context)
      values (v_id, 'tick', sqlerrm, jsonb_build_object('sqlstate', sqlstate));
    end;
  end loop;
  return n;
end
$$;
revoke all on function app.tick_all() from public, anon, authenticated, service_role;

-- The heartbeat: every 2 seconds the database ticks every running event (Supabase pg_cron ≥ 1.5 supports
-- second-level schedules). Skipped where pg_cron is not installed (local tests); the admin console also calls
-- tick() once a second while it is open.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    execute 'create extension if not exists pg_cron';
    perform cron.unschedule(jobid) from cron.job where jobname = 'msim-tick';
    perform cron.schedule('msim-tick', '2 seconds', 'select app.tick_all()');
  end if;
exception when others then
  raise warning 'pg_cron heartbeat not scheduled: %', sqlerrm;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261008000014', 'access_and_cron') on conflict (version) do nothing;
commit;

-- ========== 20261009000015_control_panel.sql ==========
begin;
-- Phase 3 (control panel): content upload (problem deck, crisis deck, flash bulletin) and the Setup gate on it,
-- "close round N now", broadcasts that keep every console current, the server clock, client heartbeats for the
-- health view, and a health summary.

-- ───────────────────────────── Content ─────────────────────────────

-- Replaces the problem deck. Cards: [{number, sector?, title, body}]. Only before the draw, and the deck needs at
-- least two more cards than there are squads (3 distinct cards per squad, each card used at most 3 times).
create or replace function public.upload_problem_deck(p_event uuid, p_cards jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_squads int;
  v_n int;
  c jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if v_event.drawn_at is not null then
    return app.fail('TOO_LATE', 'The problem deck is fixed once the lottery has been drawn.');
  end if;
  if jsonb_typeof(p_cards) is distinct from 'array' then
    return app.fail('BAD_DECK', 'The deck is a list of cards.');
  end if;
  v_n := jsonb_array_length(p_cards);
  select count(*) into v_squads from public.teams where event_id = p_event and track = 'PRODUCT';
  if v_n < v_squads + 2 or v_n > 999 then
    return app.fail('BAD_DECK', format('The deck needs at least %s cards (squads + 2) and at most 999.', v_squads + 2));
  end if;
  for c in select * from jsonb_array_elements(p_cards) loop
    if jsonb_typeof(c) <> 'object'
       or jsonb_typeof(c -> 'number') <> 'number' or (c ->> 'number')::numeric <> trunc((c ->> 'number')::numeric)
       or (c ->> 'number')::numeric not between 1 and 999
       or coalesce(btrim(c ->> 'title'), '') = '' or coalesce(btrim(c ->> 'body'), '') = ''
       or length(c ->> 'title') > 200 or length(c ->> 'body') > 4000 or length(coalesce(c ->> 'sector', '')) > 100 then
      return app.fail('BAD_DECK', format('Card %s needs a number from 1 to 999, a title and a body.', coalesce(c ->> 'number', '?')));
    end if;
  end loop;
  if (select count(distinct (x ->> 'number')::numeric::int) from jsonb_array_elements(p_cards) x) <> v_n then
    return app.fail('BAD_DECK', 'Card numbers must be unique.');
  end if;
  delete from public.problem_cards where event_id = p_event;
  insert into public.problem_cards (event_id, number, sector, title, body)
  select p_event, (x ->> 'number')::numeric::int, btrim(coalesce(x ->> 'sector', '')), btrim(x ->> 'title'), btrim(x ->> 'body')
    from jsonb_array_elements(p_cards) x;
  perform app.broadcast_staff(p_event, 'content'); -- the consoles re-read the deck
  return app.ok(jsonb_build_object('cards', v_n));
end
$$;

-- Replaces the crisis deck. Cards: [{category, number, title, body}]. Only before the draw: organisers know the seed
-- from the draw on, and with it which category index each squad gets at the crisis, so a deck changed after the
-- draw could steer a chosen crisis to a chosen company and still verify.
create or replace function public.upload_crisis_deck(p_event uuid, p_cards jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_n int;
  c jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if v_event.drawn_at is not null then
    return app.fail('TOO_LATE', 'The crisis deck is fixed once the squads have been drawn.');
  end if;
  if jsonb_typeof(p_cards) is distinct from 'array' then
    return app.fail('BAD_DECK', 'The deck is a list of cards.');
  end if;
  v_n := jsonb_array_length(p_cards);
  if v_n < 1 or v_n > 500 then
    return app.fail('BAD_DECK', 'The crisis deck needs 1 to 500 cards.');
  end if;
  for c in select * from jsonb_array_elements(p_cards) loop
    if jsonb_typeof(c) <> 'object'
       or jsonb_typeof(c -> 'number') <> 'number' or (c ->> 'number')::numeric <> trunc((c ->> 'number')::numeric)
       or (c ->> 'number')::numeric not between 1 and 999
       or coalesce(btrim(c ->> 'category'), '') = '' or coalesce(btrim(c ->> 'title'), '') = '' or coalesce(btrim(c ->> 'body'), '') = ''
       or length(c ->> 'title') > 200 or length(c ->> 'body') > 4000 or length(c ->> 'category') > 100 then
      return app.fail('BAD_DECK', format('Card %s #%s needs a category, a number from 1 to 999, a title and a body.',
                                         coalesce(c ->> 'category', '?'), coalesce(c ->> 'number', '?')));
    end if;
  end loop;
  if (select count(distinct (btrim(x ->> 'category'), (x ->> 'number')::numeric::int)) from jsonb_array_elements(p_cards) x) <> v_n then
    return app.fail('BAD_DECK', 'Each category and number pair must be unique.');
  end if;
  delete from public.crisis_cards where event_id = p_event;
  insert into public.crisis_cards (event_id, category, number, title, body)
  select p_event, btrim(x ->> 'category'), (x ->> 'number')::numeric::int, btrim(x ->> 'title'), btrim(x ->> 'body')
    from jsonb_array_elements(p_cards) x;
  perform app.broadcast_staff(p_event, 'content');
  return app.ok(jsonb_build_object('cards', v_n,
    'categories', (select count(distinct category) from public.crisis_cards where event_id = p_event)));
end
$$;

-- The flash bulletin is prepared in advance (an unpublished FLASH bulletin, invisible to teams and the display) and
-- published by an organiser at 04:00. Preparing again replaces the draft; nothing changes once one is published.
create or replace function public.prepare_flash_bulletin(p_event uuid, p_title text, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_b public.bulletins;
begin
  perform app.require_organiser();
  perform 1 from public.events where id = p_event for no key update;
  if not found then
    raise exception 'no such event';
  end if;
  if exists (select 1 from public.bulletins where event_id = p_event and kind = 'FLASH' and published_at is not null) then
    return app.fail('TOO_LATE', 'The flash bulletin has already been published.');
  end if;
  if length(btrim(coalesce(p_title, ''))) not between 1 and 140 or length(btrim(coalesce(p_body, ''))) not between 1 and 4000 then
    return app.fail('BAD_BULLETIN', 'The flash bulletin needs a title (up to 140 characters) and a body.');
  end if;
  delete from public.bulletins where event_id = p_event and kind = 'FLASH' and published_at is null;
  insert into public.bulletins (event_id, kind, title, body, published_at, created_by)
  values (p_event, 'FLASH', btrim(p_title), btrim(p_body), null, auth.uid())
  returning * into v_b;
  perform app.broadcast_staff(p_event, 'content'); -- the draft itself stays private
  return app.ok(jsonb_build_object('bulletin', to_jsonb(v_b)));
end
$$;

-- Publishes the prepared flash bulletin (once). This opens the flash answers. With p_bulletin, only that draft: a
-- draft replaced since the page showed it is never published by the confirming click.
drop function if exists public.publish_flash_bulletin(uuid);
create or replace function public.publish_flash_bulletin(p_event uuid, p_bulletin uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_b public.bulletins;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if exists (select 1 from public.bulletins where event_id = p_event and kind = 'FLASH' and published_at is not null) then
    return app.fail('ALREADY_PUBLISHED', 'The flash bulletin has already been published.');
  end if;
  if v_event.current_phase <> 'ROUNDS_13_21' then
    return app.fail('WRONG_PHASE', 'The flash bulletin is published during rounds 13–21 (04:00).');
  end if;
  update public.bulletins set published_at = now()
   where event_id = p_event and kind = 'FLASH' and published_at is null and (p_bulletin is null or id = p_bulletin)
  returning * into v_b;
  if v_b.id is null then
    if p_bulletin is not null and exists (select 1 from public.bulletins where event_id = p_event and kind = 'FLASH' and published_at is null) then
      -- The page named the draft it showed; another organiser has replaced it since.
      return app.fail('DRAFT_CHANGED', 'The flash draft was replaced since this page showed it; nothing was published. Read the new draft and publish again.');
    end if;
    return app.fail('NO_DRAFT', 'Prepare the flash bulletin first (Content).');
  end if;
  perform app.broadcast(p_event, 'bulletin', jsonb_build_object('id', v_b.id, 'bulletin_kind', v_b.kind, 'title', v_b.title, 'body', v_b.body));
  return app.ok(jsonb_build_object('bulletin', to_jsonb(v_b)));
end
$$;

-- A flash bulletin is published once: the composer can no longer publish a second FLASH bulletin.
create or replace function public.publish_bulletin(p_event uuid, p_kind public.bulletin_kind, p_title text, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_b public.bulletins;
begin
  perform app.require_organiser();
  if p_kind = 'FLASH' then
    return app.fail('USE_FLASH', 'Prepare the flash bulletin under Content and publish it at 04:00.');
  end if;
  if length(btrim(coalesce(p_title, ''))) not between 1 and 140 or length(coalesce(p_body, '')) > 4000 then
    return app.fail('BAD_BULLETIN', 'A bulletin needs a title (up to 140 characters) and a body of up to 4,000 characters.');
  end if;
  insert into public.bulletins (event_id, kind, title, body, published_at, created_by)
  values (p_event, p_kind, btrim(p_title), coalesce(p_body, ''), now(), auth.uid())
  returning * into v_b;
  perform app.broadcast(p_event, 'bulletin', jsonb_build_object('id', v_b.id, 'bulletin_kind', v_b.kind, 'title', v_b.title, 'body', v_b.body));
  return app.ok(jsonb_build_object('bulletin', to_jsonb(v_b)));
end
$$;

-- ───────────────────────────── Clock and health ─────────────────────────────

-- The server clock, so every screen counts down against the clock that decides deadlines.
create or replace function public.server_time()
returns timestamptz
language sql stable security definer set search_path = ''
as $$
  select now()
$$;

-- Where the event is, for every screen's header: the phase and the next one, what holds the advance (the gate),
-- trading state, the open (or next) round, the phase's planned end and the server clock. Anyone who can see the
-- event may read it.
create or replace function public.event_status(p_event uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_phase public.phases;
  v_open public.rounds;
  v_next public.rounds;
begin
  if not (app.sees_all_events() or app.my_event_id() = p_event) then
    raise exception 'no such event' using errcode = '42501';
  end if;
  select * into v_event from public.events where id = p_event;
  if v_event.id is null then
    raise exception 'no such event' using errcode = '42501';
  end if;
  select * into v_phase from public.phases where event_id = p_event and code = v_event.current_phase;
  v_open := app.open_round(p_event);
  select * into v_next from public.rounds
   where event_id = p_event and status = 'SCHEDULED' and phase = v_event.current_phase order by number limit 1;
  return jsonb_build_object(
    'phase', v_event.current_phase,
    'next_phase', app.phase_after(v_event.current_phase),
    'gate', app.gate_blocker(p_event),
    'paused', v_event.paused,
    'paused_at', v_event.paused_at,
    'auto_advance', v_event.auto_advance,
    'trading', app.trading_state(p_event),
    'phase_started_at', v_event.phase_started_at,
    'phase_ends_at', v_phase.ends_at,
    'open_round', case when v_open.id is null then null else jsonb_build_object('number', v_open.number, 'closes_at', v_open.closes_at) end,
    'next_round', case when v_next.id is null then null else jsonb_build_object('number', v_next.number, 'opens_at', v_next.opens_at) end,
    'drawn', v_event.drawn_at is not null,
    'server_time', now());
end
$$;

-- One row per open screen (a browser tab), refreshed by its heartbeat every 20 seconds: which account, which area,
-- and whether its realtime channel is connected. Staff read it in the health view; nobody writes it directly.
create table public.client_pings (
  client_id uuid primary key,
  event_id uuid references public.events (id) on delete cascade,
  user_id uuid not null,
  role public.account_role not null,
  team_id uuid references public.teams (id) on delete cascade,
  area text not null check (area in ('team', 'admin', 'display')),
  realtime text not null check (realtime in ('SUBSCRIBED', 'CONNECTING', 'CLOSED', 'CHANNEL_ERROR', 'TIMED_OUT')),
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now()
);
create index client_pings_event_idx on public.client_pings (event_id, last_seen desc);
create index client_pings_user_idx on public.client_pings (user_id, last_seen desc);
alter table public.client_pings enable row level security;
grant select on public.client_pings to authenticated;
create policy client_pings_read on public.client_pings for select to authenticated using ((select app.is_staff()));

create or replace function public.ping(p_client uuid, p_event uuid, p_area text, p_realtime text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_account public.accounts;
  v_event uuid;
begin
  select * into v_account from public.accounts where user_id = auth.uid();
  if v_account.user_id is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  -- One account's pings one after another: two tabs pinging at once would otherwise each delete the other's row
  -- (the cap below) while it is locked, and deadlock.
  perform pg_advisory_xact_lock(hashtext('ping:' || auth.uid()::text));
  -- A team pings for its own event; staff and the display for the event they are looking at.
  v_event := case when v_account.team_id is not null then (select event_id from public.teams where id = v_account.team_id)
                  else (select id from public.events where id = p_event) end;
  if p_area not in ('team', 'admin', 'display')
     or p_realtime not in ('SUBSCRIBED', 'CONNECTING', 'CLOSED', 'CHANNEL_ERROR', 'TIMED_OUT') then
    raise exception 'bad ping';
  end if;
  insert into public.client_pings (client_id, event_id, user_id, role, team_id, area, realtime)
  values (p_client, v_event, auth.uid(), v_account.role, v_account.team_id, p_area, p_realtime)
  on conflict (client_id) do update
    set event_id = excluded.event_id, area = excluded.area, realtime = excluded.realtime, last_seen = now()
  where public.client_pings.user_id = auth.uid();
  -- An account keeps its 10 most recent screens, so made-up client ids cannot grow the table (or the health view).
  delete from public.client_pings
   where user_id = auth.uid()
     and client_id in (select client_id from public.client_pings where user_id = auth.uid() order by last_seen desc offset 10);
  return jsonb_build_object('ok', true, 'server_time', now());
end
$$;

-- Health of the backend for the control panel: the heartbeat's last runs (pg_cron), recent tick errors and the
-- connected screens. Staff only.
create or replace function public.admin_health(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cron jsonb := null;
begin
  if not app.is_staff() then
    raise exception 'only staff can read the health view' using errcode = '42501';
  end if;
  if to_regclass('cron.job_run_details') is not null then
    execute $q$
      select jsonb_build_object(
        'last_start', max(d.start_time), 'last_end', max(d.end_time),
        'failed_last_10min', count(*) filter (where d.status = 'failed' and d.start_time > now() - interval '10 minutes'),
        'runs_last_10min', count(*) filter (where d.start_time > now() - interval '10 minutes'),
        'last_error', (select d2.return_message from cron.job_run_details d2 join cron.job j2 on j2.jobid = d2.jobid
                        where j2.jobname = 'msim-tick' and d2.status = 'failed' order by d2.start_time desc limit 1))
        from cron.job_run_details d join cron.job j on j.jobid = d.jobid
       where j.jobname = 'msim-tick' and d.start_time > now() - interval '1 hour'$q$
      into v_cron;
  end if;
  return app.ok(jsonb_build_object(
    'server_time', now(),
    'cron', v_cron,
    'tick_errors_last_hour', (select count(*) from public.error_log where event_id = p_event and source = 'tick' and at > now() - interval '1 hour'),
    'screens', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
       select area, role, count(*) as connected,
              count(*) filter (where realtime = 'SUBSCRIBED') as realtime_ok
         from public.client_pings
        where event_id = p_event and last_seen > now() - interval '60 seconds'
        group by area, role order by area, role) x)));
end
$$;

-- ───────────────────────────── Setup gate ─────────────────────────────

-- Why the current phase cannot end yet (NULL when it can). The event starts only with both decks uploaded: they
-- lock at the draw, the draw needs squads + 2 problem cards, and the crisis at 00:30 needs the crisis deck.
create or replace function app.gate_blocker(p_event uuid)
returns text
language sql stable
as $$
  select case e.current_phase
    when 'SETUP' then case
      when e.seed_commitment is null then 'Publish the seed commitment before the event starts.'
      when not exists (select 1 from public.problem_cards p where p.event_id = e.id) then 'Upload the problem deck before the event starts.'
      when (select count(*) from public.problem_cards p where p.event_id = e.id)
           < (select count(*) from public.teams t where t.event_id = e.id and t.track = 'PRODUCT') + 2
        then format('The problem deck needs at least %s cards (squads + 2) before the event starts.',
                    (select count(*) from public.teams t where t.event_id = e.id and t.track = 'PRODUCT') + 2)
      when not exists (select 1 from public.crisis_cards c where c.event_id = e.id) then 'Upload the crisis deck before the event starts.'
    end
    when 'SQUAD_DRAW' then case when e.drawn_at is null then 'The lottery has not been drawn.' end
    when 'READING' then case when not app.score_released(e.id, 'PITCH') then 'Pitch scores have not been released.' end
    when 'VERDICTS' then case when not app.score_released(e.id, 'PLAN') then 'Plan scores have not been released.' end
    when 'ROUNDS_13_21' then case when not app.score_released(e.id, 'FLASH') then 'Flash scores have not been released.' end
    when 'APPEALS' then case when exists (select 1 from public.flags f where f.event_id = e.id and f.status = 'OPEN')
                             then 'Collusion flags are still open for the fairness officer.' end
    when 'AWARDS' then 'The event has ended.'
  end
  from public.events e where e.id = p_event
$$;

-- ───────────────────────────── Console refresh ─────────────────────────────

-- May the caller receive messages on this topic? 'event:<id>' of the caller's own event (staff and the display hear
-- every event); 'staff:<id>' for staff only: signals about drafts, requests and settings that teams must not learn
-- of, and that their screens need not re-fetch for.
create or replace function app.can_hear(p_topic text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (p_topic like 'event:%' and exists (
       select 1 from public.events e
        where 'event:' || e.id::text = p_topic and (app.sees_all_events() or e.id = app.my_event_id())))
    or (p_topic like 'staff:%' and app.is_staff() and exists (
       select 1 from public.events e where 'staff:' || e.id::text = p_topic)),
    false)
$$;

-- Tells the open control panels to re-read (the message carries no data; screens re-read through RLS).
create or replace function app.broadcast_staff(p_event uuid, p_kind text)
returns void
language plpgsql
as $$
begin
  perform realtime.send(jsonb_build_object('kind', p_kind, 'event_id', p_event, 'at', now()), p_kind, 'staff:' || p_event::text, true);
end
$$;

-- Changes that other open consoles must show at once, and that no game function broadcasts: auto-advance, the seed
-- commitment, and a correction requested or rejected (the second person must see a request to approve it; an
-- approval is published to everyone by decide_correction itself).
create or replace function app.broadcast_settings()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.broadcast_staff(new.id, 'settings');
  return null;
end
$$;

drop trigger if exists events_settings_broadcast on public.events;
create trigger events_settings_broadcast
  after update of auto_advance, seed_commitment on public.events
  for each row
  when (old.auto_advance is distinct from new.auto_advance or old.seed_commitment is distinct from new.seed_commitment)
  execute function app.broadcast_settings();

create or replace function app.broadcast_correction()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.broadcast_staff(new.event_id, 'correction');
  return null;
end
$$;

drop trigger if exists corrections_broadcast on public.corrections;
create trigger corrections_broadcast
  after insert or update of status on public.corrections
  for each row when (new.status <> 'APPROVED')
  execute function app.broadcast_correction();

-- A flag decided (or changed) by the fairness officer: the organisers' Phase page follows the APPEALS gate. The
-- message names nothing, so it goes to staff only like the rest.
create or replace function app.broadcast_flag()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.broadcast_staff(new.event_id, 'flag');
  return null;
end
$$;

drop trigger if exists flags_broadcast on public.flags;
create trigger flags_broadcast
  after update of status on public.flags
  for each row when (old.status is distinct from new.status)
  execute function app.broadcast_flag();

revoke all on function app.broadcast_staff(uuid, text) from public, anon, authenticated;
revoke all on function app.broadcast_flag() from public, anon, authenticated;
revoke all on function app.broadcast_settings() from public, anon, authenticated;
revoke all on function app.broadcast_correction() from public, anon, authenticated;

-- Turning auto-advance on when the current phase's planned end has passed advances the event on the next tick, so
-- it needs a second, explicit confirmation (p_advance_now). The database decides, not the page: a console rendered
-- before the planned end cannot advance the night with one click.
drop function if exists public.set_auto_advance(uuid, boolean);
create or replace function public.set_auto_advance(p_event uuid, p_on boolean, p_advance_now boolean default false)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if p_on and not v_event.auto_advance and not p_advance_now
     and exists (select 1 from public.phases where event_id = p_event and code = v_event.current_phase and ends_at <= now())
     and app.phase_after(v_event.current_phase) is not null then
    return app.fail('OVERDUE', 'The planned end of this phase has passed: with auto-advance on, the event advances at once. Confirm to go ahead.');
  end if;
  update public.events set auto_advance = p_on where id = p_event;
  return app.ok(jsonb_build_object('auto_advance', p_on));
end
$$;

-- ───────────────────────────── Rounds ─────────────────────────────

-- "Close round N now" names the round the organiser saw. With p_round, a round that cleared meanwhile is never
-- followed by closing the next one (a stale page or a double click). Without it (scripts, tests), the open round.
drop function if exists public.close_round_now(uuid);
create or replace function public.close_round_now(p_event uuid, p_round integer default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_round public.rounds;
begin
  perform app.require_organiser();
  -- Like the tick, hold the event first: a clearing never interleaves with another clearing or a correction.
  perform 1 from public.events where id = p_event for no key update;
  select * into v_round from public.rounds
   where event_id = p_event and status = 'OPEN' order by number limit 1;
  if v_round.id is null then
    return app.fail('NO_OPEN_ROUND', case when p_round is null then 'No round is open.'
      else format('Round %s is no longer open; nothing was closed.', p_round) end);
  end if;
  if p_round is not null and v_round.number <> p_round then
    return app.fail('ROUND_CHANGED', format(
      'Round %s is no longer open (round %s is); nothing was closed. Check the page and try again.', p_round, v_round.number));
  end if;
  return app.clear_round(v_round.id, true);
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.upload_problem_deck(uuid, jsonb)', 'public.upload_crisis_deck(uuid, jsonb)',
    'public.prepare_flash_bulletin(uuid, text, text)', 'public.publish_flash_bulletin(uuid, uuid)',
    'public.publish_bulletin(uuid, public.bulletin_kind, text, text)',
    'public.server_time()', 'public.event_status(uuid)', 'public.ping(uuid, uuid, text, text)', 'public.admin_health(uuid)',
    'public.close_round_now(uuid, integer)', 'public.set_auto_advance(uuid, boolean, boolean)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  grant execute on function public.close_round_now(uuid, integer) to service_role;
  grant execute on function public.set_auto_advance(uuid, boolean, boolean) to service_role;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261009000015', 'control_panel') on conflict (version) do nothing;
commit;

-- ========== 20261013000016_team_portal.sql ==========
begin;
-- Phase 4 (team portal): a paused event freezes orders completely. place_order and edit_order already refuse while
-- paused (TRADING_PAUSED, through app.check_order); cancel_order now does too, so the book a pause freezes is exactly
-- the book that clears when the event resumes.

create or replace function public.cancel_order(p_order uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_order public.orders;
  v_round public.rounds;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can cancel orders' using errcode = '42501';
  end if;
  if not app.rate_limit(app.my_team_id(), 'orders', 20, interval '10 seconds') then
    return app.fail('RATE_LIMITED', 'Too many order actions. Wait a few seconds.');
  end if;
  v_team := app.lock_caller_team();
  select * into v_order from public.orders where id = p_order and team_id = v_team.id for no key update;
  if v_order.id is null or v_order.status <> 'PENDING' then
    return app.reject(v_team.event_id, 'cancel_order', 'NOT_EDITABLE', 'That order can no longer be changed.',
                      jsonb_build_object('order_id', p_order));
  end if;
  if (select paused from public.events where id = v_team.event_id) then
    return app.reject(v_team.event_id, 'cancel_order', 'TRADING_PAUSED', app.order_message('TRADING_PAUSED'),
                      jsonb_build_object('order_id', p_order));
  end if;
  select * into v_round from public.rounds where id = v_order.round_id;
  if v_round.status <> 'OPEN' or now() >= v_round.closes_at then
    return app.reject(v_team.event_id, 'cancel_order', 'TRADING_HALTED', app.order_message('TRADING_HALTED'),
                      jsonb_build_object('order_id', p_order));
  end if;
  update public.orders set status = 'CANCELLED', cancelled_at = now(), updated_at = now() where id = v_order.id
  returning * into v_order;
  return app.ok(jsonb_build_object('order', to_jsonb(v_order)));
end
$$;

revoke all on function public.cancel_order(uuid) from public, anon;
grant execute on function public.cancel_order(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261013000016', 'team_portal') on conflict (version) do nothing;
commit;

-- ========== 20261013000017_display.sql ==========
begin;
-- Phase 5 (big screen): what the display and the public may read that Row Level Security alone cannot give them.
--
-- 1. public.rankings(event): the final values, ranks and awards with each team's code and name. Teams may read only
--    their own row of `teams`, so the rankings endpoint's embedded team names came back empty for teams and the
--    display at AWARDS. Same rule as the endpoint: staff from SETTLEMENT, the event's teams and the display from
--    AWARDS; otherwise null.
-- 2. public.lottery_record_rows(slug): everything `pnpm verify-lottery` needs to redo the draw, for anyone (signed in
--    or not), only once the seed has been revealed (00:30, with the crisis draw). Before that: null.
-- 3. public.draw_summary(event): how many squads the 21:00 draw formed, for the display's draw screen (the display may
--    not read squads). The commitment, dice and time are in `events` already.

create or replace function public.rankings(p_event uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_phase public.phase_code;
begin
  select current_phase into v_phase from public.events where id = p_event;
  if v_phase is null then
    return null;
  end if;
  if not ((app.is_staff() and v_phase >= 'SETTLEMENT')
          or ((app.sees_all_events() or app.my_event_id() = p_event) and v_phase >= 'AWARDS')) then
    return null;
  end if;
  return jsonb_build_object(
    'results', coalesce((
      select jsonb_agg(jsonb_build_object(
               'track', r.track, 'final_value_cents', r.final_value_cents, 'start_value_cents', r.start_value_cents,
               'return_bp', r.return_bp, 'rank', r.rank, 'eligible', r.eligible,
               'teams', jsonb_build_object('code', t.code, 'name', t.name))
             order by r.track, r.rank nulls last, t.code collate "C")
        from public.results r join public.teams t on t.id = r.team_id
       where r.event_id = p_event), '[]'::jsonb),
    'awards', coalesce((
      select jsonb_agg(jsonb_build_object(
               'code', a.code, 'place', a.place, 'metric', a.metric,
               'teams', case when t.id is null then null else jsonb_build_object('code', t.code, 'name', t.name) end,
               'companies', case when c.id is null then null else jsonb_build_object('ticker', c.ticker, 'name', c.name) end)
             order by a.code collate "C", a.place)
        from public.awards a
        left join public.teams t on t.id = a.team_id
        left join public.companies c on c.id = a.company_id
       where a.event_id = p_event), '[]'::jsonb));
end
$$;

create or replace function public.lottery_record_rows(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  select * into v_event from public.events where slug = p_slug;
  if v_event.id is null or v_event.seed_revealed is null or v_event.drawn_at is null then
    return null;
  end if;
  return jsonb_build_object(
    'commitment', v_event.seed_commitment,
    'seed', v_event.seed_revealed,
    'dice', v_event.dice,
    'teams', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'track', track) order by code collate "C")
                         from public.teams where event_id = v_event.id), '[]'::jsonb),
    -- Only the card numbers go into the record; the cards' text stays with the squads it was dealt to.
    'problemCards', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number) order by number)
                                from public.problem_cards where event_id = v_event.id), '[]'::jsonb),
    'squads', coalesce((select jsonb_agg(jsonb_build_object(
                                 'number', number, 'product_team_id', product_team_id,
                                 'consulting_team_id', consulting_team_id, 'finance_team_id', finance_team_id,
                                 'dealt_card_ids', to_jsonb(dealt_card_ids)) order by number)
                          from public.squads where event_id = v_event.id), '[]'::jsonb),
    'coverage', coalesce((select jsonb_agg(jsonb_build_object('consultant_team_id', consultant_team_id, 'company_id', company_id))
                            from public.coverage where event_id = v_event.id), '[]'::jsonb),
    'companies', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'product_team_id', product_team_id,
                                                               'ticker', ticker, 'crisis_card_id', crisis_card_id))
                             from public.companies where event_id = v_event.id), '[]'::jsonb),
    'crisisCards', case when v_event.crisis_applied_at is null then null else coalesce((
                     select jsonb_agg(jsonb_build_object('id', id, 'category', category, 'number', number))
                       from public.crisis_cards where event_id = v_event.id), '[]'::jsonb) end);
end
$$;

create or replace function public.draw_summary(p_event uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  if not (app.sees_all_events() or app.my_event_id() = p_event) then
    raise exception 'no such event' using errcode = '42501';
  end if;
  select * into v_event from public.events where id = p_event;
  if v_event.id is null or v_event.drawn_at is null then
    return null;
  end if;
  return jsonb_build_object(
    'drawn_at', v_event.drawn_at,
    'commitment', v_event.seed_commitment,
    'dice', v_event.dice,
    'squads', (select count(*) from public.squads where event_id = p_event));
end
$$;

revoke all on function public.rankings(uuid) from public, anon;
grant execute on function public.rankings(uuid) to authenticated;
revoke all on function public.draw_summary(uuid) from public, anon;
grant execute on function public.draw_summary(uuid) to authenticated;
revoke all on function public.lottery_record_rows(text) from public;
grant execute on function public.lottery_record_rows(text) to anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261013000017', 'display') on conflict (version) do nothing;
commit;

-- ========== 20261014000018_paused_status.sql ==========
begin;
-- Phase 5 review: while the event is paused, event_status keeps reporting the round that was open when the pause
-- began. app.open_round needs now() < closes_at, so a round whose planned close passed during the pause used to
-- vanish from every header ("Round 2 opens at …" while round 1 was still open and frozen). Its close moves later by
-- the length of the pause when the event resumes (shift_schedule), so screens show the time it had left, frozen.

create or replace function public.event_status(p_event uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_phase public.phases;
  v_open public.rounds;
  v_next public.rounds;
begin
  if not (app.sees_all_events() or app.my_event_id() = p_event) then
    raise exception 'no such event' using errcode = '42501';
  end if;
  select * into v_event from public.events where id = p_event;
  if v_event.id is null then
    raise exception 'no such event' using errcode = '42501';
  end if;
  select * into v_phase from public.phases where event_id = p_event and code = v_event.current_phase;
  if v_event.paused then
    select r.* into v_open from public.rounds r
     where r.event_id = p_event and r.status = 'OPEN' and r.phase = v_event.current_phase order by r.number limit 1;
  else
    v_open := app.open_round(p_event);
  end if;
  select * into v_next from public.rounds
   where event_id = p_event and status = 'SCHEDULED' and phase = v_event.current_phase order by number limit 1;
  return jsonb_build_object(
    'phase', v_event.current_phase,
    'next_phase', app.phase_after(v_event.current_phase),
    'gate', app.gate_blocker(p_event),
    'paused', v_event.paused,
    'paused_at', v_event.paused_at,
    'auto_advance', v_event.auto_advance,
    'trading', app.trading_state(p_event),
    'phase_started_at', v_event.phase_started_at,
    'phase_ends_at', v_phase.ends_at,
    'open_round', case when v_open.id is null then null else jsonb_build_object('number', v_open.number, 'closes_at', v_open.closes_at) end,
    'next_round', case when v_next.id is null then null else jsonb_build_object('number', v_next.number, 'opens_at', v_next.opens_at) end,
    'drawn', v_event.drawn_at is not null,
    'server_time', now());
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261014000018', 'paused_status') on conflict (version) do nothing;
commit;

-- ========== 20261014000019_appeal_price_kind.sql ==========
begin;
-- A technical appeal applied after release (Phase 6, PLAN decision 19) records the price change it makes as its own
-- kind of price row. A new enum value cannot be used in the transaction that adds it, so it has a migration of its own.

alter type public.price_kind add value if not exists 'APPEAL';
insert into supabase_migrations.schema_migrations (version, name) values ('20261014000019', 'appeal_price_kind') on conflict (version) do nothing;
commit;

-- ========== 20261014000020_judge_pipeline.sql ==========
begin;
-- The AI judge (Phase 6): the run queue that judge workers drain, sealing as soon as a submission's runs are complete,
-- the backup-model switch, retries, technical re-runs and appeals (PLAN decision 19), and calibration runs.
-- docs/JUDGE.md is the contract with the worker (apps/web/lib/judge).

-- ───────────────────────────── Queue ─────────────────────────────

alter table public.judge_runs
  add column not_before timestamptz,                                     -- sent back to the queue: not claimed before
  add column slot text check (slot in ('PRIMARY', 'BACKUP'));            -- the model slot of its last claim

-- One row per submission once a worker has stripped and logged its lines aimed at the judge (also when there were
-- none), so they are logged once however many runs of it are in flight.
create table public.judge_injection_checks (
  submission_id uuid primary key references public.submissions (id) on delete cascade,
  event_id uuid not null references public.events (id) on delete cascade,
  hits integer not null check (hits >= 0),
  checked_at timestamptz not null default now()
);

-- A technical re-run of one company's submission: a new generation of runs 1–3. Before release the new score is
-- sealed as soon as its runs are done (APPLIED). After release (PLAN and FLASH) it is an appeal: the new score waits
-- (READY) until an organiser applies or dismisses it.
create table public.appeals (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  type public.submission_type not null,
  submission_id uuid not null references public.submissions (id) on delete cascade,
  generation smallint not null,
  after_release boolean not null,
  reason text not null check (length(reason) between 5 and 1000),
  status text not null default 'JUDGING' check (status in ('JUDGING', 'READY', 'APPLIED', 'DISMISSED')),
  requested_by uuid,
  requested_at timestamptz not null default now(),
  old_score jsonb,
  new_score jsonb,
  ready_at timestamptz,
  decided_by uuid,
  decided_at timestamptz,
  note text,
  effects jsonb,
  check (not after_release or type <> 'PITCH')
);
create unique index appeals_open_uq on public.appeals (company_id, type) where status in ('JUDGING', 'READY');
create index appeals_event_idx on public.appeals (event_id, requested_at desc);

-- Calibration (before the event): the sample pitches of prompts/calibration/pitches.json, judged like real pitches
-- (3 runs, 5 when they spread more than 10) but never sealed. Each start is a new batch.
create table public.calibration_samples (
  event_id uuid not null references public.events (id) on delete cascade,
  batch smallint not null check (batch > 0),
  sample_no smallint not null check (sample_no between 1 and 20),
  title text not null,
  expected_min smallint not null check (expected_min between 0 and 100),
  expected_max smallint not null check (expected_max between 0 and 100),
  company_name text not null,
  ticker text not null,
  body_text text not null,
  created_by uuid,
  created_at timestamptz not null default now(),
  primary key (event_id, batch, sample_no),
  check (expected_min <= expected_max)
);

create table public.calibration_runs (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  batch smallint not null,
  sample_no smallint not null,
  run_no smallint not null check (run_no between 1 and 5),
  status public.judge_run_status not null default 'QUEUED',
  attempts smallint not null default 0,
  locked_at timestamptz,
  not_before timestamptz,
  slot text check (slot in ('PRIMARY', 'BACKUP')),
  model text,
  prompt_sha text,
  request_text text,
  raw_response text,
  breakdown jsonb,
  total smallint check (total between 0 and 100),
  rationale text,
  error text,
  latency_ms integer,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (event_id, batch, sample_no, run_no),
  foreign key (event_id, batch, sample_no) references public.calibration_samples (event_id, batch, sample_no) on delete cascade
);
create index calibration_runs_status_idx on public.calibration_runs (event_id, status);

-- Staff read everything here; nothing is written except through the functions below.
grant select on public.judge_injection_checks, public.appeals, public.calibration_samples, public.calibration_runs to authenticated;
alter table public.judge_injection_checks enable row level security;
alter table public.appeals enable row level security;
alter table public.calibration_samples enable row level security;
alter table public.calibration_runs enable row level security;
create policy judge_injection_checks_read on public.judge_injection_checks for select to authenticated using ((select app.is_staff()));
create policy appeals_read on public.appeals for select to authenticated using ((select app.is_staff()));
create policy calibration_samples_read on public.calibration_samples for select to authenticated using ((select app.is_staff()));
create policy calibration_runs_read on public.calibration_runs for select to authenticated using ((select app.is_staff()));
create trigger audit after insert or update or delete on public.appeals for each row execute function app.audit_row();

-- ───────────────────────────── Shared rules ─────────────────────────────

-- How long a run sent back to the queue waits: what the API asked for (1 s to 2 min), else 5 s × 2^attempts, at most
-- 2 minutes.
create or replace function app.judge_backoff(p_attempts integer, p_retry_after_ms numeric)
returns interval
language sql immutable
as $$
  select make_interval(secs => case
    when p_retry_after_ms > 0 then least(greatest(p_retry_after_ms, 1000), 120000) / 1000.0
    else least(5 * power(2, greatest(coalesce(p_attempts, 0), 0)), 120) end)
$$;

-- Runs of one submission (or one calibration sample) are reported one at a time, so the report that completes a
-- generation always sees the others.
create or replace function app.lock_judging(p_key text)
returns void
language sql
as $$
  select pg_advisory_xact_lock(hashtextextended('judge:' || p_key, 0))
$$;

-- What a worker's result says, checked: {"valid": bool, "total": int} for an ok result. The worker validates too
-- (and asks the model again); this is the database's own check before a run counts.
create or replace function app.judge_output_valid(p_type public.submission_type, p_result jsonb)
returns boolean
language plpgsql immutable
as $$
declare
  v_total numeric;
begin
  if jsonb_typeof(p_result -> 'total') is distinct from 'number' or jsonb_typeof(p_result -> 'rationale') is distinct from 'string'
     or jsonb_typeof(p_result -> 'model') is distinct from 'string' or btrim(p_result ->> 'model') = '' then
    return false;
  end if;
  v_total := (p_result ->> 'total')::numeric;
  return v_total = trunc(v_total) and v_total between 0 and 100
     and app.judge_run_valid(p_type, p_result -> 'breakdown', v_total::int, p_result ->> 'rationale');
end
$$;

-- The score that a generation of runs gives, by the rule of the brief: 3 runs, or 5 when the first 3 spread more
-- than 10 points; the median; the plan cap when the deal was not signed by 03:00; the injection penalty; the tier.
-- {"state": "INCOMPLETE" | "NEEDS_EXTRA" | "COMPLETE", "runs", and when COMPLETE: "submission_id", "generation",
-- "run_totals", "median", "penalty", "capped", "final", "tier_bp", "breakdown", "rationale"}. The published breakdown
-- and rationale are those of the first run whose total is the median.
create or replace function app.score_from_runs(p_company uuid, p_type public.submission_type, p_sub uuid, p_gen smallint)
returns jsonb
language plpgsql stable
as $$
declare
  v_runs public.judge_runs[];
  v_nos int[];
  v_totals int[];
  v_run public.judge_runs;
  v_rep public.judge_runs;
  v_median int;
  v_penalty int;
  v_final jsonb;
begin
  select array_agg(j order by j.run_no) into v_runs
    from public.judge_runs j where j.submission_id = p_sub and j.generation = p_gen and j.status = 'DONE';
  v_runs := coalesce(v_runs, '{}');
  v_nos := array(select r.run_no::int from unnest(v_runs) r order by r.run_no);
  v_totals := array(select r.total::int from unnest(v_runs) r order by r.run_no);
  if v_nos = array[1, 2, 3] and app.needs_extra_runs(v_totals) then
    return jsonb_build_object('state', 'NEEDS_EXTRA', 'runs', 3);
  end if;
  if v_nos not in (array[1, 2, 3], array[1, 2, 3, 4, 5]) then
    return jsonb_build_object('state', 'INCOMPLETE', 'runs', cardinality(v_nos));
  end if;
  foreach v_run in array v_runs loop
    if not app.judge_run_valid(p_type, v_run.breakdown, v_run.total, v_run.rationale) then
      raise exception 'judge run % of company % does not fit the rubric', v_run.run_no, p_company;
    end if;
  end loop;
  v_median := app.median_score(v_totals);
  select r.* into v_rep from unnest(v_runs) r where r.total = v_median order by r.run_no limit 1;
  v_penalty := app.injection_penalty(p_type, app.offended(p_company, 'PITCH'), app.offended(p_company, 'PLAN'), app.offended(p_company, 'FLASH'));
  v_final := app.final_score(p_type, v_median, app.deal_signed_in_time(p_company), v_penalty);
  return jsonb_build_object(
    'state', 'COMPLETE', 'runs', cardinality(v_totals), 'submission_id', p_sub, 'generation', p_gen,
    'run_totals', to_jsonb(v_totals), 'median', v_median, 'penalty', v_penalty, 'capped', (v_final ->> 'capped')::boolean,
    'final', (v_final ->> 'final')::int, 'tier_bp', app.tier_bp(p_type, (v_final ->> 'final')::int),
    'breakdown', v_rep.breakdown, 'rationale', v_rep.rationale);
end
$$;

-- Writes a complete score (from app.score_from_runs) as SEALED.
create or replace function app.seal_from(p_event uuid, p_company uuid, p_type public.submission_type, p_s jsonb)
returns void
language sql
as $$
  insert into public.scores (event_id, company_id, type, submission_id, generation, status, run_totals, median, missing, late,
                             capped, penalty, final_score, tier_bp, breakdown, rationale, updated_at)
  values (p_event, p_company, p_type, (p_s ->> 'submission_id')::uuid, (p_s ->> 'generation')::smallint, 'SEALED',
          array(select x::smallint from jsonb_array_elements_text(p_s -> 'run_totals') x), (p_s ->> 'median')::smallint, false, false,
          (p_s ->> 'capped')::boolean, (p_s ->> 'penalty')::smallint, (p_s ->> 'final')::smallint, (p_s ->> 'tier_bp')::int,
          p_s -> 'breakdown', p_s ->> 'rationale', now())
  on conflict (company_id, type) do update
    set submission_id = excluded.submission_id, generation = excluded.generation, status = 'SEALED',
        run_totals = excluded.run_totals, median = excluded.median, missing = false, late = false, capped = excluded.capped,
        penalty = excluded.penalty, final_score = excluded.final_score, tier_bp = excluded.tier_bp,
        breakdown = excluded.breakdown, rationale = excluded.rationale, updated_at = now()
$$;

-- seal_score keeps its contract (Phase 2), now through the shared rule.
create or replace function public.seal_score(p_company uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company public.companies;
  v_sub public.submissions;
  v_existing public.scores;
  v_gen smallint;
  v_s jsonb;
begin
  if not app.is_system() then
    raise exception 'scores are sealed by the judge worker' using errcode = '42501';
  end if;
  select * into v_company from public.companies where id = p_company and squad_id is not null for no key update;
  if v_company.id is null then
    raise exception 'no such company';
  end if;
  if not app.scoring_closed(v_company.event_id, p_type) then
    return app.fail('NOT_READY', format('%s scores are sealed after the %s deadline.', p_type,
                                        case when p_type = 'PLAN' then 'plan and deal' else lower(p_type::text) end));
  end if;
  v_sub := app.current_submission(p_company, p_type);
  if v_sub.id is null then
    return app.fail('NO_SUBMISSION', 'This company has no on-time submission; seal_missing_scores gives it 0.');
  end if;
  select * into v_existing from public.scores where company_id = p_company and type = p_type for no key update;
  if v_existing.status = 'RELEASED' then
    return app.fail('ALREADY_RELEASED', 'This score has been released.');
  end if;
  select max(generation) into v_gen from public.judge_runs where submission_id = v_sub.id;
  v_s := app.score_from_runs(p_company, p_type, v_sub.id, v_gen);
  if v_s ->> 'state' <> 'COMPLETE' then
    return app.fail('RUNS_INCOMPLETE', 'The judge needs 3 runs within 10 points, or 5 runs.',
                    jsonb_build_object('runs', (v_s ->> 'runs')::int));
  end if;
  perform app.seal_from(v_company.event_id, p_company, p_type, v_s);
  return app.ok(jsonb_build_object('final', (v_s ->> 'final')::int, 'median', (v_s ->> 'median')::int,
                                   'penalty', (v_s ->> 'penalty')::int, 'capped', (v_s ->> 'capped')::boolean,
                                   'runs', (v_s ->> 'runs')::int));
end
$$;

-- ───────────────────────────── Starting and steering ─────────────────────────────

-- After a type's deadline: runs 1–3 for every company's current submission that has no runs yet.
create or replace function public.start_judging(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_queued int;
  v_companies int;
begin
  perform app.require_organiser();
  perform 1 from public.events where id = p_event for no key update;
  if not found then
    raise exception 'no such event';
  end if;
  if not app.scoring_closed(p_event, p_type) then
    return app.fail('NOT_READY', format('%s judging starts after the %s deadline.', initcap(p_type::text),
                                        case when p_type = 'PLAN' then 'plan and deal' else lower(p_type::text) end));
  end if;
  if app.score_released(p_event, p_type) then
    return app.fail('ALREADY_RELEASED', 'These scores have already been released.');
  end if;
  with subs as (
    select s.id, s.company_id from public.submissions s join public.companies c on c.id = s.company_id
     where s.event_id = p_event and s.type = p_type and s.superseded_at is null and c.squad_id is not null
       and not exists (select 1 from public.judge_runs j where j.submission_id = s.id)
  ), ins as (
    insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
    select p_event, s.id, s.company_id, p_type, 1, n from subs s cross join generate_series(1, 3) n
    returning submission_id
  )
  select count(*), count(distinct submission_id) into v_queued, v_companies from ins;
  perform app.broadcast_staff(p_event, 'judge');
  return app.ok(jsonb_build_object('queued', v_queued, 'companies', v_companies));
end
$$;

-- The model slot for runs claimed from now on (the worker maps PRIMARY / BACKUP to JUDGE_MODEL / JUDGE_BACKUP_MODEL).
create or replace function public.set_judge_model(p_event uuid, p_slot text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  if p_slot is null or p_slot not in ('PRIMARY', 'BACKUP') then
    raise exception 'the model slot is PRIMARY or BACKUP';
  end if;
  update public.events set judge_model_slot = p_slot where id = p_event and judge_model_slot <> p_slot;
  if not found and not exists (select 1 from public.events where id = p_event) then
    raise exception 'no such event';
  end if;
  perform app.broadcast_staff(p_event, 'judge');
  return app.ok(jsonb_build_object('slot', p_slot));
end
$$;

-- FAILED runs of a type (of each submission's latest generation, unless its appeal was dismissed) go back to the
-- queue with fresh attempts.
create or replace function public.retry_failed_runs(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  n int;
begin
  perform app.require_organiser();
  update public.judge_runs j
     set status = 'QUEUED', attempts = 0, not_before = null, locked_at = null, finished_at = null
   where j.event_id = p_event and j.type = p_type and j.status = 'FAILED'
     and j.generation = (select max(x.generation) from public.judge_runs x where x.submission_id = j.submission_id)
     and j.submission_id = (app.current_submission(j.company_id, j.type)).id
     and not exists (select 1 from public.appeals a
                      where a.submission_id = j.submission_id and a.generation = j.generation and a.status = 'DISMISSED');
  get diagnostics n = row_count;
  perform app.broadcast_staff(p_event, 'judge');
  return app.ok(jsonb_build_object('retried', n));
end
$$;

-- A technical re-run of one company's submission (a new generation of runs 1–3), with the reason. Before release the
-- score goes back to SCORING and is sealed again when the runs are done. After release (PLAN and FLASH; a pitch score
-- has set the IPO price and the IPO is allocated) it is an appeal whose new score waits for apply_appeal.
create or replace function public.rerun_judging(p_company uuid, p_type public.submission_type, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company public.companies;
  v_sub public.submissions;
  v_score public.scores;
  v_gen smallint;
  v_appeal uuid;
begin
  perform app.require_organiser();
  if length(btrim(coalesce(p_reason, ''))) < 5 then
    raise exception 'give a reason (at least 5 characters)';
  end if;
  select * into v_company from public.companies where id = p_company and squad_id is not null;
  if v_company.id is null then
    raise exception 'no such company';
  end if;
  perform 1 from public.events where id = v_company.event_id for no key update;
  if (select current_phase from public.events where id = v_company.event_id) >= 'AWARDS' then
    return app.fail('TOO_LATE', 'Appeals are decided before the awards.');
  end if;
  if not app.scoring_closed(v_company.event_id, p_type) then
    return app.fail('NOT_READY', 'A submission is judged after its deadline.');
  end if;
  v_sub := app.current_submission(p_company, p_type);
  if v_sub.id is null then
    return app.fail('NO_SUBMISSION', 'This company has no on-time submission to judge again.');
  end if;
  perform app.lock_judging(v_sub.id::text);
  if exists (select 1 from public.judge_runs where submission_id = v_sub.id and status in ('QUEUED', 'RUNNING')) then
    return app.fail('IN_PROGRESS', 'The judge is still working on this submission; wait for its runs to finish.');
  end if;
  select * into v_score from public.scores where company_id = p_company and type = p_type for no key update;
  if v_score.status = 'RELEASED' and p_type = 'PITCH' then
    return app.fail('PITCH_RELEASED', 'A released pitch score has set the IPO price and the IPO is allocated; it cannot be judged again.');
  end if;
  if exists (select 1 from public.appeals where company_id = p_company and type = p_type and status = 'READY') then
    return app.fail('APPEAL_OPEN', 'An appeal of this score has a new score waiting: apply or dismiss it first.');
  end if;
  -- An earlier re-run whose runs failed is replaced by this one.
  update public.appeals set status = 'DISMISSED', decided_by = auth.uid(), decided_at = now(), note = 'Replaced by a new re-run.'
   where company_id = p_company and type = p_type and status = 'JUDGING';

  select coalesce(max(generation), 0) + 1 into v_gen from public.judge_runs where submission_id = v_sub.id;
  insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
  select v_company.event_id, v_sub.id, p_company, p_type, v_gen, n from generate_series(1, 3) n;
  insert into public.appeals (event_id, company_id, type, submission_id, generation, after_release, reason, requested_by, old_score)
  values (v_company.event_id, p_company, p_type, v_sub.id, v_gen, coalesce(v_score.status = 'RELEASED', false), btrim(p_reason), auth.uid(),
          case when v_score.id is not null then jsonb_build_object(
            'final', v_score.final_score, 'median', v_score.median, 'tier_bp', v_score.tier_bp, 'penalty', v_score.penalty,
            'capped', v_score.capped, 'run_totals', to_jsonb(v_score.run_totals), 'generation', v_score.generation,
            'status', v_score.status) end)
  returning id into v_appeal;
  if v_score.id is not null and v_score.status <> 'RELEASED' then
    update public.scores set status = 'SCORING', updated_at = now() where id = v_score.id;
  end if;
  perform app.broadcast_staff(v_company.event_id, 'judge');
  return app.ok(jsonb_build_object('appeal_id', v_appeal, 'generation', v_gen, 'after_release', coalesce(v_score.status = 'RELEASED', false)));
end
$$;

-- ───────────────────────────── The worker's side (service role) ─────────────────────────────

-- Up to p_limit runs: QUEUED and due, or RUNNING whose worker has not reported for 3 minutes. Each is marked
-- RUNNING with one more attempt and the event's current model slot.
create or replace function public.claim_judge_runs(p_event uuid, p_limit integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_slot text;
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'judge runs are claimed by the judge worker' using errcode = '42501';
  end if;
  select judge_model_slot into v_slot from public.events where id = p_event;
  if v_slot is null then
    raise exception 'no such event';
  end if;
  -- A run whose worker went silent on its fifth attempt is not tried again (an organiser can retry it).
  update public.judge_runs j
     set status = 'FAILED', locked_at = null, finished_at = now(),
         error = left(coalesce(j.error || ' · ', '') || 'no report from the worker (attempt ' || j.attempts || ')', 2000)
   where j.id in (select id from public.judge_runs
                   where event_id = p_event and status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts >= 5
                   for update skip locked);
  with c as (
    select id from public.judge_runs
     where event_id = p_event
       and ((status = 'QUEUED' and (not_before is null or not_before <= now()))
            or (status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts < 5))
     order by created_at, submission_id, run_no
     limit greatest(least(coalesce(p_limit, 0), 50), 0)
     for update skip locked
  ), u as (
    update public.judge_runs j
       set status = 'RUNNING', attempts = j.attempts + 1, locked_at = now(), not_before = null, slot = v_slot
      from c where j.id = c.id
    returning j.id, j.submission_id, j.company_id, j.type, j.generation, j.run_no, j.attempts, j.slot, j.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'run_id', id, 'submission_id', submission_id, 'company_id', company_id, 'type', type, 'generation', generation,
           'run_no', run_no, 'attempts', attempts, 'slot', slot) order by created_at, submission_id, run_no), '[]'::jsonb)
    into v_out from u;
  return v_out;
end
$$;

-- Everything a worker needs to build one run's request: the submission, the names to replace with the ticker (the
-- company and the squad's three teams and their members), and the context (PLAN: the pitch card, the crisis card and
-- the deal; FLASH: the published flash bulletin).
create or replace function public.judge_input(p_run uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_run public.judge_runs;
  v_sub public.submissions;
  v_company public.companies;
  v_squad public.squads;
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'judge input is read by the judge worker' using errcode = '42501';
  end if;
  select * into v_run from public.judge_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such judge run';
  end if;
  select * into v_sub from public.submissions where id = v_run.submission_id;
  select * into v_company from public.companies where id = v_run.company_id;
  select * into v_squad from public.squads where id = v_company.squad_id;
  v_out := jsonb_build_object(
    'run_id', v_run.id, 'type', v_run.type, 'ticker', v_company.ticker, 'company_name', v_company.name,
    'names', coalesce((
      select jsonb_agg(distinct x.name) from (
        select v_company.name as name
        union all select t.name from public.teams t
         where t.id in (v_squad.product_team_id, v_squad.consulting_team_id, v_squad.finance_team_id)
        union all select m.full_name from public.members m
         where m.team_id in (v_squad.product_team_id, v_squad.consulting_team_id, v_squad.finance_team_id)) x
       where x.name is not null and btrim(x.name) <> ''), '[]'::jsonb),
    'member_names', coalesce((
      select jsonb_agg(distinct m.full_name) from public.members m
       where m.team_id in (v_squad.product_team_id, v_squad.consulting_team_id, v_squad.finance_team_id)
         and btrim(m.full_name) <> ''), '[]'::jsonb),
    'submission_id', v_sub.id, 'submission_text', v_sub.body_text,
    'injections_recorded', exists (select 1 from public.judge_injection_checks k where k.submission_id = v_sub.id)
                           or exists (select 1 from public.injection_logs l where l.submission_id = v_sub.id));
  if v_run.type = 'PLAN' then
    v_out := v_out || jsonb_build_object(
      'pitch_text', (app.current_submission(v_company.id, 'PITCH')).body_text,
      'crisis_card', (select jsonb_build_object('category', k.category, 'title', k.title, 'body', k.body)
                        from public.crisis_cards k where k.id = v_company.crisis_card_id),
      'deal', coalesce((
        select jsonb_build_object('signed', coalesce(app.deal_signed_in_time(v_company.id), false), 'executed_at', d.executed_at,
                                  'amount_cents', d.amount_cents, 'price_cents', d.price_cents, 'shares', d.shares,
                                  'post_crisis_price_cents', v_company.post_crisis_price,
                                  'deadline', app.deadline(v_company.event_id, 'DEAL'))
          from public.deals d where d.company_id = v_company.id),
        jsonb_build_object('signed', false, 'executed_at', null, 'amount_cents', null, 'price_cents', null, 'shares', null,
                           'post_crisis_price_cents', v_company.post_crisis_price,
                           'deadline', app.deadline(v_company.event_id, 'DEAL'))));
  elsif v_run.type = 'FLASH' then
    v_out := v_out || jsonb_build_object('bulletin', (
      select jsonb_build_object('title', b.title, 'body', b.body) from public.bulletins b
       where b.event_id = v_company.event_id and b.kind = 'FLASH' and b.published_at is not null
       order by b.published_at desc limit 1));
  end if;
  return v_out;
end
$$;

-- The lines a worker stripped from a submission (each {line, pattern}), logged once per submission: the first report
-- counts, later ones (parallel runs of the same submission) change nothing.
create or replace function public.record_injections(p_submission uuid, p_hits jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_sub public.submissions;
  n int;
begin
  if not app.is_system() then
    raise exception 'injections are recorded by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_hits) is distinct from 'array' or jsonb_array_length(p_hits) > 200
     or exists (select 1 from jsonb_array_elements(p_hits) h
                 where jsonb_typeof(h -> 'line') is distinct from 'string' or jsonb_typeof(h -> 'pattern') is distinct from 'string') then
    raise exception 'hits are an array of {line, pattern} strings (at most 200)';
  end if;
  select * into v_sub from public.submissions where id = p_submission;
  if v_sub.id is null then
    raise exception 'no such submission';
  end if;
  perform app.lock_judging(v_sub.id::text);
  if exists (select 1 from public.judge_injection_checks where submission_id = v_sub.id) then
    return app.ok(jsonb_build_object('recorded', false));
  end if;
  -- Logged by hand before (a test or a repair): keep those, and only mark the submission as checked.
  if not exists (select 1 from public.injection_logs where submission_id = v_sub.id) then
    insert into public.injection_logs (event_id, submission_id, squad_id, company_id, type, line, pattern)
    select v_sub.event_id, v_sub.id, v_sub.squad_id, v_sub.company_id, v_sub.type, left(h ->> 'line', 1000), left(h ->> 'pattern', 100)
      from jsonb_array_elements(p_hits) h;
  end if;
  select count(*) into n from public.injection_logs where submission_id = v_sub.id;
  insert into public.judge_injection_checks (submission_id, event_id, hits) values (v_sub.id, v_sub.event_id, n);
  return app.ok(jsonb_build_object('recorded', true, 'hits', n));
end
$$;

-- A worker's report of one run. Ok: the output is checked again here, the run is DONE, runs 4–5 are queued when the
-- first 3 spread more than 10 points, and a complete generation is sealed (before release) or makes its appeal READY
-- (after release). Not ok: a retryable error goes back to the queue with a backoff until the fifth attempt; anything
-- else fails the run. A report for a run that is no longer in flight (DONE or FAILED), or for an earlier claim of it
-- (result.attempt), changes nothing.
create or replace function public.finish_judge_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.judge_runs;
  v_score public.scores;
  v_s jsonb;
  v_status public.judge_run_status;
  v_retry boolean;
  v_out jsonb := '{}'::jsonb;
begin
  if not app.is_system() then
    raise exception 'judge runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.judge_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such judge run';
  end if;
  perform app.lock_judging(v_run.submission_id::text);
  select * into v_run from public.judge_runs where id = p_run for no key update;
  if v_run.status not in ('QUEUED', 'RUNNING') then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  -- The claim it answers ("attempt", as claimed): a worker whose lease ran out, so that the run was claimed again (or
  -- retried by an organiser), no longer holds it.
  if jsonb_typeof(p_result -> 'attempt') = 'number' and (p_result ->> 'attempt')::numeric <> v_run.attempts then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;

  if p_result -> 'ok' = 'true'::jsonb then
    if not exists (select 1 from public.judge_injection_checks where submission_id = v_run.submission_id)
       and not exists (select 1 from public.injection_logs where submission_id = v_run.submission_id) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The worker did not record the injection check of this submission.');
    elsif not app.judge_output_valid(v_run.type, p_result) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    else
      v_status := 'DONE';
    end if;
  else
    v_retry := p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5;
    v_status := case when v_retry then 'QUEUED' else 'FAILED' end;
  end if;

  update public.judge_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);

  -- The latest generation of the current submission decides the score.
  if v_status = 'DONE'
     and v_run.generation = (select max(generation) from public.judge_runs where submission_id = v_run.submission_id)
     and (app.current_submission(v_run.company_id, v_run.type)).id = v_run.submission_id then
    v_s := app.score_from_runs(v_run.company_id, v_run.type, v_run.submission_id, v_run.generation);
    if v_s ->> 'state' = 'NEEDS_EXTRA' then
      insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
      select v_run.event_id, v_run.submission_id, v_run.company_id, v_run.type, v_run.generation, n from generate_series(4, 5) n
      on conflict (submission_id, generation, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    elsif v_s ->> 'state' = 'COMPLETE' then
      select * into v_score from public.scores where company_id = v_run.company_id and type = v_run.type for no key update;
      if v_score.status = 'RELEASED' then
        update public.appeals set status = 'READY', new_score = v_s, ready_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        if found then
          v_out := v_out || jsonb_build_object('appeal_ready', true);
          perform app.broadcast_staff(v_run.event_id, 'judge');
        end if;
      elsif app.scoring_closed(v_run.event_id, v_run.type) then
        perform app.seal_from(v_run.event_id, v_run.company_id, v_run.type, v_s);
        update public.appeals set status = 'APPLIED', new_score = v_s, ready_at = now(), decided_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        v_out := v_out || jsonb_build_object('sealed', jsonb_build_object(
          'final', (v_s ->> 'final')::int, 'median', (v_s ->> 'median')::int, 'runs', (v_s ->> 'runs')::int));
        perform app.broadcast_staff(v_run.event_id, 'judge');
      end if;
    end if;
  elsif v_status = 'FAILED' then
    perform app.broadcast_staff(v_run.event_id, 'judge');
  end if;
  return app.ok(v_out);
end
$$;

-- ───────────────────────────── Appeals ─────────────────────────────

-- Applies an appeal's new score to a released PLAN or FLASH score (PLAN decision 19): the score and its tier, the AI
-- price (the AI price before the plan tier with the released tiers applied again), and once the market has closed the
-- closing price, what the shorts covered at the close pay, consultant call 3, and once settled the plan bonus, the
-- results and the rankings. The market price history that has already happened is not rewritten; the change is
-- recorded as an APPEAL price row. Collusion flags are not generated again (the fairness officer sees the new score).
create or replace function public.apply_appeal(p_appeal uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_a public.appeals;
  v_event public.events;
  v_c public.companies;
  v_score public.scores;
  v_s jsonb;
  v_squad public.squads;
  v_plan_old int;
  v_flash_old int;
  v_plan_new int;
  v_flash_new int;
  v_flash_released boolean;
  v_base int;
  v_ai_check int;
  v_ai_new int;
  v_close_new int;
  v_delta int := 0;
  v_txn uuid := gen_random_uuid();
  v_cover bigint := 0;
  v_bonus bigint := 0;
  v_calls jsonb := '[]'::jsonb;
  v_effects jsonb;
begin
  perform app.require_organiser();
  select * into v_a from public.appeals where id = p_appeal;
  if v_a.id is null then
    raise exception 'no such appeal';
  end if;
  select * into v_event from public.events where id = v_a.event_id for no key update;
  perform app.lock_judging(v_a.submission_id::text);
  select * into v_a from public.appeals where id = p_appeal for no key update;
  if v_a.status <> 'READY' or not v_a.after_release then
    return app.fail('NOT_READY', 'This appeal has no new score waiting to be applied.');
  end if;
  if v_event.current_phase >= 'AWARDS' then
    return app.fail('TOO_LATE', 'Appeals are decided before the awards.');
  end if;
  select * into v_c from public.companies where id = v_a.company_id for no key update;
  select * into v_score from public.scores where company_id = v_a.company_id and type = v_a.type for no key update;
  if v_score.status is distinct from 'RELEASED' or v_score.submission_id is distinct from v_a.submission_id then
    return app.fail('STALE', 'The released score no longer matches this appeal.');
  end if;
  v_s := app.score_from_runs(v_a.company_id, v_a.type, v_a.submission_id, v_a.generation);
  if v_s ->> 'state' <> 'COMPLETE' then
    raise exception 'the appeal''s runs are not complete';
  end if;

  -- The AI price before the plan tier never changes; the released tiers are applied to it again. The old tiers must
  -- reproduce today's AI price (nothing else moves it), so the new one differs only by this score.
  select ai_before into v_base from public.round_prices where company_id = v_c.id and kind = 'PLAN_TIER';
  if v_base is null then
    raise exception 'no plan tier is recorded for %', v_c.ticker;
  end if;
  v_flash_released := exists (select 1 from public.scores where company_id = v_c.id and type = 'FLASH' and status = 'RELEASED');
  v_plan_old := (select tier_bp from public.scores where company_id = v_c.id and type = 'PLAN');
  v_flash_old := (select tier_bp from public.scores where company_id = v_c.id and type = 'FLASH');
  v_plan_new := case when v_a.type = 'PLAN' then (v_s ->> 'tier_bp')::int else v_plan_old end;
  v_flash_new := case when v_a.type = 'FLASH' then (v_s ->> 'tier_bp')::int else v_flash_old end;
  v_ai_check := app.apply_tier(v_base, v_plan_old);
  v_ai_new := app.apply_tier(v_base, v_plan_new);
  if v_flash_released then
    v_ai_check := app.apply_tier(v_ai_check, v_flash_old);
    v_ai_new := app.apply_tier(v_ai_new, v_flash_new);
  end if;
  if v_ai_check is distinct from v_c.ai_price then
    raise exception 'the AI price of % (%) does not follow from its tiers (%)', v_c.ticker, v_c.ai_price, v_ai_check;
  end if;
  if v_c.closing_price is not null then
    v_close_new := app.avg_half_up(v_c.closing_market_price, v_ai_new);
    v_delta := v_close_new - v_c.closing_price;
  end if;

  -- The score (its release time stays: the verdicts were shown when they were).
  update public.scores
     set generation = v_a.generation, run_totals = array(select x::smallint from jsonb_array_elements_text(v_s -> 'run_totals') x),
         median = (v_s ->> 'median')::smallint, capped = (v_s ->> 'capped')::boolean, penalty = (v_s ->> 'penalty')::smallint,
         final_score = (v_s ->> 'final')::smallint, tier_bp = (v_s ->> 'tier_bp')::int, breakdown = v_s -> 'breakdown',
         rationale = v_s ->> 'rationale', updated_at = now()
   where id = v_score.id;

  perform set_config('app.price_writer', 'APPEAL', true);
  update public.companies set ai_price = v_ai_new, closing_price = coalesce(v_close_new, closing_price) where id = v_c.id;
  insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after, tier_bp)
  values (v_c.event_id, v_c.id, 'APPEAL', coalesce(v_c.closing_price, v_c.market_price), coalesce(v_close_new, v_c.market_price),
          v_c.ai_price, v_ai_new, (v_s ->> 'tier_bp')::int);

  -- Shorts covered at the close pay the new closing price for the shares they covered.
  if v_delta <> 0 then
    create temporary table if not exists _appeal_cover (team_id uuid, qty bigint) on commit drop;
    truncate _appeal_cover;
    insert into _appeal_cover
    select team_id, sum(share_delta)::bigint from public.ledger_entries
     where company_id = v_c.id and kind = 'SHORT_CLOSE' and team_id is not null
     group by team_id having sum(share_delta) <> 0;
    select coalesce(sum(qty * v_delta), 0) into v_cover from _appeal_cover;
    if v_cover <> 0 then
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, cash_delta_cents, share_delta, price_cents, memo)
      select v_c.event_id, v_txn, 'SHORT_CLOSE', team_id, v_c.id, 'SHORT', -(qty * v_delta), 0, v_close_new,
             'Technical appeal: shorts covered at the new closing price'
        from _appeal_cover;
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, share_delta, price_cents, memo)
      values (v_c.event_id, v_txn, 'SHORT_CLOSE', null, v_c.id, v_cover, 0, v_close_new, 'Technical appeal: shorts covered at the new closing price (exchange)');
      update public.teams t set cash_cents = t.cash_cents - x.qty * v_delta from _appeal_cover x where t.id = x.team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents + v_cover where id = v_c.event_id;
    end if;
  end if;

  -- Consultant call 3 compares the price after the flash tier with the closing price.
  if v_close_new is not null then
    create temporary table if not exists _appeal_calls (id uuid, team_id uuid, earnings bigint) on commit drop;
    truncate _appeal_calls;
    insert into _appeal_calls select id, consultant_team_id, earnings_cents from public.calls where company_id = v_c.id and call_no = 3;
    perform app.judge_calls(v_c.event_id, 3);
    select coalesce(jsonb_agg(jsonb_build_object('team_id', x.team_id, 'cents', k.earnings_cents - x.earnings)), '[]'::jsonb) into v_calls
      from _appeal_calls x join public.calls k on k.id = x.id where k.earnings_cents is distinct from x.earnings;
    -- Call earnings were paid at settlement: pay or take back the difference.
    if v_event.settled_at is not null and jsonb_array_length(v_calls) > 0 then
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, memo)
      select v_c.event_id, v_txn, 'CALL_EARNINGS', (x ->> 'team_id')::uuid, v_c.id, (x ->> 'cents')::bigint,
             'Technical appeal: call 3 judged at the new closing price'
        from jsonb_array_elements(v_calls) x;
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, memo)
      select v_c.event_id, v_txn, 'CALL_EARNINGS', null, v_c.id, -sum((x ->> 'cents')::bigint), 'Paid by the exchange'
        from jsonb_array_elements(v_calls) x;
      update public.teams t set cash_cents = t.cash_cents + y.cents
        from (select (x ->> 'team_id')::uuid as team_id, sum((x ->> 'cents')::bigint) as cents
                from jsonb_array_elements(v_calls) x group by 1) y where t.id = y.team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents
             - (select sum((x ->> 'cents')::bigint) from jsonb_array_elements(v_calls) x) where id = v_c.event_id;
    end if;
  end if;

  -- The plan bonus was paid at settlement: pay or take back the difference.
  if v_event.settled_at is not null and v_a.type = 'PLAN' then
    v_bonus := app.plan_bonus((v_s ->> 'final')::int) - app.plan_bonus(v_score.final_score);
    if v_bonus <> 0 then
      select * into v_squad from public.squads where id = v_c.squad_id;
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, memo) values
        (v_c.event_id, v_txn, 'BONUS_PLAN', v_squad.consulting_team_id, v_c.id, v_bonus,
         format('Technical appeal: plan bonus for %s instead of %s', v_s ->> 'final', v_score.final_score)),
        (v_c.event_id, v_txn, 'BONUS_PLAN', null, v_c.id, -v_bonus, 'Paid by the exchange');
      update public.teams set cash_cents = cash_cents + v_bonus where id = v_squad.consulting_team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents - v_bonus where id = v_c.event_id;
      insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, details)
      values (v_c.event_id, v_txn, 'BONUS_PLAN', app.event_label(v_squad.number, 'consultant plan bonus (appeal)'), v_c.id, v_bonus,
              jsonb_build_object('squad', v_squad.number));
    end if;
  end if;

  if v_event.settled_at is not null then
    perform app.compute_results(v_c.event_id);
    perform app.compute_rankings(v_c.event_id);
  end if;

  v_effects := jsonb_build_object(
    'score', jsonb_build_object('from', v_score.final_score, 'to', (v_s ->> 'final')::int),
    'tier_bp', jsonb_build_object('from', v_score.tier_bp, 'to', (v_s ->> 'tier_bp')::int),
    'ai_price', jsonb_build_object('from', v_c.ai_price, 'to', v_ai_new),
    'closing_price', case when v_close_new is not null then jsonb_build_object('from', v_c.closing_price, 'to', v_close_new) end,
    'short_cover_cents', v_cover, 'plan_bonus_cents', v_bonus, 'calls', v_calls,
    'settled', v_event.settled_at is not null);
  update public.appeals set status = 'APPLIED', decided_by = auth.uid(), decided_at = now(), effects = v_effects where id = v_a.id;
  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, ticker, price_cents, details)
  values (v_c.event_id, v_txn, 'APPEAL', format('Technical appeal: %s %s score %s → %s', v_c.ticker, lower(v_a.type::text),
                                                v_score.final_score, v_s ->> 'final'),
          v_c.id, v_c.ticker, coalesce(v_close_new, v_ai_new), v_effects - 'calls');
  perform app.broadcast(v_c.event_id, 'appeal', jsonb_build_object('company_id', v_c.id, 'type', v_a.type));
  perform app.broadcast_staff(v_c.event_id, 'judge');
  return app.ok(jsonb_build_object('effects', v_effects));
end
$$;

-- Keeps the released score: the appeal's runs (if any are still waiting) are dropped.
create or replace function public.dismiss_appeal(p_appeal uuid, p_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_a public.appeals;
begin
  perform app.require_organiser();
  if length(btrim(coalesce(p_note, ''))) < 5 then
    raise exception 'give a reason (at least 5 characters)';
  end if;
  select * into v_a from public.appeals where id = p_appeal;
  if v_a.id is null then
    raise exception 'no such appeal';
  end if;
  perform 1 from public.events where id = v_a.event_id for no key update;
  perform app.lock_judging(v_a.submission_id::text);
  select * into v_a from public.appeals where id = p_appeal for no key update;
  if v_a.status not in ('JUDGING', 'READY') or not v_a.after_release then
    return app.fail('NOT_OPEN', 'Only an open appeal of a released score can be dismissed.');
  end if;
  update public.judge_runs set status = 'FAILED', locked_at = null, finished_at = now(), error = 'The appeal was dismissed.'
   where submission_id = v_a.submission_id and generation = v_a.generation and status in ('QUEUED', 'RUNNING');
  update public.appeals set status = 'DISMISSED', decided_by = auth.uid(), decided_at = now(), note = btrim(p_note) where id = v_a.id;
  perform app.broadcast_staff(v_a.event_id, 'judge');
  return app.ok();
end
$$;

-- The awards wait for every open appeal, as they wait for every collusion flag.
create or replace function app.gate_blocker(p_event uuid)
returns text
language sql stable
as $$
  select case e.current_phase
    when 'SETUP' then case
      when e.seed_commitment is null then 'Publish the seed commitment before the event starts.'
      when not exists (select 1 from public.problem_cards p where p.event_id = e.id) then 'Upload the problem deck before the event starts.'
      when (select count(*) from public.problem_cards p where p.event_id = e.id)
           < (select count(*) from public.teams t where t.event_id = e.id and t.track = 'PRODUCT') + 2
        then format('The problem deck needs at least %s cards (squads + 2) before the event starts.',
                    (select count(*) from public.teams t where t.event_id = e.id and t.track = 'PRODUCT') + 2)
      when not exists (select 1 from public.crisis_cards c where c.event_id = e.id) then 'Upload the crisis deck before the event starts.'
    end
    when 'SQUAD_DRAW' then case when e.drawn_at is null then 'The lottery has not been drawn.' end
    when 'READING' then case when not app.score_released(e.id, 'PITCH') then 'Pitch scores have not been released.' end
    when 'VERDICTS' then case when not app.score_released(e.id, 'PLAN') then 'Plan scores have not been released.' end
    when 'ROUNDS_13_21' then case when not app.score_released(e.id, 'FLASH') then 'Flash scores have not been released.' end
    when 'APPEALS' then case
      when exists (select 1 from public.flags f where f.event_id = e.id and f.status = 'OPEN')
        then 'Collusion flags are still open for the fairness officer.'
      when exists (select 1 from public.appeals a where a.event_id = e.id and a.after_release and a.status in ('JUDGING', 'READY'))
        then 'A technical appeal is still open: apply or dismiss it on the Judge page.'
    end
    when 'AWARDS' then 'The event has ended.'
  end
  from public.events e where e.id = p_event
$$;

-- ───────────────────────────── Calibration ─────────────────────────────

-- A new batch of the sample pitches ([{sample_no, title, expected: {min, max}, text}], read from
-- prompts/calibration/pitches.json by the console), runs 1–3 each. The first line of a text is "Name (TICKER)".
create or replace function public.start_calibration(p_event uuid, p_samples jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_batch smallint;
  s jsonb;
  v_head text[];
  n int := 0;
begin
  perform app.require_organiser();
  if jsonb_typeof(p_samples) is distinct from 'array' or jsonb_array_length(p_samples) not between 1 and 20 then
    raise exception 'calibration needs 1 to 20 sample pitches';
  end if;
  perform 1 from public.events where id = p_event for no key update;
  if not found then
    raise exception 'no such event';
  end if;
  select coalesce(max(batch), 0) + 1 into v_batch from public.calibration_samples where event_id = p_event;
  for s in select * from jsonb_array_elements(p_samples) loop
    if jsonb_typeof(s -> 'sample_no') is distinct from 'number' or jsonb_typeof(s -> 'title') is distinct from 'string'
       or jsonb_typeof(s -> 'text') is distinct from 'string' or jsonb_typeof(s -> 'expected' -> 'min') is distinct from 'number'
       or jsonb_typeof(s -> 'expected' -> 'max') is distinct from 'number' then
      raise exception 'each sample has sample_no, title, expected {min, max} and text';
    end if;
    v_head := regexp_match(split_part(s ->> 'text', E'\n', 1), '^(.+) \(([A-Z]{3,4})\)$');
    if v_head is null then
      raise exception 'sample %: the first line must be "Company name (TICKER)"', s ->> 'sample_no';
    end if;
    insert into public.calibration_samples (event_id, batch, sample_no, title, expected_min, expected_max, company_name, ticker, body_text, created_by)
    values (p_event, v_batch, (s ->> 'sample_no')::smallint, s ->> 'title', (s -> 'expected' ->> 'min')::smallint,
            (s -> 'expected' ->> 'max')::smallint, v_head[1], v_head[2], s ->> 'text', auth.uid());
    insert into public.calibration_runs (event_id, batch, sample_no, run_no)
    select p_event, v_batch, (s ->> 'sample_no')::smallint, r from generate_series(1, 3) r;
    n := n + 3;
  end loop;
  perform app.broadcast_staff(p_event, 'judge');
  return app.ok(jsonb_build_object('batch', v_batch, 'queued', n));
end
$$;

create or replace function public.claim_calibration_runs(p_event uuid, p_limit integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_slot text;
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration runs are claimed by the judge worker' using errcode = '42501';
  end if;
  select judge_model_slot into v_slot from public.events where id = p_event;
  if v_slot is null then
    raise exception 'no such event';
  end if;
  update public.calibration_runs r
     set status = 'FAILED', locked_at = null, finished_at = now(),
         error = left(coalesce(r.error || ' · ', '') || 'no report from the worker (attempt ' || r.attempts || ')', 2000)
   where r.id in (select id from public.calibration_runs
                   where event_id = p_event and status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts >= 5
                   for update skip locked);
  with c as (
    select id from public.calibration_runs
     where event_id = p_event
       and ((status = 'QUEUED' and (not_before is null or not_before <= now()))
            or (status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts < 5))
     order by created_at, sample_no, run_no
     limit greatest(least(coalesce(p_limit, 0), 50), 0)
     for update skip locked
  ), u as (
    update public.calibration_runs r
       set status = 'RUNNING', attempts = r.attempts + 1, locked_at = now(), not_before = null, slot = v_slot
      from c where r.id = c.id
    returning r.id, r.batch, r.sample_no, r.run_no, r.attempts, r.slot, r.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object('run_id', id, 'batch', batch, 'sample_no', sample_no, 'run_no', run_no,
                                               'attempts', attempts, 'slot', slot, 'type', 'PITCH')
                            order by created_at, sample_no, run_no), '[]'::jsonb)
    into v_out from u;
  return v_out;
end
$$;

create or replace function public.calibration_input(p_run uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration input is read by the judge worker' using errcode = '42501';
  end if;
  select jsonb_build_object('run_id', r.id, 'type', 'PITCH', 'batch', r.batch, 'sample_no', r.sample_no, 'run_no', r.run_no,
                            'ticker', s.ticker, 'company_name', s.company_name, 'names', jsonb_build_array(s.company_name),
                            'text', s.body_text, 'title', s.title)
    into v_out
    from public.calibration_runs r join public.calibration_samples s using (event_id, batch, sample_no)
   where r.id = p_run;
  if v_out is null then
    raise exception 'no such calibration run';
  end if;
  return v_out;
end
$$;

-- As finish_judge_run, without sealing: runs 4–5 are queued when the first 3 spread more than 10 points.
create or replace function public.finish_calibration_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.calibration_runs;
  v_status public.judge_run_status;
  v_totals int[];
  v_nos int[];
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.calibration_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such calibration run';
  end if;
  perform app.lock_judging('calibration:' || v_run.event_id || ':' || v_run.batch || ':' || v_run.sample_no);
  select * into v_run from public.calibration_runs where id = p_run for no key update;
  if v_run.status not in ('QUEUED', 'RUNNING') then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  if jsonb_typeof(p_result -> 'attempt') = 'number' and (p_result ->> 'attempt')::numeric <> v_run.attempts then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;
  if p_result -> 'ok' = 'true'::jsonb then
    v_status := case when app.judge_output_valid('PITCH', p_result) then 'DONE' else 'FAILED' end;
    if v_status = 'FAILED' then
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    end if;
  else
    v_status := case when p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5 then 'QUEUED' else 'FAILED' end;
  end if;
  update public.calibration_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);
  if v_status = 'DONE' then
    select array_agg(run_no::int order by run_no), array_agg(total::int order by run_no) into v_nos, v_totals
      from public.calibration_runs
     where event_id = v_run.event_id and batch = v_run.batch and sample_no = v_run.sample_no and status = 'DONE';
    if v_nos = array[1, 2, 3] and app.needs_extra_runs(v_totals) then
      insert into public.calibration_runs (event_id, batch, sample_no, run_no)
      select v_run.event_id, v_run.batch, v_run.sample_no, r from generate_series(4, 5) r
      on conflict (event_id, batch, sample_no, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    end if;
  end if;
  if v_status <> 'QUEUED' then
    perform app.broadcast_staff(v_run.event_id, 'calibration');
  end if;
  return app.ok(v_out);
end
$$;

-- ───────────────────────────── Grants ─────────────────────────────

-- Internal helpers: only the functions above (as their owner) call them.
revoke all on function app.judge_backoff(integer, numeric), app.lock_judging(text),
  app.judge_output_valid(public.submission_type, jsonb), app.score_from_runs(uuid, public.submission_type, uuid, smallint),
  app.seal_from(uuid, uuid, public.submission_type, jsonb)
  from public, anon, authenticated;

do $$
declare f text;
begin
  foreach f in array array[
    'public.start_judging(uuid, public.submission_type)', 'public.set_judge_model(uuid, text)',
    'public.retry_failed_runs(uuid, public.submission_type)', 'public.rerun_judging(uuid, public.submission_type, text)',
    'public.apply_appeal(uuid)', 'public.dismiss_appeal(uuid, text)', 'public.start_calibration(uuid, jsonb)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  foreach f in array array[
    'public.claim_judge_runs(uuid, integer)', 'public.judge_input(uuid)', 'public.record_injections(uuid, jsonb)',
    'public.finish_judge_run(uuid, jsonb)', 'public.claim_calibration_runs(uuid, integer)',
    'public.calibration_input(uuid)', 'public.finish_calibration_run(uuid, jsonb)'
  ] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261014000020', 'judge_pipeline') on conflict (version) do nothing;
commit;

-- ========== 20261017000021_judge_claim_reports.sql ==========
begin;
-- Require the current claim token for every judge and calibration report.
-- Queued work has no active owner; missing or malformed tokens cannot bypass lease protection.

create or replace function public.finish_judge_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.judge_runs;
  v_score public.scores;
  v_s jsonb;
  v_status public.judge_run_status;
  v_retry boolean;
  v_out jsonb := '{}'::jsonb;
begin
  if not app.is_system() then
    raise exception 'judge runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.judge_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such judge run';
  end if;
  perform app.lock_judging(v_run.submission_id::text);
  select * into v_run from public.judge_runs where id = p_run for no key update;
  if v_run.status <> 'RUNNING' then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  -- The claim it answers ("attempt", as claimed): a worker whose lease ran out, so that the run was claimed again (or
  -- retried by an organiser), no longer holds it.
  if jsonb_typeof(p_result -> 'attempt') is distinct from 'number' then
    return app.fail('STALE', 'A report must name its integer claim attempt.');
  end if;
  if (p_result ->> 'attempt')::numeric <> v_run.attempts or v_run.attempts < 1 then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;

  if p_result -> 'ok' = 'true'::jsonb then
    if not exists (select 1 from public.judge_injection_checks where submission_id = v_run.submission_id)
       and not exists (select 1 from public.injection_logs where submission_id = v_run.submission_id) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The worker did not record the injection check of this submission.');
    elsif not app.judge_output_valid(v_run.type, p_result) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    else
      v_status := 'DONE';
    end if;
  else
    v_retry := p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5;
    v_status := case when v_retry then 'QUEUED' else 'FAILED' end;
  end if;

  update public.judge_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);

  -- The latest generation of the current submission decides the score.
  if v_status = 'DONE'
     and v_run.generation = (select max(generation) from public.judge_runs where submission_id = v_run.submission_id)
     and (app.current_submission(v_run.company_id, v_run.type)).id = v_run.submission_id then
    v_s := app.score_from_runs(v_run.company_id, v_run.type, v_run.submission_id, v_run.generation);
    if v_s ->> 'state' = 'NEEDS_EXTRA' then
      insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
      select v_run.event_id, v_run.submission_id, v_run.company_id, v_run.type, v_run.generation, n from generate_series(4, 5) n
      on conflict (submission_id, generation, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    elsif v_s ->> 'state' = 'COMPLETE' then
      select * into v_score from public.scores where company_id = v_run.company_id and type = v_run.type for no key update;
      if v_score.status = 'RELEASED' then
        update public.appeals set status = 'READY', new_score = v_s, ready_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        if found then
          v_out := v_out || jsonb_build_object('appeal_ready', true);
          perform app.broadcast_staff(v_run.event_id, 'judge');
        end if;
      elsif app.scoring_closed(v_run.event_id, v_run.type) then
        perform app.seal_from(v_run.event_id, v_run.company_id, v_run.type, v_s);
        update public.appeals set status = 'APPLIED', new_score = v_s, ready_at = now(), decided_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        v_out := v_out || jsonb_build_object('sealed', jsonb_build_object(
          'final', (v_s ->> 'final')::int, 'median', (v_s ->> 'median')::int, 'runs', (v_s ->> 'runs')::int));
        perform app.broadcast_staff(v_run.event_id, 'judge');
      end if;
    end if;
  elsif v_status = 'FAILED' then
    perform app.broadcast_staff(v_run.event_id, 'judge');
  end if;
  return app.ok(v_out);
end
$$;

create or replace function public.finish_calibration_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.calibration_runs;
  v_status public.judge_run_status;
  v_totals int[];
  v_nos int[];
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.calibration_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such calibration run';
  end if;
  perform app.lock_judging('calibration:' || v_run.event_id || ':' || v_run.batch || ':' || v_run.sample_no);
  select * into v_run from public.calibration_runs where id = p_run for no key update;
  if v_run.status <> 'RUNNING' then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  if jsonb_typeof(p_result -> 'attempt') is distinct from 'number' then
    return app.fail('STALE', 'A report must name its integer claim attempt.');
  end if;
  if (p_result ->> 'attempt')::numeric <> v_run.attempts or v_run.attempts < 1 then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;
  if p_result -> 'ok' = 'true'::jsonb then
    v_status := case when app.judge_output_valid('PITCH', p_result) then 'DONE' else 'FAILED' end;
    if v_status = 'FAILED' then
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    end if;
  else
    v_status := case when p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5 then 'QUEUED' else 'FAILED' end;
  end if;
  update public.calibration_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);
  if v_status = 'DONE' then
    select array_agg(run_no::int order by run_no), array_agg(total::int order by run_no) into v_nos, v_totals
      from public.calibration_runs
     where event_id = v_run.event_id and batch = v_run.batch and sample_no = v_run.sample_no and status = 'DONE';
    if v_nos = array[1, 2, 3] and app.needs_extra_runs(v_totals) then
      insert into public.calibration_runs (event_id, batch, sample_no, run_no)
      select v_run.event_id, v_run.batch, v_run.sample_no, r from generate_series(4, 5) r
      on conflict (event_id, batch, sample_no, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    end if;
  end if;
  if v_status <> 'QUEUED' then
    perform app.broadcast_staff(v_run.event_id, 'calibration');
  end if;
  return app.ok(v_out);
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261017000021', 'judge_claim_reports') on conflict (version) do nothing;
commit;

-- ========== 20261017000022_judge_lifetime_claims.sql ==========
begin;
-- Lifetime claim tokens remain unique when organisers reset retry attempts.
-- Keep retry counts/backoff unchanged and preserve already-running claims on upgrade.

alter table public.judge_runs add column claim_token bigint not null default 0 check (claim_token between 0 and 9007199254740991);

update public.judge_runs set claim_token = attempts;

alter table public.calibration_runs add column claim_token bigint not null default 0 check (claim_token between 0 and 9007199254740991);

update public.calibration_runs set claim_token = attempts;

create or replace function public.claim_judge_runs(p_event uuid, p_limit integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_slot text;
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'judge runs are claimed by the judge worker' using errcode = '42501';
  end if;
  select judge_model_slot into v_slot from public.events where id = p_event;
  if v_slot is null then
    raise exception 'no such event';
  end if;
  -- A run whose worker went silent on its fifth attempt is not tried again (an organiser can retry it).
  update public.judge_runs j
     set status = 'FAILED', locked_at = null, finished_at = now(),
         error = left(coalesce(j.error || ' · ', '') || 'no report from the worker (attempt ' || j.attempts || ')', 2000)
   where j.id in (select id from public.judge_runs
                   where event_id = p_event and status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts >= 5
                   for update skip locked);
  with c as (
    select id from public.judge_runs
     where event_id = p_event
       and ((status = 'QUEUED' and (not_before is null or not_before <= now()))
            or (status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts < 5))
     order by created_at, submission_id, run_no
     limit greatest(least(coalesce(p_limit, 0), 50), 0)
     for update skip locked
  ), u as (
    update public.judge_runs j
       set status = 'RUNNING', attempts = j.attempts + 1, claim_token = j.claim_token + 1, locked_at = now(), not_before = null, slot = v_slot
      from c where j.id = c.id
    returning j.id, j.submission_id, j.company_id, j.type, j.generation, j.run_no, j.attempts, j.claim_token, j.slot, j.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'run_id', id, 'submission_id', submission_id, 'company_id', company_id, 'type', type, 'generation', generation,
           'run_no', run_no, 'attempts', attempts, 'claim_token', claim_token, 'slot', slot) order by created_at, submission_id, run_no), '[]'::jsonb)
    into v_out from u;
  return v_out;
end
$$;

create or replace function public.claim_calibration_runs(p_event uuid, p_limit integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_slot text;
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration runs are claimed by the judge worker' using errcode = '42501';
  end if;
  select judge_model_slot into v_slot from public.events where id = p_event;
  if v_slot is null then
    raise exception 'no such event';
  end if;
  update public.calibration_runs r
     set status = 'FAILED', locked_at = null, finished_at = now(),
         error = left(coalesce(r.error || ' · ', '') || 'no report from the worker (attempt ' || r.attempts || ')', 2000)
   where r.id in (select id from public.calibration_runs
                   where event_id = p_event and status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts >= 5
                   for update skip locked);
  with c as (
    select id from public.calibration_runs
     where event_id = p_event
       and ((status = 'QUEUED' and (not_before is null or not_before <= now()))
            or (status = 'RUNNING' and locked_at < now() - interval '3 minutes' and attempts < 5))
     order by created_at, sample_no, run_no
     limit greatest(least(coalesce(p_limit, 0), 50), 0)
     for update skip locked
  ), u as (
    update public.calibration_runs r
       set status = 'RUNNING', attempts = r.attempts + 1, claim_token = r.claim_token + 1, locked_at = now(), not_before = null, slot = v_slot
      from c where r.id = c.id
    returning r.id, r.batch, r.sample_no, r.run_no, r.attempts, r.claim_token, r.slot, r.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object('run_id', id, 'batch', batch, 'sample_no', sample_no, 'run_no', run_no,
                                               'attempts', attempts, 'claim_token', claim_token, 'slot', slot, 'type', 'PITCH')
                            order by created_at, sample_no, run_no), '[]'::jsonb)
    into v_out from u;
  return v_out;
end
$$;

create or replace function public.finish_judge_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.judge_runs;
  v_score public.scores;
  v_s jsonb;
  v_status public.judge_run_status;
  v_retry boolean;
  v_out jsonb := '{}'::jsonb;
begin
  if not app.is_system() then
    raise exception 'judge runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.judge_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such judge run';
  end if;
  perform app.lock_judging(v_run.submission_id::text);
  select * into v_run from public.judge_runs where id = p_run for no key update;
  if v_run.status <> 'RUNNING' then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  -- The claim it answers ("attempt", as claimed): a worker whose lease ran out, so that the run was claimed again (or
  -- retried by an organiser), no longer holds it.
  if jsonb_typeof(p_result -> 'attempt') is distinct from 'number' then
    return app.fail('STALE', 'A report must name its integer claim attempt.');
  end if;
  if (p_result ->> 'attempt')::numeric <> v_run.claim_token or v_run.claim_token < 1 then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;

  if p_result -> 'ok' = 'true'::jsonb then
    if not exists (select 1 from public.judge_injection_checks where submission_id = v_run.submission_id)
       and not exists (select 1 from public.injection_logs where submission_id = v_run.submission_id) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The worker did not record the injection check of this submission.');
    elsif not app.judge_output_valid(v_run.type, p_result) then
      v_status := 'FAILED';
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    else
      v_status := 'DONE';
    end if;
  else
    v_retry := p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5;
    v_status := case when v_retry then 'QUEUED' else 'FAILED' end;
  end if;

  update public.judge_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);

  -- The latest generation of the current submission decides the score.
  if v_status = 'DONE'
     and v_run.generation = (select max(generation) from public.judge_runs where submission_id = v_run.submission_id)
     and (app.current_submission(v_run.company_id, v_run.type)).id = v_run.submission_id then
    v_s := app.score_from_runs(v_run.company_id, v_run.type, v_run.submission_id, v_run.generation);
    if v_s ->> 'state' = 'NEEDS_EXTRA' then
      insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
      select v_run.event_id, v_run.submission_id, v_run.company_id, v_run.type, v_run.generation, n from generate_series(4, 5) n
      on conflict (submission_id, generation, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    elsif v_s ->> 'state' = 'COMPLETE' then
      select * into v_score from public.scores where company_id = v_run.company_id and type = v_run.type for no key update;
      if v_score.status = 'RELEASED' then
        update public.appeals set status = 'READY', new_score = v_s, ready_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        if found then
          v_out := v_out || jsonb_build_object('appeal_ready', true);
          perform app.broadcast_staff(v_run.event_id, 'judge');
        end if;
      elsif app.scoring_closed(v_run.event_id, v_run.type) then
        perform app.seal_from(v_run.event_id, v_run.company_id, v_run.type, v_s);
        update public.appeals set status = 'APPLIED', new_score = v_s, ready_at = now(), decided_at = now()
         where company_id = v_run.company_id and type = v_run.type and generation = v_run.generation and status = 'JUDGING';
        v_out := v_out || jsonb_build_object('sealed', jsonb_build_object(
          'final', (v_s ->> 'final')::int, 'median', (v_s ->> 'median')::int, 'runs', (v_s ->> 'runs')::int));
        perform app.broadcast_staff(v_run.event_id, 'judge');
      end if;
    end if;
  elsif v_status = 'FAILED' then
    perform app.broadcast_staff(v_run.event_id, 'judge');
  end if;
  return app.ok(v_out);
end
$$;

create or replace function public.finish_calibration_run(p_run uuid, p_result jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.calibration_runs;
  v_status public.judge_run_status;
  v_totals int[];
  v_nos int[];
  v_out jsonb;
begin
  if not app.is_system() then
    raise exception 'calibration runs are reported by the judge worker' using errcode = '42501';
  end if;
  if jsonb_typeof(p_result) is distinct from 'object' then
    raise exception 'the result is an object';
  end if;
  select * into v_run from public.calibration_runs where id = p_run;
  if v_run.id is null then
    raise exception 'no such calibration run';
  end if;
  perform app.lock_judging('calibration:' || v_run.event_id || ':' || v_run.batch || ':' || v_run.sample_no);
  select * into v_run from public.calibration_runs where id = p_run for no key update;
  if v_run.status <> 'RUNNING' then
    return app.fail('NOT_RUNNING', 'This run has already been reported.', jsonb_build_object('status', v_run.status));
  end if;
  if jsonb_typeof(p_result -> 'attempt') is distinct from 'number' then
    return app.fail('STALE', 'A report must name its integer claim attempt.');
  end if;
  if (p_result ->> 'attempt')::numeric <> v_run.claim_token or v_run.claim_token < 1 then
    return app.fail('STALE', 'This run was claimed again since; this report is ignored.', jsonb_build_object('attempts', v_run.attempts));
  end if;
  if p_result -> 'ok' = 'true'::jsonb then
    v_status := case when app.judge_output_valid('PITCH', p_result) then 'DONE' else 'FAILED' end;
    if v_status = 'FAILED' then
      p_result := p_result || jsonb_build_object('error', 'The output does not fit the rubric.');
    end if;
  else
    v_status := case when p_result -> 'retryable' = 'true'::jsonb and v_run.attempts < 5 then 'QUEUED' else 'FAILED' end;
  end if;
  update public.calibration_runs
     set status = v_status,
         model = coalesce(nullif(p_result ->> 'model', ''), model),
         prompt_sha = coalesce(nullif(p_result ->> 'prompt_sha', ''), prompt_sha),
         request_text = coalesce(left(p_result ->> 'request_text', 200000), request_text),
         raw_response = coalesce(left(p_result ->> 'raw_response', 200000), raw_response),
         breakdown = case when v_status = 'DONE' then p_result -> 'breakdown' end,
         total = case when v_status = 'DONE' then (p_result ->> 'total')::smallint end,
         rationale = case when v_status = 'DONE' then p_result ->> 'rationale' end,
         error = case when v_status = 'DONE' then null else left(coalesce(nullif(p_result ->> 'error', ''), 'Unknown error.'), 2000) end,
         latency_ms = case when jsonb_typeof(p_result -> 'latency_ms') = 'number'
                           then least(greatest((p_result ->> 'latency_ms')::numeric, 0), 2147483647)::int else latency_ms end,
         not_before = case when v_status = 'QUEUED' then now() + app.judge_backoff(v_run.attempts,
                             case when jsonb_typeof(p_result -> 'retry_after_ms') = 'number' then (p_result ->> 'retry_after_ms')::numeric end) end,
         locked_at = null,
         finished_at = case when v_status = 'QUEUED' then null else now() end
   where id = p_run;
  v_out := jsonb_build_object('status', v_status);
  if v_status = 'DONE' then
    select array_agg(run_no::int order by run_no), array_agg(total::int order by run_no) into v_nos, v_totals
      from public.calibration_runs
     where event_id = v_run.event_id and batch = v_run.batch and sample_no = v_run.sample_no and status = 'DONE';
    if v_nos = array[1, 2, 3] and app.needs_extra_runs(v_totals) then
      insert into public.calibration_runs (event_id, batch, sample_no, run_no)
      select v_run.event_id, v_run.batch, v_run.sample_no, r from generate_series(4, 5) r
      on conflict (event_id, batch, sample_no, run_no) do nothing;
      v_out := v_out || jsonb_build_object('extra_runs', true);
    end if;
  end if;
  if v_status <> 'QUEUED' then
    perform app.broadcast_staff(v_run.event_id, 'calibration');
  end if;
  return app.ok(v_out);
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261017000022', 'judge_lifetime_claims') on conflict (version) do nothing;
commit;

-- ========== 20261029000023_squad_chat.sql ==========
begin;
-- Squad chat: a private chat for the three teams of a squad (the product, consulting and finance team), so they can
-- agree the fee and the rescue deal on the site instead of across the hall. Only the squad's teams and the staff
-- (organisers and the fairness officer) read it; a team writes through post_squad_message only. Each new message is
-- announced on the squad's own private channel 'squad:<id>'. The announcement says only who posted, never the text:
-- screens re-read through RLS.

create table public.squad_messages (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  squad_id uuid not null references public.squads (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  body text not null check (length(body) between 1 and 500),
  created_at timestamptz not null default now()
);

create index squad_messages_squad_idx on public.squad_messages (squad_id, id);

alter table public.squad_messages enable row level security;

create policy squad_messages_read on public.squad_messages for select to authenticated
  using ((select app.is_staff()) or squad_id = (select app.my_squad_id()));

grant select on public.squad_messages to authenticated;

create trigger audit after insert or update or delete on public.squad_messages for each row execute function app.audit_row();

create or replace function public.post_squad_message(p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_phase public.phase_code;
  v_squad uuid;
  v_m public.squad_messages;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can post in a squad chat' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  v_squad := app.my_squad_id();
  if v_squad is null then
    return app.reject(v_team.event_id, 'post_squad_message', 'NO_SQUAD', 'The chat opens when the squads are drawn.');
  end if;
  select current_phase into v_phase from public.events where id = v_team.event_id;
  if v_phase >= 'AWARDS' then
    return app.reject(v_team.event_id, 'post_squad_message', 'CHAT_CLOSED', 'The squad chat has closed.');
  end if;
  if length(btrim(coalesce(p_body, ''))) = 0 or length(btrim(p_body)) > 500 then
    return app.reject(v_team.event_id, 'post_squad_message', 'BAD_LENGTH', 'Messages are 1 to 500 characters.');
  end if;
  if not app.rate_limit(v_team.id, 'chat', 20, interval '1 minute') then
    return app.fail('RATE_LIMITED', 'Too many messages in a minute.');
  end if;
  insert into public.squad_messages (event_id, squad_id, team_id, body)
  values (v_team.event_id, v_squad, v_team.id, btrim(p_body))
  returning * into v_m;
  perform realtime.send(
    jsonb_build_object('kind', 'squad_message', 'squad_id', v_squad, 'team_id', v_team.id, 'at', now()),
    'squad_message', 'squad:' || v_squad::text, true);
  return app.ok(jsonb_build_object('message_id', v_m.id));
end
$$;

revoke all on function public.post_squad_message(text) from public, anon;
grant execute on function public.post_squad_message(text) to authenticated;

-- May the caller receive messages on this topic? As before ('event:<id>' of the caller's own event, or any event for
-- staff and the display; 'staff:<id>' for staff), plus 'squad:<id>' for that squad's three teams and the staff.
create or replace function app.can_hear(p_topic text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (p_topic like 'event:%' and exists (
       select 1 from public.events e
        where 'event:' || e.id::text = p_topic and (app.sees_all_events() or e.id = app.my_event_id())))
    or (p_topic like 'staff:%' and app.is_staff() and exists (
       select 1 from public.events e where 'staff:' || e.id::text = p_topic))
    or (p_topic like 'squad:%' and (
       (app.is_staff() and exists (select 1 from public.squads s where 'squad:' || s.id::text = p_topic))
       or 'squad:' || app.my_squad_id()::text = p_topic)),
    false)
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261029000023', 'squad_chat') on conflict (version) do nothing;
commit;

-- ========== 20261029000024_chat_summary.sql ==========
begin;
-- The staff's view of the squad chats: per squad, how many messages and when the latest was posted. Staff only (the
-- messages themselves are read through squad_messages' RLS, which already lets the staff read every squad's chat).

create or replace function public.chat_summary(p_event uuid)
returns table (squad_id uuid, messages integer, last_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not app.is_staff() then
    raise exception 'only staff can read the chat summary' using errcode = '42501';
  end if;
  return query
    select m.squad_id, count(*)::integer, max(m.created_at)
      from public.squad_messages m
     where m.event_id = p_event
     group by m.squad_id;
end
$$;

revoke all on function public.chat_summary(uuid) from public, anon;
grant execute on function public.chat_summary(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261029000024', 'chat_summary') on conflict (version) do nothing;
commit;

-- ========== 20261029000025_team_plan_facts.sql ==========
begin;
-- What a team's "Do this now" bar, alerts and Home need to know, in one call instead of a dozen (every team page
-- reads it, and every broadcast re-reads every open page). Returns only what the team could read itself through
-- RLS: its event's schedule and deadlines, which score types are released, whether the flash bulletin is out, and
-- its own squad's submissions, fee and deal, its own calls (Consulting), its own IPO bids (Finance) and the visible
-- questions to its own company that have no answer yet (Product, from Reading).

create or replace function public.team_plan_facts()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_squad uuid;
  v_company uuid;
begin
  select * into v_team from public.teams where id = app.my_team_id();
  if v_team.id is null then
    raise exception 'only a team can read its plan' using errcode = '42501';
  end if;
  select * into v_event from public.events where id = v_team.event_id;
  v_squad := app.my_squad_id();
  select id into v_company from public.companies where squad_id = v_squad;
  return jsonb_build_object(
    'deadlines', coalesce((select jsonb_agg(jsonb_build_object('code', d.code, 'at', d.at)) from public.deadlines d where d.event_id = v_event.id), '[]'::jsonb),
    'phases', coalesce((select jsonb_agg(jsonb_build_object('code', p.code, 'starts_at', p.starts_at)) from public.phases p where p.event_id = v_event.id), '[]'::jsonb),
    'ipo_allocated_at', v_event.ipo_allocated_at,
    'market_closed_at', v_event.market_closed_at,
    'released', coalesce((select jsonb_agg(distinct s.type) from public.scores s where s.event_id = v_event.id and s.status = 'RELEASED'), '[]'::jsonb),
    'flash_published', exists (select 1 from public.bulletins b where b.event_id = v_event.id and b.kind = 'FLASH' and b.published_at is not null),
    'submitted', coalesce((select jsonb_agg(distinct s.type) from public.submissions s where s.squad_id = v_squad and s.superseded_at is null), '[]'::jsonb),
    'fee', (select jsonb_build_object('value_cents', f.value_cents, 'updated_by_team', f.updated_by_team,
              'product_confirmed_at', f.product_confirmed_at, 'consulting_confirmed_at', f.consulting_confirmed_at,
              'executed_at', f.executed_at, 'is_default', f.is_default)
              from public.fees f where f.squad_id = v_squad),
    'deal', (select jsonb_build_object('amount_cents', d.amount_cents, 'price_cents', d.price_cents,
               'signed_product_at', d.signed_product_at, 'signed_consulting_at', d.signed_consulting_at,
               'signed_finance_at', d.signed_finance_at, 'executed_at', d.executed_at)
               from public.deals d where d.squad_id = v_squad),
    'calls', case when v_team.track = 'CONSULTING' then coalesce(
               (select jsonb_agg(jsonb_build_object('call_no', c.call_no, 'direction', c.direction)) from public.calls c where c.consultant_team_id = v_team.id),
               '[]'::jsonb) else '[]'::jsonb end,
    'ipo_bids', case when v_team.track = 'FINANCE' then
               (select count(*) from public.ipo_bids b where b.team_id = v_team.id and b.qty_requested > 0) else 0 end,
    'unanswered', case when v_team.track = 'PRODUCT' and v_company is not null and v_event.current_phase >= 'READING' then
               (select count(*) from public.qa_questions q
                 where q.company_id = v_company and not q.hidden
                   and not exists (select 1 from public.qa_answers a where a.question_id = q.id)) else 0 end
  );
end
$$;

revoke all on function public.team_plan_facts() from public, anon;
grant execute on function public.team_plan_facts() to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261029000025', 'team_plan_facts') on conflict (version) do nothing;
commit;

-- ========== 20261111000026_one_case.sql ==========
begin;
-- One-case mode: every squad plays the same case.
-- A problem deck of exactly ONE card gives every squad that card at the draw, already chosen (nothing to pick), and
-- a crisis deck of exactly one card already hits every company with the same crisis (app.lottery_crises needs no
-- change). Decks of squads + 2 cards or more still deal 3 cards per squad as before. Squads and coverage use their
-- own random streams, so they do not change with the deck. Mirrors dealProblemCards in packages/engine.

create or replace function app.problem_deck_size_ok(p_cards integer, p_squads integer)
returns boolean
language sql immutable parallel safe
as $$
  select p_cards = 1 or p_cards >= p_squads + 2
$$;

alter table public.squads drop constraint if exists squads_dealt_card_ids_check;
alter table public.squads add constraint squads_dealt_card_ids_check check (cardinality(dealt_card_ids) in (0, 1, 3));

-- A squad dealt a single card has it chosen at once.
create or replace function app.squads_one_case()
returns trigger
language plpgsql
as $$
begin
  if cardinality(new.dealt_card_ids) = 1 and new.chosen_card_id is null then
    new.chosen_card_id := new.dealt_card_ids[1];
    new.chosen_at := now();
    new.chosen_by_default := false;
  end if;
  return new;
end
$$;
drop trigger if exists squads_one_case on public.squads;
create trigger squads_one_case before insert on public.squads for each row execute function app.squads_one_case();

create or replace function app.default_problem_cards(p_event uuid)
returns void
language sql
as $$
  update public.squads set chosen_card_id = dealt_card_ids[1], chosen_at = now(), chosen_by_default = true
   where event_id = p_event and chosen_card_id is null and cardinality(dealt_card_ids) in (1, 3)
$$;

create or replace function app.lottery_draw(p_root text, p_product text[], p_consulting text[], p_finance text[], p_cards text[])
returns jsonb
language plpgsql immutable parallel safe
as $$
declare
  n int := coalesce(array_length(p_product, 1), 0);
  st app.rng_state;
  p text[];
  c text[];
  f text[];
  hands text[][];
  left_count int[];
  candidates text[];
  hand text[];
  pick bigint;
  cycle text[];
  covers int[][];
  out jsonb := '[]'::jsonb;
  s int;
  k int;
  idx int;
  pos int;
  squad int;
  rec record;
begin
  if coalesce(array_length(p_consulting, 1), 0) <> n or coalesce(array_length(p_finance, 1), 0) <> n then
    raise exception 'tracks must be the same size';
  end if;
  if n < 3 then
    raise exception 'coverage needs at least 3 squads';
  end if;
  if (select count(distinct x) from unnest(p_cards) x) <> coalesce(array_length(p_cards, 1), 0) then
    raise exception 'duplicate card ids';
  end if;
  if coalesce(array_length(p_cards, 1), 0) <> 1 and coalesce(array_length(p_cards, 1), 0) < n + 2 then
    raise exception 'the deck needs exactly 1 card, or at least 2 more cards than there are squads';
  end if;

  -- Squads.
  st := app.rng_new(p_root, 'squads');
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_product) x order by x collate "C"));
    st := rec.st; p := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_consulting) x order by x collate "C"));
    st := rec.st; c := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_finance) x order by x collate "C"));
    st := rec.st; f := rec.result;

  -- Problem cards. One-case mode: a one-card deck gives every squad that card and draws nothing.
  st := app.rng_new(p_root, 'problems');
  left_count := array_fill(3, array[array_length(p_cards, 1)]);
  hands := array_fill(null::text, array[n, 3]);
  for s in 1..n loop
    if array_length(p_cards, 1) = 1 then
      hands[s][1] := p_cards[1];
      continue;
    end if;
    hand := '{}';
    for k in 1..3 loop
      candidates := '{}';
      for idx in 1..array_length(p_cards, 1) loop
        if left_count[idx] > 0 and not (p_cards[idx] = any (hand)) then
          candidates := candidates || p_cards[idx];
        end if;
      end loop;
      if coalesce(array_length(candidates, 1), 0) = 0 then
        raise exception 'the deck cannot deal 3 distinct cards to every squad';
      end if;
      select * into rec from app.rng_int(st, array_length(candidates, 1));
    st := rec.st; pick := rec.val;
      hand := hand || candidates[pick + 1];
      idx := array_position(p_cards, candidates[pick + 1]);
      left_count[idx] := left_count[idx] - 1;
    end loop;
    hands[s][1] := hand[1];
    hands[s][2] := hand[2];
    hands[s][3] := hand[3];
  end loop;

  -- Coverage: squads in a random cycle; each consultant covers the next two squads' companies.
  st := app.rng_new(p_root, 'coverage');
  select * into rec from app.rng_shuffle(st, array(select g::text from generate_series(0, n - 1) g));
    st := rec.st; cycle := rec.result;
  covers := array_fill(0, array[n, 2]);
  for pos in 1..n loop
    squad := cycle[pos]::int + 1;
    covers[squad][1] := cycle[(pos % n) + 1]::int + 1;
    covers[squad][2] := cycle[((pos + 1) % n) + 1]::int + 1;
  end loop;

  for s in 1..n loop
    out := out || jsonb_build_object(
      'number', s,
      'product', p[s],
      'consulting', c[s],
      'finance', f[s],
      'cards', case when array_length(p_cards, 1) = 1 then jsonb_build_array(hands[s][1])
                    else jsonb_build_array(hands[s][1], hands[s][2], hands[s][3]) end,
      'covers', jsonb_build_array(p[covers[s][1]], p[covers[s][2]]));
  end loop;
  return out;
end
$$;

create or replace function public.upload_problem_deck(p_event uuid, p_cards jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_squads int;
  v_n int;
  c jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if v_event.drawn_at is not null then
    return app.fail('TOO_LATE', 'The problem deck is fixed once the lottery has been drawn.');
  end if;
  if jsonb_typeof(p_cards) is distinct from 'array' then
    return app.fail('BAD_DECK', 'The deck is a list of cards.');
  end if;
  v_n := jsonb_array_length(p_cards);
  select count(*) into v_squads from public.teams where event_id = p_event and track = 'PRODUCT';
  if not app.problem_deck_size_ok(v_n, v_squads) or v_n > 999 then
    return app.fail('BAD_DECK', format('The deck needs exactly 1 card (every squad plays the same case) or at least %s cards (squads + 2), and at most 999.', v_squads + 2));
  end if;
  for c in select * from jsonb_array_elements(p_cards) loop
    if jsonb_typeof(c) <> 'object'
       or jsonb_typeof(c -> 'number') <> 'number' or (c ->> 'number')::numeric <> trunc((c ->> 'number')::numeric)
       or (c ->> 'number')::numeric not between 1 and 999
       or coalesce(btrim(c ->> 'title'), '') = '' or coalesce(btrim(c ->> 'body'), '') = ''
       or length(c ->> 'title') > 200 or length(c ->> 'body') > 4000 or length(coalesce(c ->> 'sector', '')) > 100 then
      return app.fail('BAD_DECK', format('Card %s needs a number from 1 to 999, a title and a body.', coalesce(c ->> 'number', '?')));
    end if;
  end loop;
  if (select count(distinct (x ->> 'number')::numeric::int) from jsonb_array_elements(p_cards) x) <> v_n then
    return app.fail('BAD_DECK', 'Card numbers must be unique.');
  end if;
  delete from public.problem_cards where event_id = p_event;
  insert into public.problem_cards (event_id, number, sector, title, body)
  select p_event, (x ->> 'number')::numeric::int, btrim(coalesce(x ->> 'sector', '')), btrim(x ->> 'title'), btrim(x ->> 'body')
    from jsonb_array_elements(p_cards) x;
  perform app.broadcast_staff(p_event, 'content'); -- the consoles re-read the deck
  return app.ok(jsonb_build_object('cards', v_n));
end
$$;

create or replace function app.gate_blocker(p_event uuid)
returns text
language sql stable
as $$
  select case e.current_phase
    when 'SETUP' then case
      when e.seed_commitment is null then 'Publish the seed commitment before the event starts.'
      when not exists (select 1 from public.problem_cards p where p.event_id = e.id) then 'Upload the problem deck before the event starts.'
      when not app.problem_deck_size_ok((select count(*)::int from public.problem_cards p where p.event_id = e.id),
                                        (select count(*)::int from public.teams t where t.event_id = e.id and t.track = 'PRODUCT'))
        then format('The problem deck needs exactly 1 card (one case for every squad) or at least %s cards (squads + 2) before the event starts.',
                    (select count(*) from public.teams t where t.event_id = e.id and t.track = 'PRODUCT') + 2)
      when not exists (select 1 from public.crisis_cards c where c.event_id = e.id) then 'Upload the crisis deck before the event starts.'
    end
    when 'SQUAD_DRAW' then case when e.drawn_at is null then 'The lottery has not been drawn.' end
    when 'READING' then case when not app.score_released(e.id, 'PITCH') then 'Pitch scores have not been released.' end
    when 'VERDICTS' then case when not app.score_released(e.id, 'PLAN') then 'Plan scores have not been released.' end
    when 'ROUNDS_13_21' then case when not app.score_released(e.id, 'FLASH') then 'Flash scores have not been released.' end
    when 'APPEALS' then case
      when exists (select 1 from public.flags f where f.event_id = e.id and f.status = 'OPEN')
        then 'Collusion flags are still open for the fairness officer.'
      when exists (select 1 from public.appeals a where a.event_id = e.id and a.after_release and a.status in ('JUDGING', 'READY'))
        then 'A technical appeal is still open: apply or dismiss it on the Judge page.'
    end
    when 'AWARDS' then 'The event has ended.'
  end
  from public.events e where e.id = p_event
$$;

revoke all on function app.problem_deck_size_ok(integer, integer) from public, anon, authenticated;
revoke all on function app.squads_one_case() from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261111000026', 'one_case') on conflict (version) do nothing;
commit;

-- ========== 20261112000027_team_badges.sql ==========
begin;
-- Badges: what a team has achieved so far tonight, for the badges on its Home (apps/web/lib/team/badges.ts decides
-- which badge each fact earns). Read-only, and only the calling team's own facts: its squad's submissions and
-- released scores, its fee and deal, its own calls, questions, answers, bids, trades, holdings and chat messages,
-- and its own squad company's prices. Nothing about other teams' standings (the rankings stay hidden until AWARDS).

create or replace function public.team_badge_facts()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad uuid;
  v_company public.companies;
begin
  select * into v_team from public.teams where id = app.my_team_id();
  if v_team.id is null then
    raise exception 'only a team can read its badges' using errcode = '42501';
  end if;
  v_squad := app.my_squad_id();
  select * into v_company from public.companies where squad_id = v_squad;
  return jsonb_build_object(
    'track', v_team.track,
    -- The squad's on-time submissions (a late one is never current), and its released scores.
    'submitted', coalesce((select jsonb_agg(distinct s.type) from public.submissions s
                            where s.squad_id = v_squad and s.superseded_at is null), '[]'::jsonb),
    'scores', coalesce((select jsonb_object_agg(sc.type, sc.final_score) from public.scores sc
                         where sc.company_id = v_company.id and sc.status = 'RELEASED' and sc.final_score is not null), '{}'::jsonb),
    'fee_agreed', exists (select 1 from public.fees f where f.squad_id = v_squad and f.executed_at is not null and not f.is_default),
    'deal_early', exists (select 1 from public.deals d
                           join public.deadlines dl on dl.event_id = d.event_id and dl.code = 'DEAL_BONUS'
                          where d.squad_id = v_squad and d.executed_at is not null and d.executed_at <= dl.at),
    'calls_correct', (select count(*) from public.calls c where c.consultant_team_id = v_team.id and c.correct),
    'questions_asked', (select count(*) from public.qa_questions q where q.asker_team_id = v_team.id and not q.hidden),
    'answers_given', case when v_company.id is null then 0
                          else (select count(*) from public.qa_answers a where a.company_id = v_company.id) end,
    'ipo_bids', (select count(*) from public.ipo_bids b where b.team_id = v_team.id and b.qty_requested > 0),
    'trades', (select count(*) from public.ledger_entries l where l.team_id = v_team.id and l.kind = 'TRADE'),
    'companies_held', (select count(distinct h.company_id) from public.holdings h
                        where h.team_id = v_team.id and h.qty > 0 and h.lot in ('EXCHANGE', 'SQUAD')),
    'messages', case when v_squad is null then 0
                     else (select count(*) from public.squad_messages m where m.squad_id = v_squad and m.team_id = v_team.id) end,
    'company', case when v_company.id is null then null else jsonb_build_object(
                 'ipo_price', v_company.ipo_price, 'market_price', v_company.market_price,
                 'post_crisis_price', v_company.post_crisis_price, 'closing_price', v_company.closing_price) end
  );
end
$$;

revoke all on function public.team_badge_facts() from public, anon;
grant execute on function public.team_badge_facts() to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261112000027', 'team_badges') on conflict (version) do nothing;
commit;

-- ========== 20261112000028_prd.sql ==========
begin;
-- PRIMUS Round 1: the pitch card becomes the PRD (Product Requirements Document).
-- The submission type keeps its code, PITCH, so every rule that reads it (IPO tier, release, publication, settlement)
-- is unchanged. What changes: the template sections, the word limit (400 → 800) and the judge's rubric.
-- Mirrors TEMPLATES, RULES.WORD_LIMIT and RUBRICS in packages/engine.

create or replace function app.word_limit(p_type public.submission_type)
returns integer
language sql immutable strict parallel safe
as $$
  select case p_type when 'PITCH' then 800 when 'PLAN' then 500 else 100 end
$$;

create or replace function app.template_fields(p_type public.submission_type)
returns table (ord int, key text, label text)
language sql immutable
as $$
  select t.ord, t.key, t.label from (values
    ('PITCH'::public.submission_type, 1, 'problem', 'Problem and target user'),
    ('PITCH', 2, 'solution', 'Proposed solution'),
    ('PITCH', 3, 'mvp', 'Core features and MVP scope'),
    ('PITCH', 4, 'metrics', 'Success metrics'),
    ('PITCH', 5, 'business_model', 'Business model'),
    ('PITCH', 6, 'advantage', 'Competitive edge'),
    ('PITCH', 7, 'risks', 'Key risks'),
    ('PLAN', 1, 'crisis', 'The crisis'),
    ('PLAN', 2, 'new_plan', 'The new plan'),
    ('PLAN', 3, 'money', 'The money'),
    ('PLAN', 4, 'deal', 'The rescue deal'),
    ('PLAN', 5, 'time_to_recovery', 'Time to recovery'),
    ('PLAN', 6, 'risks', 'Risks'),
    ('PLAN', 7, 'next_steps', 'Next three steps'),
    ('FLASH', 1, 'answer', 'Our answer')
  ) t(type, ord, key, label)
  where t.type = p_type
$$;

create or replace function app.rubric(p_type public.submission_type)
returns jsonb
language sql immutable strict parallel safe
as $$
  select case p_type
    when 'PITCH' then '{"problem": 20, "solution": 20, "metrics": 15, "business_model": 15, "feasibility": 15,
                        "clarity": 15}'::jsonb
    when 'PLAN' then '{"solves_crisis": 25, "money_logic": 20, "funding_and_deal": 20, "time_to_recovery": 15,
                       "new_risks": 10, "next_steps": 10}'::jsonb
    else '{"responds_to_news": 50, "realistic": 30, "clear": 20}'::jsonb
  end
$$;

create or replace function public.submit_submission(p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_squad public.squads;
  v_draft public.submission_drafts;
  v_company public.companies;
  v_words int;
  v_limit int := app.word_limit(p_type);
  v_ticker text;
  v_name text;
  v_sub public.submissions;
  w record;
begin
  -- Throttle first (it touches only the team's rate-limit row), then lock the team (PLAN §46).
  if app.my_team_id() is null then
    raise exception 'only a team can submit' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) or not app.rate_limit(app.my_team_id(), 'submit', 10, interval '1 minute') then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  v_squad := app.squad_of_team(v_team.id);
  select * into w from app.submission_window(v_team, p_type);
  if v_squad.id is null or not w.allowed then
    return app.reject(v_team.event_id, 'submit', 'NOT_ALLOWED', 'Your team cannot submit this.', jsonb_build_object('type', p_type));
  end if;
  -- The draft and the company are locked before the window is checked: an advance that publishes the work locks
  -- every company first, so a submission either commits before it or sees the window closed.
  select * into v_draft from public.submission_drafts where squad_id = v_squad.id and type = p_type for no key update;
  select * into v_company from public.companies where squad_id = v_squad.id for no key update;
  select * into w from app.submission_window(v_team, p_type);
  if not w.open then
    return app.reject(v_team.event_id, 'submit', 'DEADLINE_PASSED', 'The deadline has passed; this submission was not accepted.',
                      jsonb_build_object('type', p_type, 'at', now()));
  end if;
  -- Submitting the same text again changes nothing and stores nothing.
  select * into v_sub from public.submissions where company_id = v_company.id and type = p_type and superseded_at is null;
  if v_sub.id is not null and v_sub.content = v_draft.content then
    return app.ok(jsonb_build_object('submission', to_jsonb(v_sub), 'duplicate', true));
  end if;
  v_words := app.submission_words(p_type, v_draft.content);
  if v_words = 0 then
    return app.reject(v_team.event_id, 'submit', 'EMPTY', 'Write something before submitting.', jsonb_build_object('type', p_type));
  end if;
  if v_words > v_limit then
    return app.reject(v_team.event_id, 'submit', 'TOO_LONG', format('At most %s words (you have %s).', v_limit, v_words),
                      jsonb_build_object('type', p_type, 'words', v_words));
  end if;
  if p_type = 'PITCH' then
    v_name := app.content_field(v_draft.content, 'company_name');
    v_ticker := upper(app.content_field(v_draft.content, 'ticker'));
    if length(v_name) < 1 or length(v_name) > 60 then
      return app.reject(v_team.event_id, 'submit', 'MISSING_NAME', 'Enter the company name (up to 60 characters).');
    end if;
    if v_ticker !~ '^[A-Z]{3,4}$' then
      return app.reject(v_team.event_id, 'submit', 'BAD_TICKER', 'The ticker is 3 or 4 letters, e.g. AQS.');
    end if;
    if exists (select 1 from public.companies where event_id = v_team.event_id and ticker = v_ticker and id <> v_company.id) then
      return app.reject(v_team.event_id, 'submit', 'TICKER_TAKEN', 'Another company already uses that ticker.');
    end if;
    update public.companies set name = v_name, ticker = v_ticker where id = v_company.id;
  end if;

  update public.submissions set superseded_at = now()
   where company_id = v_company.id and type = p_type and superseded_at is null;
  insert into public.submissions (event_id, squad_id, company_id, type, content, body_text, word_count, submitted_by_team)
  values (v_team.event_id, v_squad.id, v_company.id, p_type, v_draft.content,
          app.submission_text(p_type, v_draft.content), v_words, v_team.id)
  returning * into v_sub;
  return app.ok(jsonb_build_object('submission', to_jsonb(v_sub)));
end
$$;
revoke all on function app.word_limit(public.submission_type) from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261112000028', 'prd') on conflict (version) do nothing;
commit;

-- ========== 20261112000029_memo_types.sql ==========
begin;
-- PRIMUS Round 1: the Consulting team's crisis memo is a submission type of its own, and its reputation bonus a
-- ledger kind. Enum values are added in a migration of their own so the next one can use them.

alter type public.submission_type add value if not exists 'MEMO';
alter type public.ledger_kind add value if not exists 'BONUS_MEMO';
insert into supabase_migrations.schema_migrations (version, name) values ('20261112000029', 'memo_types') on conflict (version) do nothing;
commit;

-- ========== 20261112000030_memo.sql ==========
begin;
-- PRIMUS Round 1: the Consulting team's crisis memo (submission type MEMO). Every Consulting team answers the same
-- standalone case (in prompts/MEMO.md) in up to 500 words while Product writes the PRD, by the same deadline (PITCH).
-- The AI judge scores it like any submission; the score moves no price. Released from READING, it pays the firm a
-- reputation bonus at settlement: $500 × (score − 50), from −$10,000 to +$25,000 (the plan bonus's rule).
-- A released memo score is final (like a released pitch score). Mirrors TEMPLATES, RUBRICS, RULES.WORD_LIMIT,
-- tierBp, injectionPenalty and memoBonus in packages/engine.

create or replace function app.word_limit(p_type public.submission_type)
returns integer
language sql immutable strict parallel safe
as $$
  select case p_type when 'PITCH' then 800 when 'PLAN' then 500 when 'MEMO' then 500 else 100 end
$$;

create or replace function app.template_fields(p_type public.submission_type)
returns table (ord int, key text, label text)
language sql immutable
as $$
  select t.ord, t.key, t.label from (values
    ('PITCH'::public.submission_type, 1, 'problem', 'Problem and target user'),
    ('PITCH', 2, 'solution', 'Proposed solution'),
    ('PITCH', 3, 'mvp', 'Core features and MVP scope'),
    ('PITCH', 4, 'metrics', 'Success metrics'),
    ('PITCH', 5, 'business_model', 'Business model'),
    ('PITCH', 6, 'advantage', 'Competitive edge'),
    ('PITCH', 7, 'risks', 'Key risks'),
    ('PLAN', 1, 'crisis', 'The crisis'),
    ('PLAN', 2, 'new_plan', 'The new plan'),
    ('PLAN', 3, 'money', 'The money'),
    ('PLAN', 4, 'deal', 'The rescue deal'),
    ('PLAN', 5, 'time_to_recovery', 'Time to recovery'),
    ('PLAN', 6, 'risks', 'Risks'),
    ('PLAN', 7, 'next_steps', 'Next three steps'),
    ('FLASH', 1, 'answer', 'Our answer'),
    ('MEMO', 1, 'diagnosis', 'Diagnosis'),
    ('MEMO', 2, 'options', 'Options and trade-offs'),
    ('MEMO', 3, 'recommendation', 'Recommendation'),
    ('MEMO', 4, 'numbers', 'The numbers'),
    ('MEMO', 5, 'risks', 'Risks'),
    ('MEMO', 6, 'next_steps', 'Next steps')
  ) t(type, ord, key, label)
  where t.type = p_type
$$;

create or replace function app.rubric(p_type public.submission_type)
returns jsonb
language sql immutable strict parallel safe
as $$
  select case p_type
    when 'PITCH' then '{"problem": 20, "solution": 20, "metrics": 15, "business_model": 15, "feasibility": 15,
                        "clarity": 15}'::jsonb
    when 'PLAN' then '{"solves_crisis": 25, "money_logic": 20, "funding_and_deal": 20, "time_to_recovery": 15,
                       "new_risks": 10, "next_steps": 10}'::jsonb
    when 'MEMO' then '{"diagnosis": 25, "options": 20, "recommendation": 20, "numbers": 15, "risks": 10,
                       "next_steps": 10}'::jsonb
    else '{"responds_to_news": 50, "realistic": 30, "clear": 20}'::jsonb
  end
$$;

-- tierBp: the memo moves no price.
create or replace function app.tier_bp(p_type public.submission_type, p_score integer)
returns integer
language plpgsql immutable strict parallel safe
as $$
begin
  if p_score < 0 or p_score > 100 then
    raise exception 'score must be 0–100, got %', p_score;
  end if;
  return case p_type
    when 'PITCH' then case when p_score >= 80 then 1000 when p_score >= 60 then 500 when p_score >= 50 then 0
                           when p_score >= 40 then -500 else -1000 end
    when 'PLAN' then case when p_score >= 90 then 2500 when p_score >= 80 then 2000 when p_score >= 70 then 1000
                          when p_score >= 60 then 500 when p_score >= 50 then 0 when p_score >= 40 then -1000 else -2000 end
    when 'MEMO' then 0
    else case when p_score >= 70 then 500 when p_score >= 50 then 0 else -500 end
  end;
end
$$;

-- injectionPenalty: the memo is the Consulting team's own piece and never a second offence.
create or replace function app.injection_penalty(p_type public.submission_type, p_pitch boolean, p_plan boolean, p_flash boolean)
returns integer
language sql immutable parallel safe
as $$
  select case
    when p_type = 'MEMO' then 0
    when not coalesce(case p_type when 'PITCH' then p_pitch when 'PLAN' then p_plan else p_flash end, false) then 0
    when (coalesce(p_pitch, false)::int
          + (p_type in ('PLAN', 'FLASH') and coalesce(p_plan, false))::int
          + (p_type = 'FLASH' and coalesce(p_flash, false))::int) >= 2 then 10
    else 0
  end
$$;

-- The memo closes with the pitch (the PRD).
create or replace function app.scoring_closed(p_event uuid, p_type public.submission_type)
returns boolean
language sql stable
as $$
  select app.deadline_passed(p_event, case when p_type = 'MEMO' then 'PITCH' else p_type::text end::public.deadline_code)
     and (p_type <> 'PLAN' or app.deadline_passed(p_event, 'DEAL'))
$$;

alter table public.appeals drop constraint if exists appeals_check;
alter table public.appeals add constraint appeals_check check (not after_release or type not in ('PITCH', 'MEMO'));

create or replace function app.submission_window(p_team public.teams, p_type public.submission_type, out allowed boolean, out open boolean, out deadline_code public.deadline_code)
language plpgsql stable
as $$
declare
  v_event public.events;
begin
  select * into v_event from public.events where id = p_team.event_id;
  allowed := case p_type when 'PITCH' then p_team.track = 'PRODUCT' when 'MEMO' then p_team.track = 'CONSULTING'
                   else p_team.track in ('PRODUCT', 'CONSULTING') end;
  deadline_code := case p_type when 'PITCH' then 'PITCH' when 'MEMO' then 'PITCH' when 'PLAN' then 'PLAN' else 'FLASH' end;
  -- Open from its start until its deadline, and never once the phase that publishes this work has begun
  -- (an early advance also pulls the deadline in; this is the second lock).
  open := v_event.drawn_at is not null and not app.deadline_passed(v_event.id, deadline_code) and case p_type
    when 'PITCH' then v_event.current_phase between 'SQUAD_DRAW' and 'BUILD'
    when 'MEMO' then v_event.current_phase between 'SQUAD_DRAW' and 'BUILD'
    when 'PLAN' then v_event.current_phase between 'CRISIS' and 'RESCUE_2'
    else exists (select 1 from public.bulletins b where b.event_id = v_event.id and b.kind = 'FLASH'
                    and b.published_at is not null and b.published_at <= now())
         and not app.score_released(v_event.id, 'FLASH')
  end;
end
$$;

create or replace function public.release_scores(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_unsealed int;
  v_movers jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if app.score_released(p_event, p_type) then
    return app.fail('ALREADY_RELEASED', 'These scores have already been released.');
  end if;
  select count(*) into v_unsealed from public.companies c
   where c.event_id = p_event and c.squad_id is not null
     and not exists (select 1 from public.scores s where s.company_id = c.id and s.type = p_type and s.status = 'SEALED');
  if v_unsealed > 0 then
    return app.fail('NOT_READY', format('%s companies have no sealed %s score yet.', v_unsealed, p_type));
  end if;
  -- What was sealed must still be what is judged (defence in depth: sealing waits for the deadline).
  if not app.scoring_closed(p_event, p_type) or exists (
       select 1 from public.scores s where s.event_id = p_event and s.type = p_type
          and s.submission_id is distinct from (app.current_submission(s.company_id, p_type)).id) then
    return app.fail('NOT_READY', 'A submission changed after its score was sealed; judge it again.');
  end if;
  -- The plan cap must still match the deal (a schedule shift can never reopen the deal window, but check anyway).
  if p_type = 'PLAN' and exists (
       select 1 from public.scores s where s.event_id = p_event and s.type = 'PLAN' and not s.missing
          and s.capped is distinct from not app.deal_signed_in_time(s.company_id)) then
    return app.fail('NOT_READY', 'A deal changed after its plan score was sealed; judge it again.');
  end if;
  if p_type = 'PITCH' and not app.deadline_passed(p_event, 'CALL_1') then
    return app.fail('CALL_1_OPEN', 'Pitch scores and IPO prices are released after consultant call 1 closes (23:15).');
  end if;
  if p_type = 'MEMO' then
    if v_event.current_phase not between 'READING' and 'CLOSE' then
      return app.fail('WRONG_PHASE', 'Crisis memo scores are released from READING (23:15) until the close.');
    end if;
    update public.scores set status = 'RELEASED', released_at = now(), released_by = auth.uid()
     where event_id = p_event and type = 'MEMO';
    get diagnostics v_unsealed = row_count;
    perform app.broadcast(p_event, 'verdicts', jsonb_build_object('type', p_type, 'movers', '[]'::jsonb));
    return app.ok(jsonb_build_object('released', v_unsealed));
  end if;
  if (app.open_round(p_event)).id is not null then
    return app.fail('TRADING_OPEN', 'Release scores between rounds, while trading is closed.');
  end if;
  if p_type = 'PITCH' and v_event.current_phase <> 'READING' then
    return app.fail('WRONG_PHASE', 'Pitch scores are released at the end of READING (23:15).');
  end if;
  if p_type = 'PLAN' and v_event.current_phase not in ('PLANS_PUBLISHED', 'VERDICTS') then
    return app.fail('WRONG_PHASE', 'Plan scores are released at VERDICTS (03:30).');
  end if;
  if p_type = 'FLASH' and (v_event.current_phase <> 'ROUNDS_13_21'
      or not exists (select 1 from public.rounds where event_id = p_event and number = 17 and status = 'CLEARED')) then
    return app.fail('WRONG_PHASE', 'Flash scores are released after round 17 clears (04:20).');
  end if;

  perform set_config('app.price_writer', case when p_type = 'PITCH' then 'IPO' else 'TIER' end, true);
  if p_type = 'PITCH' then
    with s as (select company_id, app.ipo_price(final_score) as price from public.scores where event_id = p_event and type = 'PITCH')
    update public.companies c set ipo_price = s.price, market_price = s.price, ai_price = s.price from s where c.id = s.company_id;
    insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after, tier_bp)
    select p_event, s.company_id, 'IPO', null, c.ipo_price, null, c.ai_price, s.tier_bp
      from public.scores s join public.companies c on c.id = s.company_id where s.event_id = p_event and s.type = 'PITCH';
  else
    insert into public.round_prices (event_id, company_id, kind, market_before, market_after, ai_before, ai_after, tier_bp)
    select p_event, c.id, case when p_type = 'PLAN' then 'PLAN_TIER' else 'FLASH_TIER' end::public.price_kind,
           c.market_price, app.apply_tier(c.market_price, s.tier_bp), c.ai_price, app.apply_tier(c.ai_price, s.tier_bp), s.tier_bp
      from public.companies c join public.scores s on s.company_id = c.id and s.type = p_type
     where c.event_id = p_event;
    update public.companies c set market_price = rp.market_after, ai_price = rp.ai_after
      from public.round_prices rp
     where c.event_id = p_event and rp.event_id = p_event and rp.company_id = c.id
       and rp.kind = case when p_type = 'PLAN' then 'PLAN_TIER' else 'FLASH_TIER' end::public.price_kind;
    perform app.recalculate_collateral(p_event);
  end if;

  update public.scores set status = 'RELEASED', released_at = now(), released_by = auth.uid()
   where event_id = p_event and type = p_type;

  if p_type = 'FLASH' then
    perform app.judge_calls(p_event, 2);
  end if;

  select jsonb_agg(m order by abs((m ->> 'tier_bp')::int) desc, m ->> 'ticker') into v_movers from (
    select jsonb_build_object('company_id', c.id, 'ticker', c.ticker, 'score', s.final_score, 'tier_bp', s.tier_bp,
                              'price', c.market_price) as m
      from public.scores s join public.companies c on c.id = s.company_id where s.event_id = p_event and s.type = p_type) x;
  perform app.broadcast(p_event, 'verdicts', jsonb_build_object('type', p_type, 'movers', coalesce(v_movers, '[]'::jsonb)));
  return app.ok(jsonb_build_object('released', jsonb_array_length(coalesce(v_movers, '[]'::jsonb))));
end
$$;

create or replace function public.rerun_judging(p_company uuid, p_type public.submission_type, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company public.companies;
  v_sub public.submissions;
  v_score public.scores;
  v_gen smallint;
  v_appeal uuid;
begin
  perform app.require_organiser();
  if length(btrim(coalesce(p_reason, ''))) < 5 then
    raise exception 'give a reason (at least 5 characters)';
  end if;
  select * into v_company from public.companies where id = p_company and squad_id is not null;
  if v_company.id is null then
    raise exception 'no such company';
  end if;
  perform 1 from public.events where id = v_company.event_id for no key update;
  if (select current_phase from public.events where id = v_company.event_id) >= 'AWARDS' then
    return app.fail('TOO_LATE', 'Appeals are decided before the awards.');
  end if;
  if not app.scoring_closed(v_company.event_id, p_type) then
    return app.fail('NOT_READY', 'A submission is judged after its deadline.');
  end if;
  v_sub := app.current_submission(p_company, p_type);
  if v_sub.id is null then
    return app.fail('NO_SUBMISSION', 'This company has no on-time submission to judge again.');
  end if;
  perform app.lock_judging(v_sub.id::text);
  if exists (select 1 from public.judge_runs where submission_id = v_sub.id and status in ('QUEUED', 'RUNNING')) then
    return app.fail('IN_PROGRESS', 'The judge is still working on this submission; wait for its runs to finish.');
  end if;
  select * into v_score from public.scores where company_id = p_company and type = p_type for no key update;
  if v_score.status = 'RELEASED' and p_type = 'MEMO' then
    return app.fail('MEMO_RELEASED', 'A released crisis memo score is final; it cannot be judged again.');
  end if;
  if v_score.status = 'RELEASED' and p_type = 'PITCH' then
    return app.fail('PITCH_RELEASED', 'A released pitch score has set the IPO price and the IPO is allocated; it cannot be judged again.');
  end if;
  if exists (select 1 from public.appeals where company_id = p_company and type = p_type and status = 'READY') then
    return app.fail('APPEAL_OPEN', 'An appeal of this score has a new score waiting: apply or dismiss it first.');
  end if;
  -- An earlier re-run whose runs failed is replaced by this one.
  update public.appeals set status = 'DISMISSED', decided_by = auth.uid(), decided_at = now(), note = 'Replaced by a new re-run.'
   where company_id = p_company and type = p_type and status = 'JUDGING';

  select coalesce(max(generation), 0) + 1 into v_gen from public.judge_runs where submission_id = v_sub.id;
  insert into public.judge_runs (event_id, submission_id, company_id, type, generation, run_no)
  select v_company.event_id, v_sub.id, p_company, p_type, v_gen, n from generate_series(1, 3) n;
  insert into public.appeals (event_id, company_id, type, submission_id, generation, after_release, reason, requested_by, old_score)
  values (v_company.event_id, p_company, p_type, v_sub.id, v_gen, coalesce(v_score.status = 'RELEASED', false), btrim(p_reason), auth.uid(),
          case when v_score.id is not null then jsonb_build_object(
            'final', v_score.final_score, 'median', v_score.median, 'tier_bp', v_score.tier_bp, 'penalty', v_score.penalty,
            'capped', v_score.capped, 'run_totals', to_jsonb(v_score.run_totals), 'generation', v_score.generation,
            'status', v_score.status) end)
  returning id into v_appeal;
  if v_score.id is not null and v_score.status <> 'RELEASED' then
    update public.scores set status = 'SCORING', updated_at = now() where id = v_score.id;
  end if;
  perform app.broadcast_staff(v_company.event_id, 'judge');
  return app.ok(jsonb_build_object('appeal_id', v_appeal, 'generation', v_gen, 'after_release', coalesce(v_score.status = 'RELEASED', false)));
end
$$;

create or replace function app.pay_consultant_bonuses(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_total bigint;
begin
  create temporary table if not exists _bonus (team_id uuid, company_id uuid, kind public.ledger_kind, amount bigint, memo text) on commit drop;
  truncate _bonus;
  insert into _bonus
  select s.consulting_team_id, c.id, 'BONUS_PLAN'::public.ledger_kind, app.plan_bonus(app.plan_score(c.id)),
         'Plan bonus: $500 × (' || app.plan_score(c.id) || ' − 50)'
    from public.squads s join public.companies c on c.squad_id = s.id where s.event_id = p_event
  union all
  select s.consulting_team_id, c.id, 'BONUS_DEAL'::public.ledger_kind, 500000, 'Deal bonus: signed by 02:45'
    from public.squads s join public.companies c on c.squad_id = s.id join public.deals d on d.squad_id = s.id
   where s.event_id = p_event and d.executed_at is not null and d.executed_at <= app.deadline(p_event, 'DEAL_BONUS')
  union all
  select s.consulting_team_id, c.id, 'BONUS_MEMO'::public.ledger_kind, app.plan_bonus(m.final_score),
         'Crisis memo bonus: $500 × (' || m.final_score || ' − 50)'
    from public.squads s join public.companies c on c.squad_id = s.id
    join public.scores m on m.company_id = c.id and m.type = 'MEMO' and m.status = 'RELEASED'
   where s.event_id = p_event
  union all
  select k.consultant_team_id, null, 'CALL_EARNINGS'::public.ledger_kind, sum(k.earnings_cents), 'Correct calls: ' || count(*) filter (where k.correct)
    from public.calls k where k.event_id = p_event group by k.consultant_team_id having sum(k.earnings_cents) > 0;

  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, memo)
  select p_event, v_txn, kind, team_id, company_id, amount, memo from _bonus where amount <> 0;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
  select p_event, v_txn, kind, null, -sum(amount), 'Paid by the exchange' from _bonus where amount <> 0 group by kind;
  update public.teams t set cash_cents = t.cash_cents + x.amount
    from (select team_id, sum(amount) as amount from _bonus group by team_id) x where t.id = x.team_id;
  select coalesce(sum(amount), 0) into v_total from _bonus;
  update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, cash_cents, details)
  select p_event, v_txn, b.kind::text, app.event_label(s.number, 'consultant ' || lower(replace(b.kind::text, '_', ' '))),
         b.company_id, b.amount, jsonb_build_object('squad', s.number)
    from _bonus b join public.squads s on s.consulting_team_id = b.team_id where b.amount <> 0;
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261112000030', 'memo') on conflict (version) do nothing;
commit;

-- ========== 20261113000031_primus_enums.sql ==========
begin;
-- PRIMUS Rounds 2 and 3 (docs/PRIMUS.md): the enum values the next migrations use. Added in a migration of their own
-- so they are committed before use. Mirrors PHASE_CODES, DEADLINE_CODES and SUBMISSION_TYPES in packages/engine.

alter type public.phase_code add value if not exists 'PRESSURE' after 'IPO';
alter type public.phase_code add value if not exists 'SATURATION' after 'PRESSURE';

alter type public.deadline_code add value if not exists 'REVEAL_1';
alter type public.deadline_code add value if not exists 'HIRE_1';
alter type public.deadline_code add value if not exists 'DUE_1';
alter type public.deadline_code add value if not exists 'RATE_1';
alter type public.deadline_code add value if not exists 'REVEAL_2';
alter type public.deadline_code add value if not exists 'HIRE_2';
alter type public.deadline_code add value if not exists 'DUE_2';
alter type public.deadline_code add value if not exists 'RATE_2';
alter type public.deadline_code add value if not exists 'REVEAL_3';
alter type public.deadline_code add value if not exists 'HIRE_3';
alter type public.deadline_code add value if not exists 'DUE_3';
alter type public.deadline_code add value if not exists 'RATE_3';
alter type public.deadline_code add value if not exists 'REVEAL_4';
alter type public.deadline_code add value if not exists 'HIRE_4';
alter type public.deadline_code add value if not exists 'DUE_4';
alter type public.deadline_code add value if not exists 'RATE_4';
alter type public.deadline_code add value if not exists 'DRAFT';
alter type public.deadline_code add value if not exists 'HIRE_5';
alter type public.deadline_code add value if not exists 'DUE_5';
alter type public.deadline_code add value if not exists 'RATE_5';

alter type public.submission_type add value if not exists 'CRISIS_1';
alter type public.submission_type add value if not exists 'CRISIS_2';
alter type public.submission_type add value if not exists 'CRISIS_3';
alter type public.submission_type add value if not exists 'CRISIS_4';
alter type public.submission_type add value if not exists 'SOLUTION';
alter type public.submission_type add value if not exists 'ADVICE_1';
alter type public.submission_type add value if not exists 'ADVICE_2';
alter type public.submission_type add value if not exists 'ADVICE_3';
alter type public.submission_type add value if not exists 'ADVICE_4';
alter type public.submission_type add value if not exists 'ADVICE_5';

alter type public.ledger_kind add value if not exists 'ESCROW_HOLD';
alter type public.ledger_kind add value if not exists 'ESCROW_RELEASE';
alter type public.ledger_kind add value if not exists 'ESCROW_REFUND';
alter type public.ledger_kind add value if not exists 'BONUS_ADVICE';
alter type public.ledger_kind add value if not exists 'INJECTION';

-- A sub-round's crisis shock and its plan tier (round_prices.subround says which sub-round; 5 = Round 3).
alter type public.price_kind add value if not exists 'SUB_SHOCK';
alter type public.price_kind add value if not exists 'SUB_TIER';
insert into supabase_migrations.schema_migrations (version, name) values ('20261113000031', 'primus_enums') on conflict (version) do nothing;
commit;

-- ========== 20261113000032_primus_rounds.sql ==========
begin;
-- PRIMUS Round 2 (docs/PRIMUS.md): the event format, the phase flow IPO → PRESSURE → SATURATION → CLOSE, the
-- sub-rounds' crisis reveals and −5% shocks, the new submission types (CRISIS_k, ADVICE_k, SOLUTION) in every rule
-- function, their windows, their judging context and their release. Mirrors packages/engine (types, submissions,
-- judge, prices, schedule). The marketplace (offers, engagements, escrow, ratings) is in the next migration.

-- ───────────────────────────── Patching a function in place ─────────────────────────────
-- Several long functions need one line changed. Rewriting them whole would copy hundreds of lines, so the current
-- definition is read back, the line replaced, and the definition executed again (grants and settings are kept).

create or replace function app.patch_functions(p_from text, p_to text, p_expect int default 1)
returns int
language plpgsql
as $$
declare
  f oid;
  d text;
  n int := 0;
begin
  for f in select p.oid from pg_proc p join pg_namespace s on s.oid = p.pronamespace
            where s.nspname in ('app', 'public') and p.prokind = 'f' and strpos(p.prosrc, p_from) > 0
              and p.proname <> 'patch_functions' loop
    d := pg_get_functiondef(f);
    execute replace(d, p_from, p_to);
    n := n + 1;
  end loop;
  if n < p_expect then
    raise exception 'patch_functions: expected % function(s) containing %, found %', p_expect, left(p_from, 60), n;
  end if;
  return n;
end
$$;
revoke all on function app.patch_functions(text, text, int) from public, anon, authenticated;

-- ───────────────────────────── Kinds and sub-rounds of a type ─────────────────────────────

create or replace function app.submission_kind(p_type public.submission_type)
returns text
language sql immutable strict parallel safe
as $$
  select regexp_replace(p_type::text, '_[0-9]$', '')
$$;

-- 1–4 for CRISIS_k and ADVICE_k, 5 for SOLUTION and ADVICE_5, null for the classic types.
create or replace function app.subround_of(p_type public.submission_type)
returns smallint
language sql immutable strict parallel safe
as $$
  select case when p_type = 'SOLUTION' then 5::smallint
              when p_type::text ~ '^(CRISIS|ADVICE)_[0-9]$' then right(p_type::text, 1)::smallint end
$$;

create or replace function app.plan_type(p_k int)
returns public.submission_type
language sql immutable strict parallel safe
as $$
  select case when p_k = 5 then 'SOLUTION' else 'CRISIS_' || p_k end::public.submission_type
$$;

create or replace function app.advice_type(p_k int)
returns public.submission_type
language sql immutable strict parallel safe
as $$
  select ('ADVICE_' || p_k)::public.submission_type
$$;

-- The deadline that closes a type (as submissionDeadline in the engine).
create or replace function app.submission_deadline(p_type public.submission_type)
returns public.deadline_code
language sql immutable strict parallel safe
as $$
  select case when p_type in ('PITCH', 'MEMO') then 'PITCH'
              when app.subround_of(p_type) is not null then 'DUE_' || app.subround_of(p_type)
              else p_type::text end::public.deadline_code
$$;

-- ───────────────────────────── Rules for the new types ─────────────────────────────

create or replace function app.word_limit(p_type public.submission_type)
returns integer
language sql immutable strict parallel safe
as $$
  select case app.submission_kind(p_type) when 'PITCH' then 800 when 'PLAN' then 500 when 'MEMO' then 500
              when 'CRISIS' then 500 when 'SOLUTION' then 600 when 'ADVICE' then 500 else 100 end
$$;

create or replace function app.template_fields(p_type public.submission_type)
returns table (ord int, key text, label text)
language sql immutable
as $$
  select t.ord, t.key, t.label from (values
    ('PITCH', 1, 'problem', 'Problem and target user'),
    ('PITCH', 2, 'solution', 'Proposed solution'),
    ('PITCH', 3, 'mvp', 'Core features and MVP scope'),
    ('PITCH', 4, 'metrics', 'Success metrics'),
    ('PITCH', 5, 'business_model', 'Business model'),
    ('PITCH', 6, 'advantage', 'Competitive edge'),
    ('PITCH', 7, 'risks', 'Key risks'),
    ('PLAN', 1, 'crisis', 'The crisis'),
    ('PLAN', 2, 'new_plan', 'The new plan'),
    ('PLAN', 3, 'money', 'The money'),
    ('PLAN', 4, 'deal', 'The rescue deal'),
    ('PLAN', 5, 'time_to_recovery', 'Time to recovery'),
    ('PLAN', 6, 'risks', 'Risks'),
    ('PLAN', 7, 'next_steps', 'Next three steps'),
    ('FLASH', 1, 'answer', 'Our answer'),
    ('MEMO', 1, 'diagnosis', 'Diagnosis'),
    ('MEMO', 2, 'options', 'Options and trade-offs'),
    ('MEMO', 3, 'recommendation', 'Recommendation'),
    ('MEMO', 4, 'numbers', 'The numbers'),
    ('MEMO', 5, 'risks', 'Risks'),
    ('MEMO', 6, 'next_steps', 'Next steps'),
    ('CRISIS', 1, 'impact', 'The crisis and what it does to us'),
    ('CRISIS', 2, 'response', 'Our response'),
    ('CRISIS', 3, 'money', 'The money'),
    ('CRISIS', 4, 'advice_used', 'What we take from our consultant'),
    ('CRISIS', 5, 'time_to_recovery', 'Time to recovery'),
    ('CRISIS', 6, 'risks', 'New risks'),
    ('CRISIS', 7, 'next_steps', 'Next steps'),
    ('SOLUTION', 1, 'solution', 'Our solution'),
    ('SOLUTION', 2, 'fit', 'Why it fits the statement'),
    ('SOLUTION', 3, 'differentiation', 'How we stand apart'),
    ('SOLUTION', 4, 'plan', 'How we will build it'),
    ('SOLUTION', 5, 'impact', 'Business impact'),
    ('SOLUTION', 6, 'risks', 'Risks'),
    ('ADVICE', 1, 'diagnosis', 'Diagnosis'),
    ('ADVICE', 2, 'advice', 'What to do'),
    ('ADVICE', 3, 'evidence', 'Evidence and numbers'),
    ('ADVICE', 4, 'fit', 'Why it fits your company')
  ) t(kind, ord, key, label)
  where t.kind = app.submission_kind(p_type)
$$;

create or replace function app.rubric(p_type public.submission_type)
returns jsonb
language sql immutable strict parallel safe
as $$
  select case app.submission_kind(p_type)
    when 'PITCH' then '{"problem": 20, "solution": 20, "metrics": 15, "business_model": 15, "feasibility": 15,
                        "clarity": 15}'::jsonb
    when 'PLAN' then '{"solves_crisis": 25, "money_logic": 20, "funding_and_deal": 20, "time_to_recovery": 15,
                       "new_risks": 10, "next_steps": 10}'::jsonb
    when 'MEMO' then '{"diagnosis": 25, "options": 20, "recommendation": 20, "numbers": 15, "risks": 10,
                       "next_steps": 10}'::jsonb
    when 'CRISIS' then '{"solves_crisis": 25, "money_logic": 20, "consultant_advice": 15, "time_to_recovery": 15,
                         "new_risks": 15, "next_steps": 10}'::jsonb
    when 'SOLUTION' then '{"fit": 25, "differentiation": 20, "feasibility": 20, "business_impact": 20,
                           "clarity": 15}'::jsonb
    when 'ADVICE' then '{"diagnosis": 25, "actionable_advice": 30, "evidence": 20, "fit": 15, "clarity": 10}'::jsonb
    else '{"responds_to_news": 50, "realistic": 30, "clear": 20}'::jsonb
  end
$$;

-- CRISIS_k and SOLUTION use the plan's tier table; ADVICE (like MEMO) moves no price.
create or replace function app.tier_bp(p_type public.submission_type, p_score integer)
returns integer
language plpgsql immutable strict parallel safe
as $$
begin
  if p_score < 0 or p_score > 100 then
    raise exception 'score must be 0–100, got %', p_score;
  end if;
  return case app.submission_kind(p_type)
    when 'PITCH' then case when p_score >= 80 then 1000 when p_score >= 60 then 500 when p_score >= 50 then 0
                           when p_score >= 40 then -500 else -1000 end
    when 'MEMO' then 0
    when 'ADVICE' then 0
    when 'FLASH' then case when p_score >= 70 then 500 when p_score >= 50 then 0 else -500 end
    else case when p_score >= 90 then 2500 when p_score >= 80 then 2000 when p_score >= 70 then 1000
              when p_score >= 60 then 500 when p_score >= 50 then 0 when p_score >= 40 then -1000 else -2000 end
  end;
end
$$;

-- Score functions call the company-level penalty below (patched before it exists, so it is not patched itself).
select app.patch_functions(
  'app.injection_penalty(p_type, app.offended(p_company, ''PITCH''), app.offended(p_company, ''PLAN''), app.offended(p_company, ''FLASH''))',
  'app.company_injection_penalty(p_company, p_type)');

-- The injection penalty of a company's submission, from what it was caught doing before (the engine's chains:
-- PITCH → PLAN → FLASH, and PITCH → CRISIS_1…4 → SOLUTION; memos never count).
create or replace function app.company_injection_penalty(p_company uuid, p_type public.submission_type)
returns integer
language plpgsql stable
as $$
declare
  v_chain public.submission_type[];
  v_count int;
begin
  if app.submission_kind(p_type) in ('MEMO', 'ADVICE') or not coalesce(app.offended(p_company, p_type), false) then
    return 0;
  end if;
  if app.submission_kind(p_type) in ('PITCH', 'PLAN', 'FLASH') then
    return app.injection_penalty(p_type, app.offended(p_company, 'PITCH'), app.offended(p_company, 'PLAN'), app.offended(p_company, 'FLASH'));
  end if;
  v_chain := array['PITCH', 'CRISIS_1', 'CRISIS_2', 'CRISIS_3', 'CRISIS_4', 'SOLUTION']::public.submission_type[];
  select count(*) into v_count from unnest(v_chain[1:array_position(v_chain, p_type)]) t
   where coalesce(app.offended(p_company, t), false);
  return case when v_count >= 2 then 10 else 0 end;
end
$$;


create or replace function app.scoring_closed(p_event uuid, p_type public.submission_type)
returns boolean
language sql stable
as $$
  select app.deadline_passed(p_event, app.submission_deadline(p_type))
     and (p_type <> 'PLAN' or app.deadline_passed(p_event, 'DEAL'))
$$;

-- ───────────────────────────── The event format and the phase flow ─────────────────────────────

alter table public.events add column if not exists format text not null default 'CLASSIC' check (format in ('CLASSIC', 'PRIMUS'));

-- The classic order (the PRIMUS phases are never next in a classic night).
create or replace function app.phase_after(p_phase public.phase_code)
returns public.phase_code
language sql immutable
as $$
  select x from unnest(enum_range(null::public.phase_code)) x
   where x > p_phase and x not in ('PRESSURE', 'SATURATION') order by x limit 1
$$;

-- The event's own next phase: the next row of its schedule.
create or replace function app.phase_after(p_event uuid, p_phase public.phase_code)
returns public.phase_code
language sql stable
as $$
  select coalesce((select min(code) from public.phases where event_id = p_event and code > p_phase), app.phase_after(p_phase))
$$;

select app.patch_functions('app.phase_after(v_event.current_phase)', 'app.phase_after(v_event.id, v_event.current_phase)', 3);

-- ───────────────────────────── Rounds ─────────────────────────────

alter table public.rounds drop constraint if exists rounds_number_check;
alter table public.rounds add constraint rounds_number_check check (number between 1 and 60);
alter table public.rounds drop constraint if exists rounds_phase_check;
alter table public.rounds add constraint rounds_phase_check
  check (phase in ('ROUNDS_1_4', 'RESCUE_1', 'RESCUE_2', 'ROUNDS_13_21', 'PRESSURE', 'SATURATION'));
-- A round that opens only once these scores are released (the last trading window of each sub-round).
alter table public.rounds add column if not exists waits_for public.submission_type;

select app.patch_functions(
  'exit when r.number = 18 and not app.score_released(p_event, ''FLASH'');',
  'exit when r.number = 18 and v_event.format = ''CLASSIC'' and not app.score_released(p_event, ''FLASH'');
      exit when r.waits_for is not null and not app.score_released(p_event, r.waits_for);');

-- ───────────────────────────── Sub-rounds ─────────────────────────────

create table public.subrounds (
  event_id uuid not null references public.events (id) on delete cascade,
  k smallint not null check (k between 1 and 5),
  revealed_at timestamptz,
  hiring_closed_at timestamptz,
  due_closed_at timestamptz,
  rated_at timestamptz,
  primary key (event_id, k)
);
alter table public.subrounds enable row level security;
create policy subrounds_read on public.subrounds for select to authenticated using (event_id = app.my_event_id() or app.is_staff());

-- Each company's crisis card in each Round 2 sub-round.
create table public.subround_crises (
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  k smallint not null check (k between 1 and 4),
  crisis_card_id uuid not null references public.crisis_cards (id),
  primary key (company_id, k)
);
create index subround_crises_event_idx on public.subround_crises (event_id, k);
alter table public.subround_crises enable row level security;
-- Public once revealed (like the classic crisis cards).
create policy subround_crises_read on public.subround_crises for select to authenticated
  using (event_id = app.my_event_id() or app.is_staff());

alter table public.round_prices add column if not exists subround smallint check (subround between 1 and 5);
drop index if exists public.round_prices_once_uq;
create unique index round_prices_once_uq on public.round_prices (company_id, kind, coalesce(subround, 0)) where kind <> 'CLEARING';

-- Reveal sub-round k: every company gets a crisis card (drawn from the deck so several companies share a category),
-- every price falls 5%, and a bulletin says so. Once only.
create or replace function app.reveal_subround(p_event uuid, p_k int)
returns boolean
language plpgsql
as $$
declare
  v_event public.events;
  v_seed text;
  v_cards text[];
  v_n int;
begin
  select * into v_event from public.events where id = p_event for no key update;
  insert into public.subrounds (event_id, k) values (p_event, p_k) on conflict do nothing;
  if (select revealed_at from public.subrounds where event_id = p_event and k = p_k) is not null then
    return false;
  end if;
  if not exists (select 1 from public.crisis_cards where event_id = p_event) then
    raise exception 'the crisis deck is empty';
  end if;
  select seed into v_seed from public.event_secrets where event_id = p_event;
  select count(*) into v_n from public.squads where event_id = p_event;
  v_cards := app.lottery_crises(app.sha256_hex(coalesce(v_seed, p_event::text) || coalesce(v_event.dice, '') || ':crisis:' || p_k), v_n,
    (select jsonb_agg(jsonb_build_object('id', id::text, 'category', category, 'number', number) order by category, number)
       from public.crisis_cards where event_id = p_event));
  insert into public.subround_crises (event_id, company_id, k, crisis_card_id)
  select p_event, c.id, p_k, v_cards[s.number]::uuid
    from public.companies c join public.squads s on s.id = c.squad_id where c.event_id = p_event;

  perform set_config('app.price_writer', 'CRISIS', true);
  insert into public.round_prices (event_id, company_id, kind, subround, market_before, market_after, ai_before, ai_after, tier_bp)
  select p_event, c.id, 'SUB_SHOCK', p_k, c.market_price, app.apply_tier(c.market_price, -500),
         c.ai_price, app.apply_tier(c.ai_price, -500), -500
    from public.companies c where c.event_id = p_event and c.market_price is not null;
  update public.companies c set market_price = rp.market_after, ai_price = rp.ai_after
    from public.round_prices rp
   where c.event_id = p_event and rp.event_id = p_event and rp.company_id = c.id and rp.kind = 'SUB_SHOCK' and rp.subround = p_k;
  perform app.recalculate_collateral(p_event);

  update public.subrounds set revealed_at = now() where event_id = p_event and k = p_k;
  insert into public.bulletins (event_id, kind, title, body, published_at)
  values (p_event, 'CRISIS', format('Crisis %s: every company is hit', p_k),
          'Each company has a new crisis card. All share prices fell 5% and trading is halted for 5 minutes. '
          || 'Product teams: hire a firm, then write your response plan before the due time.', now());
  perform app.broadcast(p_event, 'subround', jsonb_build_object('k', p_k, 'step', 'reveal'));
  return true;
end
$$;
revoke all on function app.reveal_subround(uuid, int) from public, anon, authenticated;

-- The PRIMUS part of the heartbeat. Later migrations add the hiring, due and rating steps.
create or replace function app.primus_tick(p_event uuid)
returns text[]
language plpgsql
as $$
declare
  v_event public.events;
  v_actions text[] := '{}';
  k int;
begin
  select * into v_event from public.events where id = p_event;
  if v_event.format <> 'PRIMUS' or v_event.current_phase <> 'PRESSURE' then
    return v_actions;
  end if;
  for k in 1..4 loop
    if app.deadline_passed(p_event, ('REVEAL_' || k)::public.deadline_code) and app.reveal_subround(p_event, k) then
      v_actions := v_actions || ('revealed crisis ' || k);
    end if;
  end loop;
  return v_actions;
end
$$;
revoke all on function app.primus_tick(uuid) from public, anon, authenticated;

select app.patch_functions(
  '  if v_event.auto_advance then
    select * into v_phase from public.phases where event_id = p_event and code = v_event.current_phase;',
  '  if v_event.format = ''PRIMUS'' then
    v_actions := v_actions || app.primus_tick(p_event);
  end if;

  if v_event.auto_advance then
    select * into v_phase from public.phases where event_id = p_event and code = v_event.current_phase;');

-- Entering PRESSURE reveals crisis 1 as soon as its time has come (the tick does it otherwise); entering SATURATION
-- runs Round 3's start (the Finance injection, in a later migration).
create or replace function app.enter_saturation(p_event uuid)
returns void
language plpgsql
as $$
begin
  null;
end
$$;
revoke all on function app.enter_saturation(uuid) from public, anon, authenticated;

select app.patch_functions(
  '    when ''CRISIS'' then perform app.apply_crisis(p_event);',
  '    when ''CRISIS'' then perform app.apply_crisis(p_event);
    when ''PRESSURE'' then perform app.primus_tick(p_event);
    when ''SATURATION'' then perform app.enter_saturation(p_event);');

-- ───────────────────────────── Submission windows ─────────────────────────────

-- Is sub-round k's work open now (Round 2: from its reveal to its due time, in PRESSURE; Round 3: from the end of
-- the draft to its due time, in SATURATION)?
create or replace function app.subround_open(p_event uuid, p_k int)
returns boolean
language sql stable
as $$
  select e.format = 'PRIMUS'
     and not app.deadline_passed(e.id, ('DUE_' || p_k)::public.deadline_code)
     and case when p_k = 5 then e.current_phase = 'SATURATION' and app.deadline_passed(e.id, 'DRAFT')
              else e.current_phase = 'PRESSURE'
                   and exists (select 1 from public.subrounds s where s.event_id = e.id and s.k = p_k and s.revealed_at is not null) end
    from public.events e where e.id = p_event
$$;

create or replace function app.submission_window(p_team public.teams, p_type public.submission_type, out allowed boolean, out open boolean, out deadline_code public.deadline_code)
language plpgsql stable
as $$
declare
  v_event public.events;
begin
  select * into v_event from public.events where id = p_team.event_id;
  deadline_code := app.submission_deadline(p_type);
  if app.subround_of(p_type) is not null then
    -- The Product team writes its own plan and solution; a firm writes advice (and co-edits a solution) through
    -- save_draft_for / submit_for, for a client that hired it.
    allowed := p_team.track = 'PRODUCT' and app.submission_kind(p_type) in ('CRISIS', 'SOLUTION');
    open := v_event.drawn_at is not null and app.subround_open(v_event.id, app.subround_of(p_type));
    return;
  end if;
  allowed := case p_type when 'PITCH' then p_team.track = 'PRODUCT' when 'MEMO' then p_team.track = 'CONSULTING'
                   else p_team.track in ('PRODUCT', 'CONSULTING') end;
  open := v_event.drawn_at is not null and not app.deadline_passed(v_event.id, deadline_code) and case p_type
    when 'PITCH' then v_event.current_phase between 'SQUAD_DRAW' and 'BUILD'
    when 'MEMO' then v_event.current_phase between 'SQUAD_DRAW' and 'BUILD'
    when 'PLAN' then v_event.current_phase between 'CRISIS' and 'RESCUE_2'
    else exists (select 1 from public.bulletins b where b.event_id = v_event.id and b.kind = 'FLASH'
                    and b.published_at is not null and b.published_at <= now())
         and not app.score_released(v_event.id, 'FLASH')
  end;
end
$$;

-- ───────────────────────────── Release ─────────────────────────────

-- Releasing a PRIMUS type: plans move the price by their tier (Round 3: scaled by rank, in a later migration);
-- advice moves no price (the firm's bonus is paid by the marketplace migration's hook).
create or replace function app.release_primus(p_event uuid, p_type public.submission_type)
returns jsonb
language plpgsql
as $$
declare
  v_event public.events;
  v_k int := app.subround_of(p_type);
  v_movers jsonb;
begin
  select * into v_event from public.events where id = p_event;
  if v_event.current_phase not in ('PRESSURE', 'SATURATION', 'CLOSE') then
    return app.fail('WRONG_PHASE', 'Round 2 and Round 3 scores are released during those rounds.');
  end if;
  if app.submission_kind(p_type) = 'ADVICE' then
    if not app.deadline_passed(p_event, ('RATE_' || v_k)::public.deadline_code) then
      return app.fail('RATINGS_OPEN', 'Advice scores are released once the clients'' ratings have closed.');
    end if;
    update public.scores set status = 'RELEASED', released_at = now(), released_by = auth.uid()
     where event_id = p_event and type = p_type;
    perform app.after_advice_release(p_event, v_k);
    perform app.broadcast(p_event, 'verdicts', jsonb_build_object('type', p_type, 'movers', '[]'::jsonb));
    return app.ok(jsonb_build_object('released', (select count(*) from public.scores where event_id = p_event and type = p_type)));
  end if;
  if (app.open_round(p_event)).id is not null then
    return app.fail('TRADING_OPEN', 'Release scores between rounds, while trading is closed.');
  end if;
  perform set_config('app.price_writer', 'TIER', true);
  insert into public.round_prices (event_id, company_id, kind, subround, market_before, market_after, ai_before, ai_after, tier_bp)
  select p_event, c.id, 'SUB_TIER', v_k, c.market_price, app.apply_tier(c.market_price, t.bp), c.ai_price,
         app.apply_tier(c.ai_price, t.bp), t.bp
    from public.companies c
    join lateral (select app.release_tier_bp(c.id, p_type) as bp) t on true
   where c.event_id = p_event and c.market_price is not null
     and exists (select 1 from public.scores s where s.company_id = c.id and s.type = p_type);
  update public.companies c set market_price = rp.market_after, ai_price = rp.ai_after
    from public.round_prices rp
   where c.event_id = p_event and rp.event_id = p_event and rp.company_id = c.id and rp.kind = 'SUB_TIER' and rp.subround = v_k;
  perform app.recalculate_collateral(p_event);
  update public.scores set status = 'RELEASED', released_at = now(), released_by = auth.uid()
   where event_id = p_event and type = p_type;

  select jsonb_agg(m order by abs((m ->> 'tier_bp')::int) desc, m ->> 'ticker') into v_movers from (
    select jsonb_build_object('company_id', c.id, 'ticker', c.ticker, 'score', s.final_score, 'tier_bp', rp.tier_bp,
                              'price', c.market_price) as m
      from public.scores s join public.companies c on c.id = s.company_id
      left join public.round_prices rp on rp.company_id = c.id and rp.kind = 'SUB_TIER' and rp.subround = v_k
     where s.event_id = p_event and s.type = p_type) x;
  perform app.broadcast(p_event, 'verdicts', jsonb_build_object('type', p_type, 'movers', coalesce(v_movers, '[]'::jsonb)));
  return app.ok(jsonb_build_object('released', jsonb_array_length(coalesce(v_movers, '[]'::jsonb))));
end
$$;
revoke all on function app.release_primus(uuid, public.submission_type) from public, anon, authenticated;

-- The price move a released plan gives its company (Round 3 scales it by rank in a later migration).
create or replace function app.release_tier_bp(p_company uuid, p_type public.submission_type)
returns integer
language sql stable
as $$
  select coalesce((select s.tier_bp from public.scores s where s.company_id = p_company and s.type = p_type), 0)
$$;

-- Paid by the marketplace migration (the firm's reputation bonus); nothing until then.
create or replace function app.after_advice_release(p_event uuid, p_k int)
returns void
language plpgsql
as $$
begin
  null;
end
$$;
revoke all on function app.after_advice_release(uuid, int) from public, anon, authenticated;

select app.patch_functions(
  '  if (app.open_round(p_event)).id is not null then
    return app.fail(''TRADING_OPEN'', ''Release scores between rounds, while trading is closed.'');
  end if;
  if p_type = ''PITCH'' and v_event.current_phase <> ''READING'' then',
  '  if app.subround_of(p_type) is not null then
    return app.release_primus(p_event, p_type);
  end if;
  if (app.open_round(p_event)).id is not null then
    return app.fail(''TRADING_OPEN'', ''Release scores between rounds, while trading is closed.'');
  end if;
  if p_type = ''PITCH'' and v_event.current_phase <> ''READING'' then');

-- ───────────────────────────── Judging context ─────────────────────────────

-- The client's crisis card in sub-round k, as the judge's context.
create or replace function app.subround_card(p_company uuid, p_k int)
returns jsonb
language sql stable
as $$
  select jsonb_build_object('category', k.category, 'title', k.title, 'body', k.body)
    from public.subround_crises x join public.crisis_cards k on k.id = x.crisis_card_id
   where x.company_id = p_company and x.k = p_k
$$;

-- What a PRIMUS submission is judged with: the PRD, the sub-round's crisis card (Round 3: the problem statement,
-- added by a later migration) and, for a plan or solution, the hired firm's advice memo.
create or replace function app.primus_judge_context(p_company uuid, p_type public.submission_type)
returns jsonb
language plpgsql stable
as $$
declare
  v_k int := app.subround_of(p_type);
  v_out jsonb;
begin
  v_out := jsonb_build_object('pitch_text', (app.current_submission(p_company, 'PITCH')).body_text);
  if v_k between 1 and 4 then
    v_out := v_out || jsonb_build_object('crisis_card', app.subround_card(p_company, v_k));
  else
    v_out := v_out || jsonb_build_object('statement', app.company_statement(p_company));
  end if;
  if app.submission_kind(p_type) in ('CRISIS', 'SOLUTION') then
    v_out := v_out || jsonb_build_object('advice_text', (app.current_submission(p_company, app.advice_type(v_k))).body_text);
  end if;
  return v_out;
end
$$;

-- The problem statement a company drafted in Round 3 (a later migration fills it in).
create or replace function app.company_statement(p_company uuid)
returns jsonb
language sql stable
as $$
  select null::jsonb
$$;

select app.patch_functions(
  '  elsif v_run.type = ''FLASH'' then
    v_out := v_out || jsonb_build_object(''bulletin'', (',
  '  elsif app.subround_of(v_run.type) is not null then
    v_out := v_out || app.primus_judge_context(v_company.id, v_run.type);
  elsif v_run.type = ''FLASH'' then
    v_out := v_out || jsonb_build_object(''bulletin'', (');

-- ───────────────────────────── Seeding a PRIMUS event ─────────────────────────────

create or replace function public.seed_event(p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_e jsonb := p -> 'event';
  v_event uuid;
  v_rehearsal boolean := coalesce((v_e ->> 'is_rehearsal')::boolean, false);
  v_team jsonb;
  v_staff jsonb;
  v_team_id uuid;
  v_n_product int;
  v_n_consulting int;
  v_n_finance int;
  v_start bigint;
  v_txn uuid;
begin
  perform set_config('app.actor', 'seed', true);

  select count(*) filter (where x ->> 'track' = 'PRODUCT'),
         count(*) filter (where x ->> 'track' = 'CONSULTING'),
         count(*) filter (where x ->> 'track' = 'FINANCE')
    into v_n_product, v_n_consulting, v_n_finance
    from jsonb_array_elements(coalesce(p -> 'teams', '[]')) x;

  if not (v_n_product = v_n_consulting and v_n_consulting = v_n_finance) then
    raise exception 'each track needs the same number of teams (got % product, % consulting, % finance)',
      v_n_product, v_n_consulting, v_n_finance;
  end if;
  if v_n_product not between 3 and 50 then
    raise exception 'between 3 and 50 teams per track are needed (got %)', v_n_product;
  end if;
  if not v_rehearsal and v_n_product <> 50 then
    raise exception 'the live event needs exactly 50 teams per track (got %)', v_n_product;
  end if;

  insert into public.events (slug, name, is_rehearsal, clock_speed, timezone, starts_at, seed_commitment, format)
  values (
    v_e ->> 'slug',
    v_e ->> 'name',
    v_rehearsal,
    coalesce((v_e ->> 'clock_speed')::int, 1),
    coalesce(v_e ->> 'timezone', 'Asia/Kolkata'),
    (v_e ->> 'starts_at')::timestamptz,
    nullif(v_e ->> 'seed_commitment', ''),
    coalesce(nullif(v_e ->> 'format', ''), 'CLASSIC')
  )
  returning id into v_event;

  insert into public.phases (event_id, seq, code, starts_at, ends_at)
  select v_event, (x ->> 'seq')::smallint, (x ->> 'code')::public.phase_code,
         (x ->> 'starts_at')::timestamptz, (x ->> 'ends_at')::timestamptz
    from jsonb_array_elements(p -> 'schedule' -> 'phases') x;

  insert into public.rounds (event_id, number, phase, opens_at, closes_at, waits_for)
  select v_event, (x ->> 'number')::smallint, (x ->> 'phase')::public.phase_code,
         (x ->> 'opens_at')::timestamptz, (x ->> 'closes_at')::timestamptz,
         nullif(x ->> 'waits_for', '')::public.submission_type
    from jsonb_array_elements(p -> 'schedule' -> 'rounds') x;

  insert into public.deadlines (event_id, code, at)
  select v_event, (x ->> 'code')::public.deadline_code, (x ->> 'at')::timestamptz
    from jsonb_array_elements(p -> 'schedule' -> 'deadlines') x;

  for v_team in select * from jsonb_array_elements(p -> 'teams') loop
    insert into public.teams (event_id, code, track, name)
    values (v_event, v_team ->> 'code', (v_team ->> 'track')::public.track, v_team ->> 'name')
    returning id into v_team_id;

    insert into public.accounts (user_id, role, team_id, display_name)
    values ((v_team ->> 'user_id')::uuid, 'TEAM', v_team_id, v_team ->> 'code');

    insert into public.members (event_id, team_id, full_name, roll_number)
    select v_event, v_team_id, m ->> 'full_name', nullif(m ->> 'roll_number', '')
      from jsonb_array_elements(coalesce(v_team -> 'members', '[]')) m;

    if v_team ->> 'track' = 'PRODUCT' then
      insert into public.companies (event_id, product_team_id) values (v_event, v_team_id);
    end if;

    v_start := coalesce((p -> 'starting_cash_cents' ->> (v_team ->> 'track'))::bigint, 0);
    if v_start <> 0 then
      v_txn := gen_random_uuid();
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
      values (v_event, v_txn, 'STARTING_CASH', v_team_id, v_start, 'Starting cash'),
             (v_event, v_txn, 'STARTING_CASH', null, -v_start, 'Starting cash');
      update public.teams set cash_cents = cash_cents + v_start where id = v_team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents - v_start where id = v_event;
    end if;
  end loop;

  -- Staff accounts are global (they also run the rehearsal event).
  for v_staff in select * from jsonb_array_elements(coalesce(p -> 'staff', '[]')) loop
    if (v_staff ->> 'role') not in ('ORGANISER', 'FAIRNESS', 'DISPLAY') then
      raise exception 'staff role must be ORGANISER, FAIRNESS or DISPLAY (got %)', v_staff ->> 'role';
    end if;
    if exists (select 1 from public.accounts a
               where a.user_id = (v_staff ->> 'user_id')::uuid and a.role = 'TEAM') then
      raise exception 'staff account % is already a team login', v_staff ->> 'display_name';
    end if;
    insert into public.accounts (user_id, role, display_name, roll_number)
    values ((v_staff ->> 'user_id')::uuid, (v_staff ->> 'role')::public.account_role,
            v_staff ->> 'display_name', nullif(v_staff ->> 'roll_number', ''))
    on conflict (user_id) do update
      set role = excluded.role, display_name = excluded.display_name, roll_number = excluded.roll_number;
  end loop;

  insert into public.problem_cards (event_id, number, sector, title, body)
  select v_event, (x ->> 'number')::smallint, x ->> 'sector', x ->> 'title', x ->> 'body'
    from jsonb_array_elements(coalesce(p -> 'problem_cards', '[]')) x;

  insert into public.crisis_cards (event_id, category, number, title, body)
  select v_event, x ->> 'category', coalesce((x ->> 'number')::smallint, 1), x ->> 'title', x ->> 'body'
    from jsonb_array_elements(coalesce(p -> 'crisis_cards', '[]')) x;

  return v_event;
end
$$;
revoke all on function public.seed_event(jsonb) from public, anon, authenticated;
grant execute on function public.seed_event(jsonb) to service_role;

revoke all on function app.submission_kind(public.submission_type), app.subround_of(public.submission_type),
  app.plan_type(int), app.advice_type(int), app.submission_deadline(public.submission_type),
  app.company_injection_penalty(uuid, public.submission_type), app.phase_after(uuid, public.phase_code),
  app.subround_open(uuid, int), app.release_tier_bp(uuid, public.submission_type), app.subround_card(uuid, int),
  app.primus_judge_context(uuid, public.submission_type), app.company_statement(uuid)
  from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261113000032', 'primus_rounds') on conflict (version) do nothing;
commit;

-- ========== 20261113000033_marketplace.sql ==========
begin;
-- PRIMUS marketplace (docs/PRIMUS.md): from Round 2, Product teams hire Consulting firms for one sub-round at a time.
-- A firm keeps a profile (specialities, rate card, Round 3 asking fee). A company sends an offer (cash and/or
-- shares); the firm accepts, counters or declines; each side may counter at most 3 times. Accepting is binding: the
-- cash goes into escrow, held by the exchange. At the due time the escrow is paid to the firm if its advice memo is
-- in, refunded otherwise (shares move with it). The client then rates the firm 1–5 (a missing rating counts as 3).
-- When the advice scores are released the firm earns $500 × (score − 50) (clamped like the plan bonus) plus
-- $1,000 × (rating − 3). Capacity: one firm per company and at most two clients per firm, per sub-round.

create table public.firm_profiles (
  team_id uuid primary key references public.teams (id) on delete cascade,
  event_id uuid not null references public.events (id) on delete cascade,
  headline text not null default '' check (length(headline) <= 140),
  specialities text[] not null default '{}' check (cardinality(specialities) <= 8),
  rate_card text not null default '' check (length(rate_card) <= 600),
  asking_cents bigint not null default 0 check (asking_cents between 0 and 100000000),
  updated_at timestamptz not null default now()
);
alter table public.firm_profiles enable row level security;
create policy firm_profiles_read on public.firm_profiles for select to authenticated
  using (event_id = app.my_event_id() or app.is_staff());

create table public.offers (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  k smallint not null check (k between 1 and 5),
  company_id uuid not null references public.companies (id) on delete cascade,
  firm_team_id uuid not null references public.teams (id) on delete cascade,
  cash_cents bigint not null check (cash_cents >= 0),
  shares integer not null check (shares >= 0),
  note text not null default '' check (length(note) <= 300),
  status text not null default 'OPEN' check (status in ('OPEN', 'ACCEPTED', 'DECLINED', 'WITHDRAWN', 'LAPSED')),
  -- Whose move it is while open.
  turn text not null default 'FIRM' check (turn in ('FIRM', 'COMPANY')),
  company_counters smallint not null default 0,
  firm_counters smallint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  decided_at timestamptz,
  check (cash_cents > 0 or shares > 0)
);
create unique index offers_open_uq on public.offers (company_id, firm_team_id, k) where status = 'OPEN';
create index offers_firm_idx on public.offers (firm_team_id, k);
alter table public.offers enable row level security;
-- The two sides (and staff) see an offer.
create policy offers_read on public.offers for select to authenticated using (
  app.is_staff() or firm_team_id = app.my_team_id()
  or exists (select 1 from public.companies c where c.id = company_id and c.product_team_id = app.my_team_id()));

create table public.engagements (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  k smallint not null check (k between 1 and 5),
  company_id uuid not null references public.companies (id) on delete cascade,
  firm_team_id uuid not null references public.teams (id) on delete cascade,
  offer_id uuid references public.offers (id) on delete set null,
  cash_cents bigint not null check (cash_cents >= 0),
  shares integer not null check (shares >= 0),
  escrow text not null default 'HELD' check (escrow in ('HELD', 'RELEASED', 'REFUNDED')),
  rating smallint check (rating between 1 and 5),
  rating_default boolean not null default false,
  rated_at timestamptz,
  bonus_cents bigint,
  created_at timestamptz not null default now(),
  settled_at timestamptz,
  unique (company_id, k)
);
create index engagements_firm_idx on public.engagements (firm_team_id, k);
alter table public.engagements enable row level security;
-- Who hired whom, and on what terms, is public (the guide's transparency: plans are public, the market sees fees).
create policy engagements_read on public.engagements for select to authenticated
  using (event_id = app.my_event_id() or app.is_staff());

-- ───────────────────────────── Windows ─────────────────────────────

-- The sub-round whose hiring is open now (null if none): Round 2 from a reveal to its HIRE_k; Round 3 from the end of
-- the draft to HIRE_5.
create or replace function app.hiring_subround(p_event uuid)
returns smallint
language sql stable
as $$
  select case
    when e.format <> 'PRIMUS' then null
    when e.current_phase = 'PRESSURE' then (
      select max(s.k) from public.subrounds s
       where s.event_id = e.id and s.k between 1 and 4 and s.revealed_at is not null
         and not app.deadline_passed(e.id, ('HIRE_' || s.k)::public.deadline_code))
    when e.current_phase = 'SATURATION' and app.deadline_passed(e.id, 'DRAFT') and not app.deadline_passed(e.id, 'HIRE_5') then 5::smallint
  end
    from public.events e where e.id = p_event
$$;

-- The caller's company (Product teams).
create or replace function app.my_company()
returns public.companies
language sql stable
as $$
  select c.* from public.companies c where c.product_team_id = app.my_team_id()
$$;

-- An offer's terms are possible: the company has the cash and the retained shares; in Round 3 the fee's value is
-- 5–20% of the company's cash.
create or replace function app.offer_problem(p_company public.companies, p_k int, p_cash bigint, p_shares int)
returns text
language plpgsql stable
as $$
declare
  v_cash bigint;
  v_retained int;
  v_value bigint;
begin
  if p_cash < 0 or p_shares < 0 or (p_cash = 0 and p_shares = 0) then
    return 'Offer cash, shares or both.';
  end if;
  select cash_cents into v_cash from public.teams where id = p_company.product_team_id;
  select coalesce(sum(qty), 0) into v_retained from public.holdings
   where team_id = p_company.product_team_id and company_id = p_company.id and lot = 'RETAINED';
  if p_cash > v_cash then
    return 'Your company does not have that much cash.';
  end if;
  if p_shares > v_retained then
    return format('Your company retains only %s shares.', v_retained);
  end if;
  if p_k = 5 then
    v_value := p_cash + p_shares::bigint * coalesce(p_company.market_price, 0);
    if v_value < v_cash * 5 / 100 or v_value > v_cash * 20 / 100 then
      return 'In Round 3 a fee is worth 5% to 20% of the company''s cash.';
    end if;
  end if;
  return null;
end
$$;

-- ───────────────────────────── Firm profile ─────────────────────────────

create or replace function public.save_firm_profile(p_headline text, p_specialities text[], p_rate_card text, p_asking_cents bigint)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can edit its firm profile' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'CONSULTING' then
    return app.fail('NOT_ALLOWED', 'Only Consulting firms have a profile.');
  end if;
  if length(coalesce(p_headline, '')) > 140 or length(coalesce(p_rate_card, '')) > 600
     or cardinality(coalesce(p_specialities, '{}')) > 8 or coalesce(p_asking_cents, 0) not between 0 and 100000000 then
    return app.fail('BAD_CONTENT', 'Keep the headline to 140 characters, the rate card to 600 and at most 8 specialities.');
  end if;
  insert into public.firm_profiles (team_id, event_id, headline, specialities, rate_card, asking_cents, updated_at)
  values (v_team.id, v_team.event_id, btrim(coalesce(p_headline, '')),
          coalesce((select array_agg(btrim(s)) from unnest(p_specialities) s where btrim(s) <> ''), '{}'),
          btrim(coalesce(p_rate_card, '')), coalesce(p_asking_cents, 0), now())
  on conflict (team_id) do update set headline = excluded.headline, specialities = excluded.specialities,
    rate_card = excluded.rate_card, asking_cents = excluded.asking_cents, updated_at = now();
  return app.ok();
end
$$;

-- ───────────────────────────── Offers ─────────────────────────────

create or replace function public.make_offer(p_firm uuid, p_cash bigint, p_shares integer, p_note text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_company public.companies;
  v_firm public.teams;
  v_k smallint;
  v_problem text;
  v_offer public.offers;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can make an offer' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'PRODUCT' then
    return app.fail('NOT_ALLOWED', 'Only a Product team hires a firm.');
  end if;
  select * into v_company from public.companies where product_team_id = v_team.id for no key update;
  select * into v_firm from public.teams where id = p_firm and event_id = v_team.event_id and track = 'CONSULTING';
  if v_firm.id is null then
    return app.fail('NO_SUCH_FIRM', 'No such Consulting firm.');
  end if;
  v_k := app.hiring_subround(v_team.event_id);
  if v_k is null then
    return app.fail('HIRING_CLOSED', 'Hiring is not open now.');
  end if;
  if exists (select 1 from public.engagements where company_id = v_company.id and k = v_k) then
    return app.fail('ALREADY_HIRED', 'Your company has already hired a firm this sub-round.');
  end if;
  if (select count(*) from public.engagements where firm_team_id = p_firm and k = v_k) >= 2 then
    return app.fail('FIRM_FULL', 'That firm already has two clients this sub-round.');
  end if;
  if exists (select 1 from public.offers where company_id = v_company.id and firm_team_id = p_firm and k = v_k and status = 'OPEN') then
    return app.fail('OFFER_OPEN', 'You already have an open offer with that firm.');
  end if;
  v_problem := app.offer_problem(v_company, v_k, coalesce(p_cash, 0), coalesce(p_shares, 0));
  if v_problem is not null then
    return app.fail('BAD_TERMS', v_problem);
  end if;
  insert into public.offers (event_id, k, company_id, firm_team_id, cash_cents, shares, note, turn)
  values (v_team.event_id, v_k, v_company.id, p_firm, coalesce(p_cash, 0), coalesce(p_shares, 0), left(btrim(coalesce(p_note, '')), 300), 'FIRM')
  returning * into v_offer;
  perform app.broadcast(v_team.event_id, 'offers', jsonb_build_object('firm', p_firm, 'company', v_company.id));
  return app.ok(jsonb_build_object('offer', to_jsonb(v_offer)));
end
$$;

-- p_action: ACCEPT, DECLINE or COUNTER (with new terms) by the side whose turn it is; WITHDRAW by the company.
create or replace function public.respond_offer(p_offer uuid, p_action text, p_cash bigint default null, p_shares integer default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_offer public.offers;
  v_company public.companies;
  v_side text;
  v_problem text;
  v_eng public.engagements;
  v_txn uuid := gen_random_uuid();
begin
  if app.my_team_id() is null then
    raise exception 'only a team can answer an offer' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select * into v_offer from public.offers where id = p_offer and event_id = v_team.event_id;
  if v_offer.id is null then
    return app.fail('NO_SUCH_OFFER', 'No such offer.');
  end if;
  select * into v_company from public.companies where id = v_offer.company_id;
  v_side := case when v_team.id = v_offer.firm_team_id then 'FIRM' when v_team.id = v_company.product_team_id then 'COMPANY' end;
  if v_side is null then
    return app.fail('NOT_ALLOWED', 'This offer is not yours.');
  end if;
  -- Both teams are locked in id order before the offer, so two answers never interleave.
  perform 1 from public.teams where id in (v_offer.firm_team_id, v_company.product_team_id) order by id for no key update;
  select * into v_offer from public.offers where id = p_offer for no key update;
  if v_offer.status <> 'OPEN' then
    return app.fail('OFFER_CLOSED', format('This offer is %s.', lower(v_offer.status)));
  end if;
  if app.hiring_subround(v_team.event_id) is distinct from v_offer.k then
    return app.fail('HIRING_CLOSED', 'Hiring for this sub-round has closed.');
  end if;
  p_action := upper(coalesce(p_action, ''));
  if p_action = 'WITHDRAW' then
    if v_side <> 'COMPANY' then
      return app.fail('NOT_ALLOWED', 'Only the company withdraws its offer.');
    end if;
    update public.offers set status = 'WITHDRAWN', decided_at = now(), updated_at = now() where id = p_offer returning * into v_offer;
    return app.ok(jsonb_build_object('offer', to_jsonb(v_offer)));
  end if;
  if v_offer.turn <> v_side then
    return app.fail('NOT_YOUR_TURN', 'Wait for the other side to answer.');
  end if;
  if p_action = 'DECLINE' then
    update public.offers set status = 'DECLINED', decided_at = now(), updated_at = now() where id = p_offer returning * into v_offer;
    perform app.broadcast(v_team.event_id, 'offers', jsonb_build_object('offer', p_offer));
    return app.ok(jsonb_build_object('offer', to_jsonb(v_offer)));
  elsif p_action = 'COUNTER' then
    if (v_side = 'FIRM' and v_offer.firm_counters >= 3) or (v_side = 'COMPANY' and v_offer.company_counters >= 3) then
      return app.fail('NO_COUNTERS_LEFT', 'You have used your three counters: accept or decline.');
    end if;
    v_problem := app.offer_problem(v_company, v_offer.k, coalesce(p_cash, -1), coalesce(p_shares, -1));
    if v_problem is not null then
      return app.fail('BAD_TERMS', v_problem);
    end if;
    update public.offers set cash_cents = p_cash, shares = p_shares, updated_at = now(),
           turn = case v_side when 'FIRM' then 'COMPANY' else 'FIRM' end,
           firm_counters = firm_counters + (v_side = 'FIRM')::int, company_counters = company_counters + (v_side = 'COMPANY')::int
     where id = p_offer returning * into v_offer;
    perform app.broadcast(v_team.event_id, 'offers', jsonb_build_object('offer', p_offer));
    return app.ok(jsonb_build_object('offer', to_jsonb(v_offer)));
  elsif p_action <> 'ACCEPT' then
    return app.fail('BAD_ACTION', 'Accept, decline or counter.');
  end if;

  -- Accept: binding. Capacity and the terms are checked again now.
  if exists (select 1 from public.engagements where company_id = v_company.id and k = v_offer.k) then
    return app.fail('ALREADY_HIRED', 'The company has already hired a firm this sub-round.');
  end if;
  if (select count(*) from public.engagements where firm_team_id = v_offer.firm_team_id and k = v_offer.k) >= 2 then
    return app.fail('FIRM_FULL', 'The firm already has two clients this sub-round.');
  end if;
  v_problem := app.offer_problem(v_company, v_offer.k, v_offer.cash_cents, v_offer.shares);
  if v_problem is not null then
    return app.fail('BAD_TERMS', v_problem);
  end if;
  update public.offers set status = 'ACCEPTED', decided_at = now(), updated_at = now() where id = p_offer returning * into v_offer;
  -- The company's other open offers this sub-round lapse; so do the firm's if it is now full.
  update public.offers set status = 'LAPSED', decided_at = now(), updated_at = now()
   where status = 'OPEN' and k = v_offer.k and (company_id = v_company.id
      or (firm_team_id = v_offer.firm_team_id and (select count(*) from public.engagements e
           where e.firm_team_id = v_offer.firm_team_id and e.k = v_offer.k) >= 1));
  insert into public.engagements (event_id, k, company_id, firm_team_id, offer_id, cash_cents, shares)
  values (v_offer.event_id, v_offer.k, v_company.id, v_offer.firm_team_id, v_offer.id, v_offer.cash_cents, v_offer.shares)
  returning * into v_eng;
  if v_offer.cash_cents > 0 then
    update public.teams set cash_cents = cash_cents - v_offer.cash_cents where id = v_company.product_team_id;
    update public.events set exchange_cash_cents = exchange_cash_cents + v_offer.cash_cents where id = v_offer.event_id;
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, ref_table, ref_id, memo) values
      (v_offer.event_id, v_txn, 'ESCROW_HOLD', v_company.product_team_id, v_company.id, -v_offer.cash_cents, 'engagements', v_eng.id, 'Consulting fee into escrow'),
      (v_offer.event_id, v_txn, 'ESCROW_HOLD', null, v_company.id, v_offer.cash_cents, 'engagements', v_eng.id, 'Held by the exchange');
  end if;
  insert into public.public_ledger (event_id, txn_id, kind, label, company_id, ticker, cash_cents, shares, details)
  values (v_offer.event_id, v_txn, 'HIRE', format('%s hired a firm (%s)', coalesce(v_company.ticker, 'A company'),
            case when v_offer.k = 5 then 'Round 3' else 'crisis ' || v_offer.k end),
          v_company.id, v_company.ticker, v_offer.cash_cents, v_offer.shares, jsonb_build_object('k', v_offer.k, 'firm', v_offer.firm_team_id));
  perform app.broadcast(v_team.event_id, 'offers', jsonb_build_object('offer', p_offer, 'accepted', true));
  return app.ok(jsonb_build_object('offer', to_jsonb(v_offer), 'engagement', to_jsonb(v_eng)));
end
$$;

-- ───────────────────────────── Escrow and ratings ─────────────────────────────

-- At the due time: pay the firm if its advice memo is in, refund the company otherwise. Once per engagement.
create or replace function app.settle_engagements(p_event uuid, p_k int)
returns int
language plpgsql
as $$
declare
  e public.engagements;
  v_company public.companies;
  v_paid boolean;
  v_txn uuid;
  n int := 0;
begin
  for e in select * from public.engagements where event_id = p_event and k = p_k and settled_at is null order by id for no key update loop
    select * into v_company from public.companies where id = e.company_id;
    v_paid := (app.current_submission(e.company_id, app.advice_type(p_k))).id is not null;
    v_txn := gen_random_uuid();
    perform 1 from public.teams where id in (e.firm_team_id, v_company.product_team_id) order by id for no key update;
    if e.cash_cents > 0 then
      update public.teams set cash_cents = cash_cents + e.cash_cents
       where id = case when v_paid then e.firm_team_id else v_company.product_team_id end;
      update public.events set exchange_cash_cents = exchange_cash_cents - e.cash_cents where id = p_event;
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, ref_table, ref_id, memo) values
        (p_event, v_txn, case when v_paid then 'ESCROW_RELEASE' else 'ESCROW_REFUND' end::public.ledger_kind, null, e.company_id,
         -e.cash_cents, 'engagements', e.id, 'Escrow paid out'),
        (p_event, v_txn, case when v_paid then 'ESCROW_RELEASE' else 'ESCROW_REFUND' end::public.ledger_kind,
         case when v_paid then e.firm_team_id else v_company.product_team_id end, e.company_id, e.cash_cents, 'engagements', e.id,
         case when v_paid then 'Consulting fee received' else 'Consulting fee refunded: no advice memo' end);
    end if;
    if v_paid and e.shares > 0 then
      -- Shares move only when earned (the company keeps them until then); never more than it still retains.
      e.shares := least(e.shares, (select coalesce(sum(qty), 0) from public.holdings
                                    where team_id = v_company.product_team_id and company_id = e.company_id and lot = 'RETAINED'));
      update public.holdings set qty = qty - e.shares, updated_at = now()
       where team_id = v_company.product_team_id and company_id = e.company_id and lot = 'RETAINED';
      insert into public.holdings (event_id, team_id, company_id, lot, qty, cost_cents)
      values (p_event, e.firm_team_id, e.company_id, 'FEE', e.shares, 0)
      on conflict (team_id, company_id, lot) do update set qty = public.holdings.qty + excluded.qty, updated_at = now();
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, lot, share_delta, ref_table, ref_id, memo) values
        (p_event, v_txn, 'ESCROW_RELEASE', v_company.product_team_id, e.company_id, 'RETAINED', -e.shares, 'engagements', e.id, 'Fee shares paid'),
        (p_event, v_txn, 'ESCROW_RELEASE', e.firm_team_id, e.company_id, 'FEE', e.shares, 'engagements', e.id, 'Fee shares received');
    end if;
    update public.engagements set escrow = case when v_paid then 'RELEASED' else 'REFUNDED' end, settled_at = now(),
           shares = case when v_paid then e.shares else shares end
     where id = e.id;
    n := n + 1;
  end loop;
  return n;
end
$$;

create or replace function public.rate_firm(p_k integer, p_rating integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_eng public.engagements;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can rate its firm' using errcode = '42501';
  end if;
  v_team := app.lock_caller_team();
  select e.* into v_eng from public.engagements e join public.companies c on c.id = e.company_id
   where c.product_team_id = v_team.id and e.k = p_k for no key update of e;
  if v_eng.id is null then
    return app.fail('NO_ENGAGEMENT', 'Your company did not hire a firm in this sub-round.');
  end if;
  if p_rating not between 1 and 5 then
    return app.fail('BAD_RATING', 'Rate from 1 to 5.');
  end if;
  if not app.deadline_passed(v_team.event_id, ('DUE_' || p_k)::public.deadline_code)
     or app.deadline_passed(v_team.event_id, ('RATE_' || p_k)::public.deadline_code) then
    return app.fail('RATING_CLOSED', 'You rate your firm after the due time, until ratings close.');
  end if;
  update public.engagements set rating = p_rating, rating_default = false, rated_at = now() where id = v_eng.id returning * into v_eng;
  return app.ok(jsonb_build_object('engagement', to_jsonb(v_eng)));
end
$$;

-- The firm's reputation bonus for sub-round k, paid when the advice scores are released.
create or replace function app.after_advice_release(p_event uuid, p_k int)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_total bigint;
begin
  create temporary table if not exists _abonus (engagement uuid, team_id uuid, company_id uuid, amount bigint, memo text) on commit drop;
  truncate _abonus;
  insert into _abonus
  select e.id, e.firm_team_id, e.company_id,
         app.plan_bonus(coalesce(s.final_score, 0)) + 100000::bigint * (coalesce(e.rating, 3) - 3),
         format('Advice bonus: $500 × (%s − 50) + $1,000 × (%s − 3)', coalesce(s.final_score, 0), coalesce(e.rating, 3))
    from public.engagements e
    left join public.scores s on s.company_id = e.company_id and s.type = app.advice_type(p_k)
   where e.event_id = p_event and e.k = p_k and e.bonus_cents is null and e.escrow = 'RELEASED';
  update public.engagements e set bonus_cents = b.amount from _abonus b where e.id = b.engagement;
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, ref_table, ref_id, memo)
  select p_event, v_txn, 'BONUS_ADVICE', team_id, company_id, amount, 'engagements', engagement, memo from _abonus where amount <> 0;
  select coalesce(sum(amount), 0) into v_total from _abonus;
  if v_total <> 0 then
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
    values (p_event, v_txn, 'BONUS_ADVICE', null, -v_total, 'Paid by the exchange');
  end if;
  update public.teams t set cash_cents = t.cash_cents + x.amount
    from (select team_id, sum(amount) as amount from _abonus group by team_id) x where t.id = x.team_id;
  update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
end
$$;

-- ───────────────────────────── The heartbeat ─────────────────────────────

create or replace function app.primus_tick(p_event uuid)
returns text[]
language plpgsql
as $$
declare
  v_event public.events;
  v_actions text[] := '{}';
  v_sub public.subrounds;
  v_k int;
  n int;
begin
  select * into v_event from public.events where id = p_event;
  if v_event.format <> 'PRIMUS' or v_event.current_phase not in ('PRESSURE', 'SATURATION') then
    return v_actions;
  end if;
  if v_event.current_phase = 'PRESSURE' then
    for v_k in 1..4 loop
      if app.deadline_passed(p_event, ('REVEAL_' || v_k)::public.deadline_code) and app.reveal_subround(p_event, v_k) then
        v_actions := v_actions || ('revealed crisis ' || v_k);
      end if;
    end loop;
  end if;
  for v_k in 1..5 loop
    insert into public.subrounds (event_id, k) values (p_event, v_k) on conflict do nothing;
    select * into v_sub from public.subrounds where event_id = p_event and subrounds.k = v_k for no key update;
    if (v_k <= 4 and v_sub.revealed_at is null) or (v_k = 5 and v_event.current_phase <> 'SATURATION') then
      continue;
    end if;
    if v_sub.hiring_closed_at is null and app.deadline_passed(p_event, ('HIRE_' || v_k)::public.deadline_code) then
      update public.offers set status = 'LAPSED', decided_at = now(), updated_at = now()
       where event_id = p_event and offers.k = v_k and status = 'OPEN';
      update public.subrounds set hiring_closed_at = now() where event_id = p_event and subrounds.k = v_k;
      v_actions := v_actions || ('hiring closed ' || v_k);
    end if;
    if v_sub.due_closed_at is null and app.deadline_passed(p_event, ('DUE_' || v_k)::public.deadline_code) then
      n := app.settle_engagements(p_event, v_k);
      update public.subrounds set due_closed_at = now() where event_id = p_event and subrounds.k = v_k;
      v_actions := v_actions || ('escrow settled ' || v_k || ': ' || n);
    end if;
    if v_sub.rated_at is null and app.deadline_passed(p_event, ('RATE_' || v_k)::public.deadline_code) then
      update public.engagements set rating = 3, rating_default = true, rated_at = now()
       where event_id = p_event and engagements.k = v_k and rating is null;
      update public.subrounds set rated_at = now() where event_id = p_event and subrounds.k = v_k;
      v_actions := v_actions || ('ratings closed ' || v_k);
    end if;
  end loop;
  return v_actions;
end
$$;

-- ───────────────────────────── A firm writes for its client ─────────────────────────────

-- The engagement that lets the caller (a firm) write this type for this company, or null.
create or replace function app.writing_engagement(p_team public.teams, p_company uuid, p_type public.submission_type)
returns public.engagements
language sql stable
as $$
  select e.* from public.engagements e
   where p_team.track = 'CONSULTING' and e.firm_team_id = p_team.id and e.company_id = p_company
     and e.k = app.subround_of(p_type) and app.submission_kind(p_type) in ('ADVICE', 'SOLUTION')
$$;

create or replace function public.save_draft_for(p_company uuid, p_type public.submission_type, p_content jsonb, p_expected_version integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_company public.companies;
  v_draft public.submission_drafts;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can edit a draft' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select * into v_company from public.companies where id = p_company and event_id = v_team.event_id;
  if v_company.id is null or (app.writing_engagement(v_team, p_company, p_type)).id is null then
    return app.reject(v_team.event_id, 'save_draft', 'NOT_ALLOWED', 'Your firm was not hired to write this.');
  end if;
  if not app.subround_open(v_team.event_id, app.subround_of(p_type)) then
    return app.reject(v_team.event_id, 'save_draft', 'DEADLINE_PASSED', 'This submission is closed.', jsonb_build_object('type', p_type));
  end if;
  if jsonb_typeof(p_content) <> 'object' or length(p_content::text) > 20000
     or exists (select 1 from jsonb_each(p_content) x
                 where x.key in (select f.key from app.template_fields(p_type) f) and jsonb_typeof(x.value) not in ('string', 'null')) then
    return app.reject(v_team.event_id, 'save_draft', 'BAD_CONTENT', 'The draft is not valid.');
  end if;
  p_content := coalesce((select jsonb_object_agg(x.key, x.value) from jsonb_each(p_content) x
                          where x.key in (select f.key from app.template_fields(p_type) f)), '{}'::jsonb);
  select * into v_draft from public.submission_drafts where company_id = p_company and type = p_type for no key update;
  if v_draft.id is null then
    insert into public.submission_drafts (event_id, squad_id, company_id, type)
    values (v_company.event_id, v_company.squad_id, p_company, p_type) returning * into v_draft;
  end if;
  if v_draft.version <> p_expected_version then
    return app.fail('VERSION_CONFLICT', 'Someone else saved a newer version.', jsonb_build_object('draft', to_jsonb(v_draft)));
  end if;
  update public.submission_drafts
     set content = p_content, version = version + 1, updated_at = now(), updated_by_team = v_team.id
   where id = v_draft.id
  returning * into v_draft;
  return app.ok(jsonb_build_object('draft', to_jsonb(v_draft), 'words', app.submission_words(p_type, p_content)));
end
$$;

create or replace function public.submit_for(p_company uuid, p_type public.submission_type)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_company public.companies;
  v_draft public.submission_drafts;
  v_sub public.submissions;
  v_words int;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can submit' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) or not app.rate_limit(app.my_team_id(), 'submit', 10, interval '1 minute') then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  select * into v_company from public.companies where id = p_company and event_id = v_team.event_id for no key update;
  if v_company.id is null or (app.writing_engagement(v_team, p_company, p_type)).id is null then
    return app.reject(v_team.event_id, 'submit', 'NOT_ALLOWED', 'Your firm was not hired to write this.', jsonb_build_object('type', p_type));
  end if;
  select * into v_draft from public.submission_drafts where company_id = p_company and type = p_type for no key update;
  if not app.subround_open(v_team.event_id, app.subround_of(p_type)) then
    return app.reject(v_team.event_id, 'submit', 'DEADLINE_PASSED', 'The deadline has passed; this submission was not accepted.',
                      jsonb_build_object('type', p_type, 'at', now()));
  end if;
  select * into v_sub from public.submissions where company_id = p_company and type = p_type and superseded_at is null;
  if v_sub.id is not null and v_sub.content = v_draft.content then
    return app.ok(jsonb_build_object('submission', to_jsonb(v_sub), 'duplicate', true));
  end if;
  v_words := app.submission_words(p_type, coalesce(v_draft.content, '{}'::jsonb));
  if v_words = 0 then
    return app.reject(v_team.event_id, 'submit', 'EMPTY', 'Write something before submitting.', jsonb_build_object('type', p_type));
  end if;
  if v_words > app.word_limit(p_type) then
    return app.reject(v_team.event_id, 'submit', 'TOO_LONG', format('At most %s words (you have %s).', app.word_limit(p_type), v_words),
                      jsonb_build_object('type', p_type, 'words', v_words));
  end if;
  update public.submissions set superseded_at = now() where company_id = p_company and type = p_type and superseded_at is null;
  insert into public.submissions (event_id, squad_id, company_id, type, content, body_text, word_count, submitted_by_team)
  values (v_team.event_id, v_company.squad_id, p_company, p_type, v_draft.content, app.submission_text(p_type, v_draft.content), v_words, v_team.id)
  returning * into v_sub;
  return app.ok(jsonb_build_object('submission', to_jsonb(v_sub)));
end
$$;

-- ───────────────────────────── Firm value ─────────────────────────────

-- Every firm's value now: cash (fees and bonuses) + fee shares × the current price, with its average client rating.
create or replace function public.firm_values(p_event uuid)
returns table (team_id uuid, code text, name text, cash_cents bigint, fee_share_value_cents bigint, value_cents bigint,
               clients integer, avg_rating numeric)
language sql stable security definer set search_path = ''
as $$
  select t.id, t.code, t.name, t.cash_cents,
         coalesce((select sum(h.qty::bigint * coalesce(c.market_price, 0)) from public.holdings h
                     join public.companies c on c.id = h.company_id where h.team_id = t.id and h.lot = 'FEE'), 0)::bigint,
         t.cash_cents + coalesce((select sum(h.qty::bigint * coalesce(c.market_price, 0)) from public.holdings h
                     join public.companies c on c.id = h.company_id where h.team_id = t.id and h.lot = 'FEE'), 0)::bigint,
         (select count(*) from public.engagements e where e.firm_team_id = t.id)::int,
         (select round(avg(e.rating), 2) from public.engagements e where e.firm_team_id = t.id and e.rating is not null)
    from public.teams t
   where t.event_id = p_event and t.track = 'CONSULTING'
     and (p_event = app.my_event_id() or app.is_staff())
   order by 6 desc, t.code
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.save_firm_profile(text, text[], text, bigint)', 'public.make_offer(uuid, bigint, integer, text)',
    'public.respond_offer(uuid, text, bigint, integer)', 'public.rate_firm(integer, integer)',
    'public.save_draft_for(uuid, public.submission_type, jsonb, integer)', 'public.submit_for(uuid, public.submission_type)',
    'public.firm_values(uuid)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

revoke all on function app.hiring_subround(uuid), app.my_company(), app.offer_problem(public.companies, int, bigint, int),
  app.settle_engagements(uuid, int), app.after_advice_release(uuid, int), app.primus_tick(uuid),
  app.writing_engagement(public.teams, uuid, public.submission_type) from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261113000033', 'marketplace') on conflict (version) do nothing;
commit;

-- ========== 20261113000034_saturation.sql ==========
begin;
-- PRIMUS Round 3, "Saturation" (docs/PRIMUS.md): organisers upload problem statements (each takes at most 5
-- companies). At the start of SATURATION every fund receives 50% of its starting capital, and the draft begins:
-- Product teams pick a statement one at a time, lowest score so far first (average of the PRD and the four crisis
-- plans), 20 seconds each; a team that does not pick gets the least-crowded open statement. Firms are then hired
-- for Round 3 (sub-round 5: fee worth 5–20% of the company's cash, at most 3 counters each) and the solution
-- (SOLUTION) is written. Released solutions move the price by their tier, scaled by rank within the statement:
-- 1st ×1, 2nd ×0.75, 3rd ×0.5, 4th–5th ×0.25 on a positive tier; a negative tier applies in full; a statement with
-- one company gives it its full tier. Final scores follow the guide (Product tie-break: average AI score;
-- Consultancy: firm value, tie-break average client rating; Finance: return on all capital received).

create table public.problem_statements (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  number smallint not null check (number between 1 and 99),
  title text not null check (length(title) between 1 and 140),
  body text not null check (length(body) between 1 and 4000),
  cap smallint not null default 5 check (cap between 1 and 50),
  unique (event_id, number)
);
alter table public.problem_statements enable row level security;
-- Shown to teams from Round 3.
create policy problem_statements_read on public.problem_statements for select to authenticated
  using (app.is_staff() or (event_id = app.my_event_id()
         and (select current_phase from public.events e where e.id = event_id) >= 'SATURATION'));

create table public.draft_picks (
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  pick_no smallint not null,
  -- The average score that set the order (lowest first).
  score_avg numeric(6, 2) not null,
  opens_at timestamptz not null,
  closes_at timestamptz not null,
  statement_id uuid references public.problem_statements (id),
  picked_at timestamptz,
  by_default boolean not null default false,
  primary key (company_id),
  unique (event_id, pick_no)
);
alter table public.draft_picks enable row level security;
create policy draft_picks_read on public.draft_picks for select to authenticated
  using (event_id = app.my_event_id() or app.is_staff());

-- ───────────────────────────── Organisers: the statements ─────────────────────────────

-- Replaces the statements (rows: [{number, title, body, cap?}]) while the draft has not started.
create or replace function public.set_problem_statements(p_event uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  n int;
begin
  perform app.require_organiser();
  if exists (select 1 from public.draft_picks where event_id = p_event) then
    return app.fail('DRAFT_STARTED', 'The draft has started; the statements can no longer change.');
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    return app.fail('BAD_CONTENT', 'Upload at least one problem statement.');
  end if;
  delete from public.problem_statements where event_id = p_event;
  insert into public.problem_statements (event_id, number, title, body, cap)
  select p_event, coalesce((x ->> 'number')::smallint, o::smallint), btrim(x ->> 'title'), btrim(x ->> 'body'),
         coalesce(nullif(x ->> 'cap', '')::smallint, 5)
    from jsonb_array_elements(p_rows) with ordinality t(x, o);
  get diagnostics n = row_count;
  return app.ok(jsonb_build_object('statements', n));
end
$$;

-- ───────────────────────────── Entering Round 3 ─────────────────────────────

-- A company's average AI score so far (PRD and the four crisis plans; a missing score counts as 0).
create or replace function app.score_so_far(p_company uuid)
returns numeric
language sql stable
as $$
  select round(coalesce(avg(coalesce(s.final_score, 0)), 0), 2)
    from unnest(array['PITCH', 'CRISIS_1', 'CRISIS_2', 'CRISIS_3', 'CRISIS_4']::public.submission_type[]) t
    left join public.scores s on s.company_id = p_company and s.type = t
$$;

create or replace function app.enter_saturation(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_event public.events;
  v_txn uuid := gen_random_uuid();
  v_total bigint;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> 'PRIMUS' then
    return;
  end if;
  -- The Finance injection: 50% of each fund's starting capital, once.
  if not exists (select 1 from public.ledger_entries where event_id = p_event and kind = 'INJECTION') then
    create temporary table if not exists _inj (team_id uuid, amount bigint) on commit drop;
    truncate _inj;
    insert into _inj
    select t.id, coalesce((select sum(l.cash_delta_cents) from public.ledger_entries l
                            where l.team_id = t.id and l.kind = 'STARTING_CASH'), 0) / 2
      from public.teams t where t.event_id = p_event and t.track = 'FINANCE';
    delete from _inj where amount <= 0;
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
    select p_event, v_txn, 'INJECTION', team_id, amount, 'Round 3 injection: 50% of starting capital' from _inj;
    select coalesce(sum(amount), 0) into v_total from _inj;
    if v_total > 0 then
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
      values (p_event, v_txn, 'INJECTION', null, -v_total, 'Paid by the exchange');
      update public.teams t set cash_cents = t.cash_cents + i.amount from _inj i where t.id = i.team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
      insert into public.public_ledger (event_id, txn_id, kind, label, cash_cents)
      values (p_event, v_txn, 'INJECTION', 'Round 3: every fund received 50% of its starting capital', v_total);
    end if;
  end if;
  -- The draft order: lowest score so far first (ties: the lower ticker, then the company id), 20 s per pick.
  if not exists (select 1 from public.draft_picks where event_id = p_event) then
    insert into public.draft_picks (event_id, company_id, pick_no, score_avg, opens_at, closes_at)
    select p_event, c.id, n, a, now() + make_interval(secs => 20 * (n - 1)), now() + make_interval(secs => 20 * n)
      from (select c.id, app.score_so_far(c.id) as a,
                   row_number() over (order by app.score_so_far(c.id), c.ticker collate "C", c.id) as n
              from public.companies c where c.event_id = p_event and c.squad_id is not null) c;
  end if;
  insert into public.subrounds (event_id, k) values (p_event, 5) on conflict do nothing;
  insert into public.bulletins (event_id, kind, title, body, published_at)
  values (p_event, 'GENERAL', 'Round 3: market saturation',
          'The problem statements are out. Product teams pick in the draft (lowest score first, 20 seconds each). '
          || 'Every fund has received 50% of its starting capital.', now());
  perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'start'));
end
$$;

-- ───────────────────────────── The draft ─────────────────────────────

-- The least-crowded statement with room (ties: the lower number).
create or replace function app.open_statement(p_event uuid)
returns uuid
language sql stable
as $$
  select s.id from public.problem_statements s
   where s.event_id = p_event
     and (select count(*) from public.draft_picks d where d.statement_id = s.id) < s.cap
   order by (select count(*) from public.draft_picks d where d.statement_id = s.id), s.number
   limit 1
$$;

-- The pick whose turn it is (the first one without a statement), or null when the draft is over.
create or replace function app.current_pick(p_event uuid)
returns public.draft_picks
language sql stable
as $$
  select d.* from public.draft_picks d where d.event_id = p_event and d.statement_id is null order by d.pick_no limit 1
$$;

create or replace function public.pick_statement(p_statement uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_pick public.draft_picks;
  v_st public.problem_statements;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can pick a statement' using errcode = '42501';
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'PRODUCT' then
    return app.fail('NOT_ALLOWED', 'The Product team picks the statement.');
  end if;
  perform 1 from public.events where id = v_team.event_id for no key update;
  if app.deadline_passed(v_team.event_id, 'DRAFT') then
    return app.fail('DRAFT_CLOSED', 'The draft has ended.');
  end if;
  v_pick := app.current_pick(v_team.event_id);
  if v_pick.company_id is null or v_pick.company_id <> (select id from public.companies where product_team_id = v_team.id) then
    return app.fail('NOT_YOUR_TURN', 'Wait for your turn in the draft.');
  end if;
  select * into v_st from public.problem_statements where id = p_statement and event_id = v_team.event_id;
  if v_st.id is null then
    return app.fail('NO_SUCH_STATEMENT', 'No such problem statement.');
  end if;
  if (select count(*) from public.draft_picks where statement_id = v_st.id) >= v_st.cap then
    return app.fail('STATEMENT_FULL', format('Statement %s already has %s companies.', v_st.number, v_st.cap));
  end if;
  update public.draft_picks set statement_id = v_st.id, picked_at = now() where company_id = v_pick.company_id;
  perform app.advance_draft(v_team.event_id);
  perform app.broadcast(v_team.event_id, 'draft', jsonb_build_object('step', 'pick', 'pick_no', v_pick.pick_no));
  return app.ok(jsonb_build_object('statement', v_st.number));
end
$$;

-- After a pick: the next team's 20 seconds start now (so the draft never waits on a clock that already passed).
create or replace function app.advance_draft(p_event uuid)
returns void
language sql
as $$
  update public.draft_picks d set opens_at = now(), closes_at = now() + interval '20 seconds'
   where d.event_id = p_event and d.pick_no = (app.current_pick(p_event)).pick_no
$$;

-- The heartbeat's draft step: a pick whose time ran out (or every pick, once DRAFT has passed) gets the
-- least-crowded open statement.
create or replace function app.draft_tick(p_event uuid)
returns int
language plpgsql
as $$
declare
  v_pick public.draft_picks;
  n int := 0;
begin
  loop
    v_pick := app.current_pick(p_event);
    exit when v_pick.company_id is null;
    exit when v_pick.closes_at > now() and not app.deadline_passed(p_event, 'DRAFT');
    update public.draft_picks set statement_id = app.open_statement(p_event), picked_at = now(), by_default = true
     where company_id = v_pick.company_id;
    exit when (select statement_id from public.draft_picks where company_id = v_pick.company_id) is null; -- no room left
    perform app.advance_draft(p_event);
    n := n + 1;
  end loop;
  return n;
end
$$;

create or replace function app.company_statement(p_company uuid)
returns jsonb
language sql stable
as $$
  select jsonb_build_object('number', s.number, 'title', s.title, 'body', s.body)
    from public.draft_picks d join public.problem_statements s on s.id = d.statement_id where d.company_id = p_company
$$;

-- Round 3 work opens once the company has its statement (and the draft is over).
create or replace function app.subround_open(p_event uuid, p_k int)
returns boolean
language sql stable
as $$
  select e.format = 'PRIMUS'
     and not app.deadline_passed(e.id, ('DUE_' || p_k)::public.deadline_code)
     and case when p_k = 5 then e.current_phase = 'SATURATION'
                                and (app.deadline_passed(e.id, 'DRAFT') or (app.current_pick(e.id)).company_id is null)
                                and exists (select 1 from public.draft_picks d where d.event_id = e.id)
              else e.current_phase = 'PRESSURE'
                   and exists (select 1 from public.subrounds s where s.event_id = e.id and s.k = p_k and s.revealed_at is not null) end
    from public.events e where e.id = p_event
$$;

create or replace function app.hiring_subround(p_event uuid)
returns smallint
language sql stable
as $$
  select case
    when e.format <> 'PRIMUS' then null
    when e.current_phase = 'PRESSURE' then (
      select max(s.k) from public.subrounds s
       where s.event_id = e.id and s.k between 1 and 4 and s.revealed_at is not null
         and not app.deadline_passed(e.id, ('HIRE_' || s.k)::public.deadline_code))
    when e.current_phase = 'SATURATION' and app.subround_open(e.id, 5) and not app.deadline_passed(e.id, 'HIRE_5') then 5::smallint
  end
    from public.events e where e.id = p_event
$$;

select app.patch_functions(
  '  for v_k in 1..5 loop
    insert into public.subrounds (event_id, k) values (p_event, v_k) on conflict do nothing;',
  '  if v_event.current_phase = ''SATURATION'' and app.draft_tick(p_event) > 0 then
    v_actions := v_actions || ''draft defaults''::text;
  end if;
  for v_k in 1..5 loop
    insert into public.subrounds (event_id, k) values (p_event, v_k) on conflict do nothing;');

-- ───────────────────────────── Saturation ─────────────────────────────

-- A released solution's price move: its tier, scaled by its rank among the companies on the same statement.
create or replace function app.release_tier_bp(p_company uuid, p_type public.submission_type)
returns integer
language plpgsql stable
as $$
declare
  v_bp int;
  v_rank int;
  v_n int;
begin
  select coalesce(s.tier_bp, 0) into v_bp from public.scores s where s.company_id = p_company and s.type = p_type;
  v_bp := coalesce(v_bp, 0);
  if p_type <> 'SOLUTION' or v_bp <= 0 then
    return v_bp;
  end if;
  select r.rnk, r.n into v_rank, v_n from (
    select d.company_id, count(*) over () as n,
           row_number() over (order by coalesce(s.final_score, 0) desc, c.ticker collate "C", d.company_id) as rnk
      from public.draft_picks d join public.companies c on c.id = d.company_id
      left join public.scores s on s.company_id = d.company_id and s.type = 'SOLUTION'
     where d.statement_id = (select statement_id from public.draft_picks where company_id = p_company)) r
   where r.company_id = p_company;
  if v_n is null or v_n <= 1 then
    return v_bp;
  end if;
  return (v_bp * case v_rank when 1 then 100 when 2 then 75 when 3 then 50 else 25 end) / 100;
end
$$;

-- ───────────────────────────── Final scores ─────────────────────────────

create or replace function app.primus_results(p_event uuid)
returns void
language plpgsql
as $$
begin
  if (select format from public.events where id = p_event) <> 'PRIMUS' then
    return;
  end if;
  -- Product: tie-break by the average AI score (PRD, crisis plans and the solution).
  update public.results r set tiebreak = jsonb_build_object('plan_score', (
      select round(coalesce(avg(coalesce(s.final_score, 0)), 0), 2)
        from unnest(array['PITCH', 'CRISIS_1', 'CRISIS_2', 'CRISIS_3', 'CRISIS_4', 'SOLUTION']::public.submission_type[]) t
        left join public.scores s on s.company_id = (r.details ->> 'company_id')::uuid and s.type = t))
   where r.event_id = p_event and r.track = 'PRODUCT';
  -- Consultancy: firm value (cash + every fee share × its closing price); tie-break by the average client rating.
  update public.results r set
      final_value_cents = t.cash_cents + coalesce(f.v, 0),
      tiebreak = jsonb_build_object('plan_score', coalesce((select avg(e.rating) from public.engagements e where e.firm_team_id = t.id), 0)),
      details = r.details || jsonb_build_object('fee_share_value', coalesce(f.v, 0))
    from public.teams t
    left join (select h.team_id, sum(h.qty::bigint * coalesce(c.closing_price, 0)) as v
                 from public.holdings h join public.companies c on c.id = h.company_id where h.lot = 'FEE' group by h.team_id) f
           on f.team_id = t.id
   where r.event_id = p_event and r.track = 'CONSULTING' and t.id = r.team_id;
  -- Finance: return on all capital received (starting capital and the injection).
  update public.results r set start_value_cents = x.capital, return_bp = app.return_bp(r.final_value_cents, x.capital)
    from (select l.team_id, sum(l.cash_delta_cents) as capital from public.ledger_entries l
           where l.event_id = p_event and l.kind in ('STARTING_CASH', 'INJECTION') and l.team_id is not null group by l.team_id) x
   where r.event_id = p_event and r.track = 'FINANCE' and x.team_id = r.team_id;
end
$$;

select app.patch_functions(
  '   where t.event_id = p_event and t.track = ''FINANCE'';
end',
  '   where t.event_id = p_event and t.track = ''FINANCE'';
  perform app.primus_results(p_event);
end');

do $$
declare f text;
begin
  foreach f in array array['public.set_problem_statements(uuid, jsonb)', 'public.pick_statement(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

revoke all on function app.score_so_far(uuid), app.enter_saturation(uuid), app.open_statement(uuid), app.current_pick(uuid),
  app.advance_draft(uuid), app.draft_tick(uuid), app.company_statement(uuid), app.subround_open(uuid, int),
  app.hiring_subround(uuid), app.release_tier_bp(uuid, public.submission_type), app.primus_results(uuid)
  from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261113000034', 'saturation') on conflict (version) do nothing;
commit;

-- ========== 20261113000035_firm_access.sql ==========
begin;
-- PRIMUS: a hired firm works with its client, who is usually in another squad. The squad policies keep a squad's
-- drafts and submissions to the squad, so a firm could not read the client's response plan it advises on, nor the
-- advice memo it writes. These policies add, for a firm, the drafts and submissions of the sub-round it was hired for
-- (CRISIS_k and ADVICE_k for k, the SOLUTION for Round 3), and only those. app.firm_engaged is an RLS helper, so
-- signed-in users may call it (like app.my_team_id).

create or replace function app.firm_engaged(p_company uuid, p_type public.submission_type)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.engagements e
     where e.firm_team_id = app.my_team_id() and e.company_id = p_company
       and app.subround_of(p_type) is not null and e.k = app.subround_of(p_type))
$$;
revoke all on function app.firm_engaged(uuid, public.submission_type) from public, anon, authenticated;
grant execute on function app.firm_engaged(uuid, public.submission_type) to authenticated;

create policy submission_drafts_firm_read on public.submission_drafts for select to authenticated
  using ((select app.my_team_id()) is not null and app.firm_engaged(company_id, type));

create policy submissions_firm_read on public.submissions for select to authenticated
  using ((select app.my_team_id()) is not null and app.firm_engaged(company_id, type));

-- The PRIMUS tables are read by the team portals through RLS (each has its policy); like every other table, clients
-- get SELECT only, and write through the game functions.
grant select on public.subrounds, public.subround_crises, public.firm_profiles, public.offers, public.engagements,
  public.problem_statements, public.draft_picks to authenticated;

-- A PRIMUS event never reaches the classic CRISIS phase (it goes IPO → PRESSURE → SATURATION), so the crisis cards'
-- phase rule would hide them all night: a card is public once a sub-round has dealt it.
create policy crisis_cards_subround_read on public.crisis_cards for select to authenticated
  using (exists (select 1 from public.subround_crises x where x.crisis_card_id = crisis_cards.id and x.event_id = (select app.my_event_id())));
insert into supabase_migrations.schema_migrations (version, name) values ('20261113000035', 'firm_access') on conflict (version) do nothing;
commit;

-- ========== 20261114000036_hire_chat.sql ==========
begin;
-- Hiring, part two. A firm's profile gains an "about" text (who the firm is, what it has done), shown on its profile
-- page in the firm directory. And once a Product team has hired a Consulting firm (an engagement exists between its
-- company and the firm, in any sub-round), the two can chat one on one: a private thread per company–firm pair.
-- Only the two teams and the staff (organisers, fairness officer) read it; a team writes through post_hire_message
-- only, until the awards. Screens re-read the thread every few seconds (no realtime topic: the text never leaves RLS).

alter table public.firm_profiles add column about text not null default '' check (length(about) <= 1000);

drop function if exists public.save_firm_profile(text, text[], text, bigint);

create or replace function public.save_firm_profile(p_headline text, p_specialities text[], p_rate_card text, p_asking_cents bigint,
                                                    p_about text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can edit its firm profile' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'CONSULTING' then
    return app.fail('NOT_ALLOWED', 'Only Consulting firms have a profile.');
  end if;
  if length(coalesce(p_headline, '')) > 140 or length(coalesce(p_rate_card, '')) > 600 or length(coalesce(p_about, '')) > 1000
     or cardinality(coalesce(p_specialities, '{}')) > 8 or coalesce(p_asking_cents, 0) not between 0 and 100000000 then
    return app.fail('BAD_CONTENT', 'Keep the headline to 140 characters, the rate card to 600, the about text to 1,000 and at most 8 specialities.');
  end if;
  insert into public.firm_profiles (team_id, event_id, headline, specialities, rate_card, asking_cents, about, updated_at)
  values (v_team.id, v_team.event_id, btrim(coalesce(p_headline, '')),
          coalesce((select array_agg(btrim(s)) from unnest(p_specialities) s where btrim(s) <> ''), '{}'),
          btrim(coalesce(p_rate_card, '')), coalesce(p_asking_cents, 0), btrim(coalesce(p_about, '')), now())
  on conflict (team_id) do update set headline = excluded.headline, specialities = excluded.specialities,
    rate_card = excluded.rate_card, asking_cents = excluded.asking_cents, about = excluded.about, updated_at = now();
  return app.ok();
end
$$;

revoke all on function public.save_firm_profile(text, text[], text, bigint, text) from public, anon;
grant execute on function public.save_firm_profile(text, text[], text, bigint, text) to authenticated;

-- ───────────────────────────── The hire chat ─────────────────────────────

create table public.hire_messages (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  firm_team_id uuid not null references public.teams (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  body text not null check (length(body) between 1 and 500),
  created_at timestamptz not null default now()
);

create index hire_messages_pair_idx on public.hire_messages (company_id, firm_team_id, id);

-- Is the caller one side of a company–firm pair that has an engagement? (SECURITY DEFINER: the policy reads companies
-- and engagements without the caller's own policies in the way.)
create or replace function app.in_hire_pair(p_company uuid, p_firm uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.engagements e where e.company_id = p_company and e.firm_team_id = p_firm)
     and (p_firm = app.my_team_id()
          or exists (select 1 from public.companies c where c.id = p_company and c.product_team_id = app.my_team_id()))
$$;

revoke all on function app.in_hire_pair(uuid, uuid) from public, anon;
grant execute on function app.in_hire_pair(uuid, uuid) to authenticated;

alter table public.hire_messages enable row level security;

create policy hire_messages_read on public.hire_messages for select to authenticated
  using ((select app.is_staff()) or app.in_hire_pair(company_id, firm_team_id));

grant select on public.hire_messages to authenticated;

create trigger audit after insert or update or delete on public.hire_messages for each row execute function app.audit_row();

-- A message from one side of a hired pair to the other. The caller is the company's Product team or the firm.
create or replace function public.post_hire_message(p_company uuid, p_firm uuid, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_phase public.phase_code;
  v_m public.hire_messages;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can post in a hire chat' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if not app.in_hire_pair(p_company, p_firm) then
    return app.reject(v_team.event_id, 'post_hire_message', 'NOT_HIRED', 'The chat opens once the company has hired the firm.');
  end if;
  select current_phase into v_phase from public.events where id = v_team.event_id;
  if v_phase >= 'AWARDS' then
    return app.reject(v_team.event_id, 'post_hire_message', 'CHAT_CLOSED', 'The chat has closed.');
  end if;
  if length(btrim(coalesce(p_body, ''))) = 0 or length(btrim(p_body)) > 500 then
    return app.reject(v_team.event_id, 'post_hire_message', 'BAD_LENGTH', 'Messages are 1 to 500 characters.');
  end if;
  if not app.rate_limit(v_team.id, 'chat', 20, interval '1 minute') then
    return app.fail('RATE_LIMITED', 'Too many messages in a minute.');
  end if;
  insert into public.hire_messages (event_id, company_id, firm_team_id, team_id, body)
  values (v_team.event_id, p_company, p_firm, v_team.id, btrim(p_body))
  returning * into v_m;
  return app.ok(jsonb_build_object('message_id', v_m.id));
end
$$;

revoke all on function public.post_hire_message(uuid, uuid, text) from public, anon;
grant execute on function public.post_hire_message(uuid, uuid, text) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261114000036', 'hire_chat') on conflict (version) do nothing;
commit;

-- ========== 20261115000037_primus_guidance.sql ==========
begin;
-- "Do this now" for a PRIMUS event's Rounds 2 and 3. team_plan_facts (what the team portal's task card, action bar
-- and alerts are made from, one call per page) gains the event's format and, during PRESSURE and SATURATION, a
-- `primus` object: the crisis under way, whether hiring and writing are open, and where this team stands in it.
--   Product: the firm it hired, its open offers (whose turn), the engagements it can rate now, its place in the
--            Round 3 draft.
--   Consulting: whether its profile is filled in, the offers waiting for its answer, its clients of this crisis and
--            whether the memo for each is in.
-- Everything here is something the team can already read through RLS (its own offers; engagements, sub-rounds and
-- the draft are public within the event; a firm reads its clients' submissions).

create or replace function app.team_primus_facts(p_team public.teams, p_event public.events, p_company uuid)
returns jsonb
language plpgsql stable
as $$
declare
  v_k int;
  v_hiring int := app.hiring_subround(p_event.id);
  v_out jsonb;
  v_mine public.draft_picks;
  v_cur public.draft_picks;
begin
  if p_event.current_phase = 'SATURATION' then
    v_k := 5;
  else
    select max(s.k) into v_k from public.subrounds s
     where s.event_id = p_event.id and s.k between 1 and 4 and s.revealed_at is not null;
  end if;
  v_out := jsonb_build_object(
    'k', v_k,
    'hiring_k', v_hiring,
    'work_open', v_k is not null and coalesce(app.subround_open(p_event.id, v_k), false));

  if p_team.track = 'PRODUCT' and p_company is not null then
    v_out := v_out || jsonb_build_object(
      'engagement', (select jsonb_build_object('firm', f.code, 'firm_team_id', e.firm_team_id, 'cash_cents', e.cash_cents,
                                               'shares', e.shares, 'escrow', e.escrow)
                       from public.engagements e join public.teams f on f.id = e.firm_team_id
                      where e.company_id = p_company and e.k = v_k),
      'offers_my_turn', (select count(*) from public.offers o
                          where o.company_id = p_company and o.k = v_hiring and o.status = 'OPEN' and o.turn = 'COMPANY'),
      'offers_waiting', (select count(*) from public.offers o
                          where o.company_id = p_company and o.k = v_hiring and o.status = 'OPEN' and o.turn = 'FIRM'),
      'rate', coalesce((select jsonb_agg(jsonb_build_object('k', e.k, 'firm', f.code, 'rating', e.rating) order by e.k)
                          from public.engagements e join public.teams f on f.id = e.firm_team_id
                         where e.company_id = p_company
                           and app.deadline_passed(p_event.id, ('DUE_' || e.k)::public.deadline_code)
                           and not app.deadline_passed(p_event.id, ('RATE_' || e.k)::public.deadline_code)), '[]'::jsonb));
    if p_event.current_phase = 'SATURATION' then
      select * into v_mine from public.draft_picks d where d.company_id = p_company;
      v_cur := app.current_pick(p_event.id);
      v_out := v_out || jsonb_build_object('draft', case when v_mine.company_id is null then null else jsonb_build_object(
        'pick_no', v_mine.pick_no,
        'picked', v_mine.statement_id is not null,
        'by_default', v_mine.by_default,
        'statement', (select jsonb_build_object('number', s.number, 'title', s.title)
                        from public.problem_statements s where s.id = v_mine.statement_id),
        'my_turn', v_mine.statement_id is null and v_cur.company_id = p_company and not app.deadline_passed(p_event.id, 'DRAFT'),
        'closes_at', case when v_cur.company_id = p_company then v_cur.closes_at end,
        'ahead', (select count(*) from public.draft_picks d
                   where d.event_id = p_event.id and d.statement_id is null and d.pick_no < v_mine.pick_no)) end);
    end if;
  elsif p_team.track = 'CONSULTING' then
    v_out := v_out || jsonb_build_object(
      'profile_set', exists (select 1 from public.firm_profiles fp where fp.team_id = p_team.id and fp.headline <> ''),
      'offers_my_turn', (select count(*) from public.offers o
                          where o.firm_team_id = p_team.id and o.k = v_hiring and o.status = 'OPEN' and o.turn = 'FIRM'),
      'offers_waiting', (select count(*) from public.offers o
                          where o.firm_team_id = p_team.id and o.k = v_hiring and o.status = 'OPEN' and o.turn = 'COMPANY'),
      'clients', coalesce((select jsonb_agg(jsonb_build_object(
                              'company_id', c.id, 'ticker', c.ticker, 'name', c.name, 'escrow', e.escrow,
                              'submitted', (app.current_submission(c.id, app.advice_type(v_k))).id is not null)
                            order by c.ticker collate "C", c.id)
                            from public.engagements e join public.companies c on c.id = e.company_id
                           where e.firm_team_id = p_team.id and e.k = v_k), '[]'::jsonb));
  end if;
  return v_out;
end
$$;
revoke all on function app.team_primus_facts(public.teams, public.events, uuid) from public, anon, authenticated;

create or replace function public.team_plan_facts()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_squad uuid;
  v_company uuid;
begin
  select * into v_team from public.teams where id = app.my_team_id();
  if v_team.id is null then
    raise exception 'only a team can read its plan' using errcode = '42501';
  end if;
  select * into v_event from public.events where id = v_team.event_id;
  v_squad := app.my_squad_id();
  select id into v_company from public.companies where squad_id = v_squad;
  return jsonb_build_object(
    'format', v_event.format,
    'primus', case when v_event.format = 'PRIMUS' and v_event.current_phase in ('PRESSURE', 'SATURATION')
                   then app.team_primus_facts(v_team, v_event, v_company) end,
    'deadlines', coalesce((select jsonb_agg(jsonb_build_object('code', d.code, 'at', d.at)) from public.deadlines d where d.event_id = v_event.id), '[]'::jsonb),
    'phases', coalesce((select jsonb_agg(jsonb_build_object('code', p.code, 'starts_at', p.starts_at)) from public.phases p where p.event_id = v_event.id), '[]'::jsonb),
    'ipo_allocated_at', v_event.ipo_allocated_at,
    'market_closed_at', v_event.market_closed_at,
    'released', coalesce((select jsonb_agg(distinct s.type) from public.scores s where s.event_id = v_event.id and s.status = 'RELEASED'), '[]'::jsonb),
    'flash_published', exists (select 1 from public.bulletins b where b.event_id = v_event.id and b.kind = 'FLASH' and b.published_at is not null),
    'submitted', coalesce((select jsonb_agg(distinct s.type) from public.submissions s where s.squad_id = v_squad and s.superseded_at is null), '[]'::jsonb),
    'fee', (select jsonb_build_object('value_cents', f.value_cents, 'updated_by_team', f.updated_by_team,
              'product_confirmed_at', f.product_confirmed_at, 'consulting_confirmed_at', f.consulting_confirmed_at,
              'executed_at', f.executed_at, 'is_default', f.is_default)
              from public.fees f where f.squad_id = v_squad),
    'deal', (select jsonb_build_object('amount_cents', d.amount_cents, 'price_cents', d.price_cents,
               'signed_product_at', d.signed_product_at, 'signed_consulting_at', d.signed_consulting_at,
               'signed_finance_at', d.signed_finance_at, 'executed_at', d.executed_at)
               from public.deals d where d.squad_id = v_squad),
    'calls', case when v_team.track = 'CONSULTING' then coalesce(
               (select jsonb_agg(jsonb_build_object('call_no', c.call_no, 'direction', c.direction)) from public.calls c where c.consultant_team_id = v_team.id),
               '[]'::jsonb) else '[]'::jsonb end,
    'ipo_bids', case when v_team.track = 'FINANCE' then
               (select count(*) from public.ipo_bids b where b.team_id = v_team.id and b.qty_requested > 0) else 0 end,
    'unanswered', case when v_team.track = 'PRODUCT' and v_company is not null and v_event.current_phase >= 'READING' then
               (select count(*) from public.qa_questions q
                 where q.company_id = v_company and not q.hidden
                   and not exists (select 1 from public.qa_answers a where a.question_id = q.id)) else 0 end
  );
end
$$;

revoke all on function public.team_plan_facts() from public, anon;
grant execute on function public.team_plan_facts() to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261115000037', 'primus_guidance') on conflict (version) do nothing;
commit;

-- ========== 20261115000038_primus_event_safety.sql ==========
begin;
-- Running a PRIMUS event with 50 companies and about 600 screens: four fixes found by reading the night end to end.
--
-- 1. Round 3 could lock itself. Entering SATURATION without problem statements created a draft that could never
--    move, and the statements could then no longer be uploaded (DRAFT_STARTED). Now the draft starts only once there
--    are statements with room for every company: at the start of Round 3 if they are there, otherwise the moment the
--    organisers upload them. Statements can be replaced until the first pick is made, and an upload with too little
--    room for the companies is refused with the numbers.
-- 2. The draft gives each company 20 seconds, so 50 companies need 16 min 40 s, but the draft's deadline (DRAFT) is
--    15 minutes after Round 3 starts: the last companies would lose their pick. When the draft starts, DRAFT moves
--    later if needed so that every company gets its 20 seconds (HIRE_5 keeps at least 10 minutes after it).
-- 3. Screens were not told when a sub-round's hiring closed, its escrow was settled or its ratings closed (they only
--    re-read on their own clock, sometimes before the heartbeat had done the work). The heartbeat now broadcasts each.
-- 4. Every offer, counter and answer was broadcast to the whole event without saying whom it concerned, so every
--    screen re-read itself (hundreds of page loads per offer during hiring). The message now names the company's
--    Product team and the firm; the team portal ignores offers that are not its own.

-- ───────────────────────────── 1 and 2. The draft ─────────────────────────────

-- Starts the Round 3 draft if it can start: SATURATION, no draft yet, and statements with room for every company.
create or replace function app.start_draft(p_event uuid)
returns boolean
language plpgsql
as $$
declare
  v_event public.events;
  v_n int;
  v_room int;
  v_end timestamptz;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> 'PRIMUS' or v_event.current_phase <> 'SATURATION'
     or exists (select 1 from public.draft_picks where event_id = p_event) then
    return false;
  end if;
  select count(*) into v_n from public.companies c where c.event_id = p_event and c.squad_id is not null;
  select coalesce(sum(cap), 0) into v_room from public.problem_statements where event_id = p_event;
  if v_n = 0 or v_room < v_n then
    return false;
  end if;
  -- Lowest score so far first (ties: the lower ticker, then the company id), 20 s per pick.
  insert into public.draft_picks (event_id, company_id, pick_no, score_avg, opens_at, closes_at)
  select p_event, c.id, n, a, now() + make_interval(secs => 20 * (n - 1)), now() + make_interval(secs => 20 * n)
    from (select c.id, app.score_so_far(c.id) as a,
                 row_number() over (order by app.score_so_far(c.id), c.ticker collate "C", c.id) as n
            from public.companies c where c.event_id = p_event and c.squad_id is not null) c;
  -- Every company gets its 20 seconds: the draft's deadline moves later if the schedule left too little time, and
  -- hiring for Round 3 keeps at least 10 minutes after it.
  v_end := now() + make_interval(secs => 20 * v_n + 20);
  update public.deadlines set at = v_end where event_id = p_event and code = 'DRAFT' and at < v_end;
  update public.deadlines set at = v_end + interval '10 minutes'
   where event_id = p_event and code = 'HIRE_5' and at < v_end + interval '10 minutes';
  perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'start'));
  return true;
end
$$;
revoke all on function app.start_draft(uuid) from public, anon, authenticated;

create or replace function app.enter_saturation(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_event public.events;
  v_txn uuid := gen_random_uuid();
  v_total bigint;
  v_started boolean;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> 'PRIMUS' then
    return;
  end if;
  -- The Finance injection: 50% of each fund's starting capital, once.
  if not exists (select 1 from public.ledger_entries where event_id = p_event and kind = 'INJECTION') then
    create temporary table if not exists _inj (team_id uuid, amount bigint) on commit drop;
    truncate _inj;
    insert into _inj
    select t.id, coalesce((select sum(l.cash_delta_cents) from public.ledger_entries l
                            where l.team_id = t.id and l.kind = 'STARTING_CASH'), 0) / 2
      from public.teams t where t.event_id = p_event and t.track = 'FINANCE';
    delete from _inj where amount <= 0;
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
    select p_event, v_txn, 'INJECTION', team_id, amount, 'Round 3 injection: 50% of starting capital' from _inj;
    select coalesce(sum(amount), 0) into v_total from _inj;
    if v_total > 0 then
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
      values (p_event, v_txn, 'INJECTION', null, -v_total, 'Paid by the exchange');
      update public.teams t set cash_cents = t.cash_cents + i.amount from _inj i where t.id = i.team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
      insert into public.public_ledger (event_id, txn_id, kind, label, cash_cents)
      values (p_event, v_txn, 'INJECTION', 'Round 3: every fund received 50% of its starting capital', v_total);
    end if;
  end if;
  insert into public.subrounds (event_id, k) values (p_event, 5) on conflict do nothing;
  v_started := app.start_draft(p_event);
  insert into public.bulletins (event_id, kind, title, body, published_at)
  values (p_event, 'GENERAL', 'Round 3: market saturation',
          case when v_started
               then 'The problem statements are out. Product teams pick in the draft (lowest score first, 20 seconds each). '
               else 'The problem statements are coming: the draft starts as soon as the organisers publish them. ' end
          || 'Every fund has received 50% of its starting capital.', now());
  if not v_started then
    perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'waiting'));
  end if;
end
$$;

-- Replaces the statements (rows: [{number, title, body, cap?}]) until the first pick is made. They must have room
-- for every company. Uploaded during Round 3 (late, or to correct them before anyone picked), the draft (re)starts.
create or replace function public.set_problem_statements(p_event uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  n int;
  v_companies int;
  v_room int;
begin
  perform app.require_organiser();
  perform 1 from public.events where id = p_event for no key update;
  if exists (select 1 from public.draft_picks where event_id = p_event and statement_id is not null) then
    return app.fail('DRAFT_STARTED', 'A company has already picked; the statements can no longer change.');
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    return app.fail('BAD_CONTENT', 'Upload at least one problem statement.');
  end if;
  select count(*) into v_companies from public.companies c
   where c.event_id = p_event and (c.squad_id is not null or not exists (select 1 from public.squads s where s.event_id = p_event));
  select coalesce(sum(coalesce(nullif(x ->> 'cap', '')::int, 5)), 0) into v_room from jsonb_array_elements(p_rows) x;
  if v_room < v_companies then
    return app.fail('NOT_ENOUGH_ROOM',
      format('These statements have room for %s companies, but there are %s. Add statements or raise their caps.', v_room, v_companies));
  end if;
  delete from public.draft_picks where event_id = p_event;
  delete from public.problem_statements where event_id = p_event;
  insert into public.problem_statements (event_id, number, title, body, cap)
  select p_event, coalesce((x ->> 'number')::smallint, o::smallint), btrim(x ->> 'title'), btrim(x ->> 'body'),
         coalesce(nullif(x ->> 'cap', '')::smallint, 5)
    from jsonb_array_elements(p_rows) with ordinality t(x, o);
  get diagnostics n = row_count;
  return app.ok(jsonb_build_object('statements', n, 'draft_started', app.start_draft(p_event)));
end
$$;

-- ───────────────────────────── 3. The heartbeat tells the screens ─────────────────────────────

select app.patch_functions(
  '      v_actions := v_actions || (''hiring closed '' || v_k);',
  '      v_actions := v_actions || (''hiring closed '' || v_k);
      perform app.broadcast(p_event, ''subround'', jsonb_build_object(''k'', v_k, ''step'', ''hiring_closed''));');
select app.patch_functions(
  '      v_actions := v_actions || (''escrow settled '' || v_k || '': '' || n);',
  '      v_actions := v_actions || (''escrow settled '' || v_k || '': '' || n);
      perform app.broadcast(p_event, ''subround'', jsonb_build_object(''k'', v_k, ''step'', ''due''));');
select app.patch_functions(
  '      v_actions := v_actions || (''ratings closed '' || v_k);',
  '      v_actions := v_actions || (''ratings closed '' || v_k);
      perform app.broadcast(p_event, ''subround'', jsonb_build_object(''k'', v_k, ''step'', ''rated''));');

-- ───────────────────────────── 4. Offers say whom they concern ─────────────────────────────

select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''firm'', p_firm, ''company'', v_company.id));',
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''firm'', p_firm, ''product'', v_company.product_team_id));');
select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer));',
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer, ''firm'', v_offer.firm_team_id, ''product'', v_company.product_team_id));');
select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer, ''accepted'', true));',
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer, ''accepted'', true, ''firm'', v_offer.firm_team_id, ''product'', v_company.product_team_id));');
insert into supabase_migrations.schema_migrations (version, name) values ('20261115000038', 'primus_event_safety') on conflict (version) do nothing;
commit;

-- ========== 20261115000039_primus_badges.sql ==========
begin;
-- Badges for a PRIMUS event: team_badge_facts also says the event's format and, about the calling team only, how many
-- firms its company hired (Product) and its own clients and the stars they gave (Consulting). apps/web/lib/team/badges.ts
-- shows each format its own badges (a PRIMUS night has no rescue deal or flash answer to earn a badge with).

do $$
declare
  d text;
begin
  d := pg_get_functiondef('public.team_badge_facts()'::regprocedure);
  if strpos(d, '''hires''') = 0 then
    d := replace(d, '    ''track'', v_team.track,',
      '    ''track'', v_team.track,
    ''format'', (select e.format from public.events e where e.id = v_team.event_id),
    ''hires'', case when v_company.id is null or v_team.track <> ''PRODUCT'' then 0
                    else (select count(*) from public.engagements e where e.company_id = v_company.id) end,
    ''clients'', (select count(*) from public.engagements e where e.firm_team_id = v_team.id),
    ''five_stars'', (select count(*) from public.engagements e where e.firm_team_id = v_team.id and e.rating = 5 and not e.rating_default),
    ''ratings'', (select count(*) from public.engagements e where e.firm_team_id = v_team.id and e.rating is not null),
    ''rating_avg'', (select round(avg(e.rating), 2) from public.engagements e where e.firm_team_id = v_team.id and e.rating is not null),');
    execute d;
  end if;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261115000039', 'primus_badges') on conflict (version) do nothing;
commit;

-- ========== 20261115000040_draft_turns.sql ==========
begin;
-- Round 3's draft tells the screens whose pick it is. Each draft broadcast names the Product team now on the clock
-- (so its screen can sound "Your pick!"), and a pick given by default (20 seconds ran out) is broadcast too: before,
-- screens only heard of picks made by hand, so the next team could miss the start of its own 20 seconds.

create or replace function app.on_the_clock(p_event uuid)
returns uuid
language sql stable
as $$
  select c.product_team_id from public.companies c where c.id = (app.current_pick(p_event)).company_id
$$;
revoke all on function app.on_the_clock(uuid) from public, anon, authenticated;

select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''draft'', jsonb_build_object(''step'', ''pick'', ''pick_no'', v_pick.pick_no));',
  'perform app.broadcast(v_team.event_id, ''draft'', jsonb_build_object(''step'', ''pick'', ''pick_no'', v_pick.pick_no, ''next_product'', app.on_the_clock(v_team.event_id)));');

select app.patch_functions(
  '  perform app.broadcast(p_event, ''draft'', jsonb_build_object(''step'', ''start''));
  return true;',
  '  perform app.broadcast(p_event, ''draft'', jsonb_build_object(''step'', ''start'', ''next_product'', app.on_the_clock(p_event)));
  return true;');

create or replace function app.draft_tick(p_event uuid)
returns int
language plpgsql
as $$
declare
  v_pick public.draft_picks;
  n int := 0;
begin
  loop
    v_pick := app.current_pick(p_event);
    exit when v_pick.company_id is null;
    exit when v_pick.closes_at > now() and not app.deadline_passed(p_event, 'DRAFT');
    update public.draft_picks set statement_id = app.open_statement(p_event), picked_at = now(), by_default = true
     where company_id = v_pick.company_id;
    exit when (select statement_id from public.draft_picks where company_id = v_pick.company_id) is null; -- no room left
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
insert into supabase_migrations.schema_migrations (version, name) values ('20261115000040', 'draft_turns') on conflict (version) do nothing;
commit;

-- ========== 20261115000041_display_primus.sql ==========
begin;
-- The big screen (the DISPLAY account) reads every event's public data through app.sees_all_events(), but the PRIMUS
-- tables only let teams of the event and staff read them, so the projector could show no crisis card, no hire and
-- nothing of the Round 3 draft. It may now read what is public to every team anyway: the sub-rounds, the crisis cards
-- dealt, who hired whom, the draft, and the problem statements from Round 3 on.

create policy subrounds_display on public.subrounds for select to authenticated using (app.sees_all_events());
create policy subround_crises_display on public.subround_crises for select to authenticated using (app.sees_all_events());
create policy engagements_display on public.engagements for select to authenticated using (app.sees_all_events());
create policy draft_picks_display on public.draft_picks for select to authenticated using (app.sees_all_events());
create policy problem_statements_display on public.problem_statements for select to authenticated
  using (app.sees_all_events() and (select current_phase from public.events e where e.id = event_id) >= 'SATURATION');
insert into supabase_migrations.schema_migrations (version, name) values ('20261115000041', 'display_primus') on conflict (version) do nothing;
commit;

-- ========== 20261116000042_sectors.sql ==========
begin;
-- Sectors: an event can be split across 2 to 6 sectors (for example Luxury, FMCG and Energy).
--
-- The draw. A problem deck of 2 to 6 cards (fewer than squads + 2) is a set of sectors, one card each: the lottery
-- shuffles the squads and deals them round the cards, so each sector gets an equal share (counts differ by at most
-- one), and each squad's card is chosen at once. Seeded like the rest of the draw (stream 'problems'), so the public
-- lottery record proves every squad's sector. Mirrors dealProblemCards in packages/engine.
--
-- The crises. A crisis card may name a sector. When it does, every company of that sector gets its sector's card in
-- each crisis: the card whose number is k in crisis k (else the sector's cards in turn). Every company of a sector
-- faces the same card. Cards without a sector are dealt by the lottery as before.
--
-- Round 3. A problem statement may name a sector. A company may draft only its own sector's statements, a pick that
-- runs out gives the least-crowded statement of its own sector, and each sector's statements must have room for
-- that sector's companies before the draft starts.

create or replace function app.norm_sector(p text)
returns text
language sql immutable parallel safe
as $$ select nullif(lower(btrim(coalesce(p, ''))), '') $$;

-- A company's sector: the sector on its squad's chosen problem card.
create or replace function app.company_sector(p_company uuid)
returns text
language sql stable
as $$
  select app.norm_sector(pc.sector)
    from public.companies c join public.squads s on s.id = c.squad_id join public.problem_cards pc on pc.id = s.chosen_card_id
   where c.id = p_company
$$;

-- ───────────────────────────── The draw ─────────────────────────────

create or replace function app.problem_deck_size_ok(p_cards integer, p_squads integer)
returns boolean
language sql immutable parallel safe
as $$
  select p_cards = 1 or p_cards between 2 and 6 or p_cards >= p_squads + 2
$$;

create or replace function app.lottery_draw(p_root text, p_product text[], p_consulting text[], p_finance text[], p_cards text[])
returns jsonb
language plpgsql immutable parallel safe
as $$
declare
  n int := coalesce(array_length(p_product, 1), 0);
  st app.rng_state;
  p text[];
  c text[];
  f text[];
  hands text[][];
  left_count int[];
  candidates text[];
  hand text[];
  pick bigint;
  cycle text[];
  covers int[][];
  out jsonb := '[]'::jsonb;
  s int;
  k int;
  idx int;
  pos int;
  squad int;
  rec record;
  v_few boolean;
  v_order text[];
begin
  if coalesce(array_length(p_consulting, 1), 0) <> n or coalesce(array_length(p_finance, 1), 0) <> n then
    raise exception 'tracks must be the same size';
  end if;
  if n < 3 then
    raise exception 'coverage needs at least 3 squads';
  end if;
  if (select count(distinct x) from unnest(p_cards) x) <> coalesce(array_length(p_cards, 1), 0) then
    raise exception 'duplicate card ids';
  end if;
  if coalesce(array_length(p_cards, 1), 0) <> 1 and coalesce(array_length(p_cards, 1), 0) < n + 2
     and coalesce(array_length(p_cards, 1), 0) not between 2 and 6 then
    raise exception 'the deck needs 1 card, 2 to 6 sector cards, or at least 2 more cards than there are squads';
  end if;

  -- Squads.
  st := app.rng_new(p_root, 'squads');
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_product) x order by x collate "C"));
    st := rec.st; p := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_consulting) x order by x collate "C"));
    st := rec.st; c := rec.result;
  select * into rec from app.rng_shuffle(st, array(select x from unnest(p_finance) x order by x collate "C"));
    st := rec.st; f := rec.result;

  -- Problem cards. One-case mode: a one-card deck gives every squad that card and draws nothing.
  st := app.rng_new(p_root, 'problems');
  left_count := array_fill(3, array[array_length(p_cards, 1)]);
  hands := array_fill(null::text, array[n, 3]);
  -- Sector mode: 2 to 6 cards (fewer than squads + 2) are sectors. Squads are shuffled and dealt round the cards, so
  -- every card gets an equal share (the counts differ by at most one); each squad gets one card, already chosen.
  v_few := array_length(p_cards, 1) between 2 and 6 and array_length(p_cards, 1) < n + 2;
  if v_few then
    select * into rec from app.rng_shuffle(st, array(select g::text from generate_series(0, n - 1) g));
      st := rec.st; v_order := rec.result;
    for pos in 1..n loop
      hands[v_order[pos]::int + 1][1] := p_cards[((pos - 1) % array_length(p_cards, 1)) + 1];
    end loop;
  end if;
  for s in 1..n loop
    if v_few then
      continue;
    end if;
    if array_length(p_cards, 1) = 1 then
      hands[s][1] := p_cards[1];
      continue;
    end if;
    hand := '{}';
    for k in 1..3 loop
      candidates := '{}';
      for idx in 1..array_length(p_cards, 1) loop
        if left_count[idx] > 0 and not (p_cards[idx] = any (hand)) then
          candidates := candidates || p_cards[idx];
        end if;
      end loop;
      if coalesce(array_length(candidates, 1), 0) = 0 then
        raise exception 'the deck cannot deal 3 distinct cards to every squad';
      end if;
      select * into rec from app.rng_int(st, array_length(candidates, 1));
    st := rec.st; pick := rec.val;
      hand := hand || candidates[pick + 1];
      idx := array_position(p_cards, candidates[pick + 1]);
      left_count[idx] := left_count[idx] - 1;
    end loop;
    hands[s][1] := hand[1];
    hands[s][2] := hand[2];
    hands[s][3] := hand[3];
  end loop;

  -- Coverage: squads in a random cycle; each consultant covers the next two squads' companies.
  st := app.rng_new(p_root, 'coverage');
  select * into rec from app.rng_shuffle(st, array(select g::text from generate_series(0, n - 1) g));
    st := rec.st; cycle := rec.result;
  covers := array_fill(0, array[n, 2]);
  for pos in 1..n loop
    squad := cycle[pos]::int + 1;
    covers[squad][1] := cycle[(pos % n) + 1]::int + 1;
    covers[squad][2] := cycle[((pos + 1) % n) + 1]::int + 1;
  end loop;

  for s in 1..n loop
    out := out || jsonb_build_object(
      'number', s,
      'product', p[s],
      'consulting', c[s],
      'finance', f[s],
      'cards', case when array_length(p_cards, 1) = 1 or v_few then jsonb_build_array(hands[s][1])
                    else jsonb_build_array(hands[s][1], hands[s][2], hands[s][3]) end,
      'covers', jsonb_build_array(p[covers[s][1]], p[covers[s][2]]));
  end loop;
  return out;
end
$$;


-- ───────────────────────────── The crises ─────────────────────────────

alter table public.crisis_cards add column if not exists sector text check (length(sector) <= 100);
alter table public.crisis_cards drop constraint if exists crisis_cards_event_id_category_number_key;
create unique index if not exists crisis_cards_unique_uq on public.crisis_cards (event_id, coalesce(app.norm_sector(sector), ''), category, number);

-- The card this company gets in crisis k from its own sector's cards, or null (no sector, or no card for it).
create or replace function app.sector_crisis_card(p_company uuid, p_k int)
returns uuid
language sql stable
as $$
  with mine as (
    select k.id, k.number, row_number() over (order by k.number, k.category collate "C", k.id) as i, count(*) over () as n
      from public.crisis_cards k join public.companies c on c.event_id = k.event_id
     where c.id = p_company and app.norm_sector(k.sector) is not null and app.norm_sector(k.sector) = app.company_sector(p_company))
  select coalesce((select id from mine where number = p_k order by i limit 1),
                  (select id from mine where i = ((p_k - 1) % n) + 1 limit 1))
$$;
revoke all on function app.sector_crisis_card(uuid, int) from public, anon, authenticated;

select app.patch_functions(
  '  select p_event, c.id, p_k, v_cards[s.number]::uuid',
  '  select p_event, c.id, p_k, coalesce(app.sector_crisis_card(c.id, p_k), v_cards[s.number]::uuid)');

create or replace function public.upload_crisis_deck(p_event uuid, p_cards jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_n int;
  c jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    raise exception 'no such event';
  end if;
  if v_event.drawn_at is not null then
    return app.fail('TOO_LATE', 'The crisis deck is fixed once the squads have been drawn.');
  end if;
  if jsonb_typeof(p_cards) is distinct from 'array' then
    return app.fail('BAD_DECK', 'The deck is a list of cards.');
  end if;
  v_n := jsonb_array_length(p_cards);
  if v_n < 1 or v_n > 500 then
    return app.fail('BAD_DECK', 'The crisis deck needs 1 to 500 cards.');
  end if;
  for c in select * from jsonb_array_elements(p_cards) loop
    if jsonb_typeof(c) <> 'object'
       or jsonb_typeof(c -> 'number') <> 'number' or (c ->> 'number')::numeric <> trunc((c ->> 'number')::numeric)
       or (c ->> 'number')::numeric not between 1 and 999
       or coalesce(btrim(c ->> 'category'), '') = '' or coalesce(btrim(c ->> 'title'), '') = '' or coalesce(btrim(c ->> 'body'), '') = ''
       or length(c ->> 'title') > 200 or length(c ->> 'body') > 4000 or length(c ->> 'category') > 100
       or length(coalesce(c ->> 'sector', '')) > 100 then
      return app.fail('BAD_DECK', format('Card %s #%s needs a category, a number from 1 to 999, a title and a body.',
                                         coalesce(c ->> 'category', '?'), coalesce(c ->> 'number', '?')));
    end if;
  end loop;
  if (select count(distinct (coalesce(app.norm_sector(x ->> 'sector'), ''), btrim(x ->> 'category'), (x ->> 'number')::numeric::int))
        from jsonb_array_elements(p_cards) x) <> v_n then
    return app.fail('BAD_DECK', 'Each sector, category and number must be unique.');
  end if;
  delete from public.crisis_cards where event_id = p_event;
  insert into public.crisis_cards (event_id, category, number, title, body, sector)
  select p_event, btrim(x ->> 'category'), (x ->> 'number')::numeric::int, btrim(x ->> 'title'), btrim(x ->> 'body'),
         nullif(btrim(coalesce(x ->> 'sector', '')), '')
    from jsonb_array_elements(p_cards) x;
  perform app.broadcast_staff(p_event, 'content');
  return app.ok(jsonb_build_object('cards', v_n, 'categories', (select count(distinct category) from public.crisis_cards where event_id = p_event)));
end
$$;

-- ───────────────────────────── Round 3 ─────────────────────────────

alter table public.problem_statements add column if not exists sector text check (length(sector) <= 100);

-- A sector whose statements have too little room for its companies, as "sector: room/companies" (null: all fit).
-- Only once the squads are drawn (before, a company has no sector), and only for statements that name a sector.
create or replace function app.sector_room_short(p_event uuid)
returns text
language sql stable
as $$
  select string_agg(format('%s has room for %s but %s companies', d.sec, d.room, d.n), '; ' order by d.sec)
    from (select x.sec, count(*) as n,
                 (select coalesce(sum(st.cap), 0) from public.problem_statements st
                   where st.event_id = p_event and app.norm_sector(st.sector) = x.sec) as room
            from (select app.company_sector(c.id) as sec from public.companies c
                   where c.event_id = p_event and c.squad_id is not null) x
           where x.sec is not null
           group by x.sec) d
   where exists (select 1 from public.problem_statements st where st.event_id = p_event and st.sector is not null)
     and d.room < d.n
$$;
revoke all on function app.sector_room_short(uuid) from public, anon, authenticated;

create or replace function app.start_draft(p_event uuid)
returns boolean
language plpgsql
as $$
declare
  v_event public.events;
  v_n int;
  v_room int;
  v_end timestamptz;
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
  -- Lowest score so far first (ties: the lower ticker, then the company id), 20 s per pick.
  insert into public.draft_picks (event_id, company_id, pick_no, score_avg, opens_at, closes_at)
  select p_event, c.id, n, a, now() + make_interval(secs => 20 * (n - 1)), now() + make_interval(secs => 20 * n)
    from (select c.id, app.score_so_far(c.id) as a,
                 row_number() over (order by app.score_so_far(c.id), c.ticker collate "C", c.id) as n
            from public.companies c where c.event_id = p_event and c.squad_id is not null) c;
  -- Every company gets its 20 seconds: the draft's deadline moves later if the schedule left too little time, and
  -- hiring for Round 3 keeps at least 10 minutes after it.
  v_end := now() + make_interval(secs => 20 * v_n + 20);
  update public.deadlines set at = v_end where event_id = p_event and code = 'DRAFT' and at < v_end;
  update public.deadlines set at = v_end + interval '10 minutes'
   where event_id = p_event and code = 'HIRE_5' and at < v_end + interval '10 minutes';
  perform app.broadcast(p_event, 'draft', jsonb_build_object('step', 'start'));
  return true;
end
$$;
revoke all on function app.start_draft(uuid) from public, anon, authenticated;

create or replace function public.set_problem_statements(p_event uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  n int;
  v_companies int;
  v_room int;
  v_short text;
begin
  perform app.require_organiser();
  perform 1 from public.events where id = p_event for no key update;
  if exists (select 1 from public.draft_picks where event_id = p_event and statement_id is not null) then
    return app.fail('DRAFT_STARTED', 'A company has already picked; the statements can no longer change.');
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    return app.fail('BAD_CONTENT', 'Upload at least one problem statement.');
  end if;
  select count(*) into v_companies from public.companies c
   where c.event_id = p_event and (c.squad_id is not null or not exists (select 1 from public.squads s where s.event_id = p_event));
  select coalesce(sum(coalesce(nullif(x ->> 'cap', '')::int, 5)), 0) into v_room from jsonb_array_elements(p_rows) x;
  if v_room < v_companies then
    return app.fail('NOT_ENOUGH_ROOM',
      format('These statements have room for %s companies, but there are %s. Add statements or raise their caps.', v_room, v_companies));
  end if;
  -- With sectors, each sector's statements must have room for that sector's companies (known once drawn).
  if exists (select 1 from jsonb_array_elements(p_rows) x where app.norm_sector(x ->> 'sector') is not null) then
    select string_agg(format('%s: room for %s, %s companies', d.sec, d.room, d.n), '; ' order by d.sec) into v_short
      from (select y.sec, count(*) as n,
                   (select coalesce(sum(coalesce(nullif(x ->> 'cap', '')::int, 5)), 0) from jsonb_array_elements(p_rows) x
                     where app.norm_sector(x ->> 'sector') = y.sec) as room
              from (select app.company_sector(c.id) as sec from public.companies c
                     where c.event_id = p_event and c.squad_id is not null) y
             where y.sec is not null
             group by y.sec) d
     where d.room < d.n;
    if v_short is not null then
      return app.fail('NOT_ENOUGH_ROOM', 'Each sector needs room for its companies. ' || v_short || '. Add statements or raise their caps.');
    end if;
  end if;
  delete from public.draft_picks where event_id = p_event;
  delete from public.problem_statements where event_id = p_event;
  insert into public.problem_statements (event_id, number, title, body, cap, sector)
  select p_event, coalesce((x ->> 'number')::smallint, o::smallint), btrim(x ->> 'title'), btrim(x ->> 'body'),
         coalesce(nullif(x ->> 'cap', '')::smallint, 5), nullif(btrim(coalesce(x ->> 'sector', '')), '')
    from jsonb_array_elements(p_rows) with ordinality t(x, o);
  get diagnostics n = row_count;
  return app.ok(jsonb_build_object('statements', n, 'draft_started', app.start_draft(p_event)));
end
$$;


-- The least-crowded statement with room in this company's sector (when the statements have sectors), else any.
create or replace function app.open_statement(p_event uuid, p_company uuid)
returns uuid
language sql stable
as $$
  select s.id from public.problem_statements s
   where s.event_id = p_event
     and (select count(*) from public.draft_picks d where d.statement_id = s.id) < s.cap
   order by (app.norm_sector(s.sector) is not distinct from app.company_sector(p_company)) desc,
            (select count(*) from public.draft_picks d where d.statement_id = s.id), s.number
   limit 1
$$;
revoke all on function app.open_statement(uuid, uuid) from public, anon, authenticated;

select app.patch_functions(
  'set statement_id = app.open_statement(p_event), picked_at = now(), by_default = true',
  'set statement_id = app.open_statement(p_event, v_pick.company_id), picked_at = now(), by_default = true');

select app.patch_functions(
  '  if v_st.id is null then
    return app.fail(''NO_SUCH_STATEMENT'', ''No such problem statement.'');
  end if;',
  '  if v_st.id is null then
    return app.fail(''NO_SUCH_STATEMENT'', ''No such problem statement.'');
  end if;
  if app.norm_sector(v_st.sector) is not null and app.norm_sector(v_st.sector) is distinct from app.company_sector(v_pick.company_id) then
    return app.fail(''WRONG_SECTOR'', format(''Statement %s belongs to the %s sector; pick one of your own sector.'', v_st.number, v_st.sector));
  end if;');

revoke all on function app.norm_sector(text), app.company_sector(uuid) from public, anon, authenticated;

select app.patch_functions(
  'The problem deck needs exactly 1 card (one case for every squad) or at least %s cards (squads + 2) before the event starts.',
  'The problem deck needs 1 card (one case for every squad), 2 to 6 cards (one per sector) or at least %s cards (squads + 2) before the event starts.');

select app.patch_functions(
  'The deck needs exactly 1 card (every squad plays the same case) or at least %s cards (squads + 2), and at most 999.',
  'The deck needs 1 card (every squad plays the same case), 2 to 6 cards (one per sector) or at least %s cards (squads + 2), and at most 999.');

-- Each drafting company's sector, for the big screen's draft board (the display account may not read the squads'
-- problem cards). Only what the draft already makes public: the companies in the draft and their sectors.
create or replace function public.draft_sectors(p_event uuid)
returns table (company_id uuid, sector text)
language sql stable security definer set search_path = ''
as $$
  select d.company_id, coalesce(pc.sector, '')
    from public.draft_picks d
    join public.companies c on c.id = d.company_id
    join public.squads s on s.id = c.squad_id
    left join public.problem_cards pc on pc.id = s.chosen_card_id
   where d.event_id = p_event and (app.sees_all_events() or p_event = app.my_event_id())
$$;
revoke all on function public.draft_sectors(uuid) from public, anon;
grant execute on function public.draft_sectors(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000042', 'sectors') on conflict (version) do nothing;
commit;

-- ========== 20261116000043_company_sectors.sql ==========
begin;
-- Every listed company's sector, for the sector race on the big screen and the Market page. Public data only: a
-- company's ticker is public from READING, and its sector is the problem card its squad drew (the same for everyone
-- watching). Companies without a ticker (before the PRD) are left out.

create or replace function public.company_sectors(p_event uuid)
returns table (company_id uuid, ticker text, sector text)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.ticker, coalesce(nullif(btrim(pc.sector), ''), '')
    from public.companies c
    join public.squads s on s.id = c.squad_id
    left join public.problem_cards pc on pc.id = s.chosen_card_id
   where c.event_id = p_event and c.ticker is not null
     and (app.sees_all_events() or p_event = app.my_event_id())
     and (select current_phase from public.events e where e.id = p_event) >= 'READING'
$$;
revoke all on function public.company_sectors(uuid) from public, anon;
grant execute on function public.company_sectors(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000043', 'company_sectors') on conflict (version) do nothing;
commit;

-- ========== 20261116000044_seed_sectors.sql ==========
begin;
-- Seeding an event with sector crisis cards (pnpm seed --crises seed/sectors/crisis-cards.csv) keeps each card's
-- sector: seed_event wrote only the category, number, title and body.
select app.patch_functions(
  '  insert into public.crisis_cards (event_id, category, number, title, body)
  select v_event, x ->> ''category'', coalesce((x ->> ''number'')::smallint, 1), x ->> ''title'', x ->> ''body''',
  '  insert into public.crisis_cards (event_id, category, number, title, body, sector)
  select v_event, x ->> ''category'', coalesce((x ->> ''number'')::smallint, 1), x ->> ''title'', x ->> ''body'',
         nullif(btrim(coalesce(x ->> ''sector'', '''')), '''')');

-- A draft longer than planned pushes the rest of Round 3 (hiring, the solution's due time, ratings, its trading
-- rounds and the phase's end) later by the same amount, so every step keeps its planned length. Before, only the
-- draft's and hiring's deadlines moved, and in a fast rehearsal the solution could fall due before hiring closed.
select app.patch_functions(
  '  v_end timestamptz;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> ''PRIMUS'' or v_event.current_phase <> ''SATURATION''',
  '  v_end timestamptz;
  v_draft timestamptz;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.format <> ''PRIMUS'' or v_event.current_phase <> ''SATURATION''');
select app.patch_functions(
  '  update public.deadlines set at = v_end where event_id = p_event and code = ''DRAFT'' and at < v_end;',
  '  select at into v_draft from public.deadlines where event_id = p_event and code = ''DRAFT'';
  if v_draft is not null and v_draft < v_end then
    perform app.shift_schedule(p_event, v_draft, v_end - v_draft);
  end if;');
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000044', 'seed_sectors') on conflict (version) do nothing;
commit;

-- ========== 20261116000045_team_channels.sql ==========
begin;
-- Hiring offers go only to the screens of the two teams they are between, and to the organisers' consoles.
--
-- Realtime counts every message once per screen that receives it, against the project's messages-per-second limit
-- (averaged over a minute; when it is reached, Realtime drops broadcasts until the average falls). An offer sent on
-- the event channel reaches every screen of the night: with 600 screens, the first minute of hiring (100 or more
-- offers) is over 1,000 messages a second, and a round's clearing sent in that minute could be dropped for everyone.
-- The other teams' screens ignored those messages anyway (lib/live/channel.tsx). So each team now also hears its own
-- private topic, 'team:<team id>', and an offer is sent there, to the firm and the Product team, and to the staff.

-- 1. A team hears its own topic (and no one else's).
create or replace function app.can_hear(p_topic text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (p_topic like 'event:%' and exists (
       select 1 from public.events e
        where 'event:' || e.id::text = p_topic and (app.sees_all_events() or e.id = app.my_event_id())))
    or (p_topic like 'staff:%' and app.is_staff() and exists (
       select 1 from public.events e where 'staff:' || e.id::text = p_topic))
    or (p_topic like 'squad:%' and (
       (app.is_staff() and exists (select 1 from public.squads s where 'squad:' || s.id::text = p_topic))
       or 'squad:' || app.my_squad_id()::text = p_topic))
    or (p_topic like 'team:%' and 'team:' || app.my_team_id()::text = p_topic),
    false)
$$;

-- 2. An offer's message: the same payload as before (with the firm and the Product team named), on three topics.
create or replace function app.broadcast_offer(p_event uuid, p_payload jsonb, p_firm uuid, p_product uuid)
returns void
language plpgsql
as $$
declare
  v_msg jsonb := coalesce(p_payload, '{}'::jsonb)
                 || jsonb_build_object('firm', p_firm, 'product', p_product, 'kind', 'offers', 'event_id', p_event, 'at', now());
begin
  perform realtime.send(v_msg, 'offers', 'team:' || p_firm::text, true);
  perform realtime.send(v_msg, 'offers', 'team:' || p_product::text, true);
  perform realtime.send(v_msg, 'offers', 'staff:' || p_event::text, true);
end
$$;
revoke all on function app.broadcast_offer(uuid, jsonb, uuid, uuid) from public, anon, authenticated;

-- 3. make_offer and respond_offer send through it instead of the event channel.
select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''firm'', p_firm, ''product'', v_company.product_team_id));',
  'perform app.broadcast_offer(v_team.event_id, ''{}''::jsonb, p_firm, v_company.product_team_id);');
select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer, ''firm'', v_offer.firm_team_id, ''product'', v_company.product_team_id));',
  'perform app.broadcast_offer(v_team.event_id, jsonb_build_object(''offer'', p_offer), v_offer.firm_team_id, v_company.product_team_id);');
select app.patch_functions(
  'perform app.broadcast(v_team.event_id, ''offers'', jsonb_build_object(''offer'', p_offer, ''accepted'', true, ''firm'', v_offer.firm_team_id, ''product'', v_company.product_team_id));',
  'perform app.broadcast_offer(v_team.event_id, jsonb_build_object(''offer'', p_offer, ''accepted'', true), v_offer.firm_team_id, v_company.product_team_id);');

-- Nothing sends offers on the event channel any more.
do $$
begin
  if exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace
              where s.nspname in ('app', 'public') and strpos(p.prosrc, 'app.broadcast(v_team.event_id, ''offers''') > 0) then
    raise exception 'an offer is still broadcast on the event channel';
  end if;
end
$$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000045', 'team_channels') on conflict (version) do nothing;
commit;

-- ========== 20261116000046_rehearsal_fixes.sql ==========
begin;
-- Two fixes from the 150-team PRIMUS bot rehearsal.

-- 1. A PRIMUS night has one consultant call (Call 1, from the squad draw until the IPO prices are known, judged when
--    round 4 clears). Calls 2 and 3 open on the classic night's plan and flash releases, which PRIMUS does not have,
--    so their slots could never open: the Calls page showed them as "not open yet" all night and they were judged as
--    missed at the close. The draw now creates them only for a classic night, and a PRIMUS night already drawn loses
--    its unused ones.
select app.patch_functions(
  'select p_event, v_consulting, v_company, n from generate_series(1, 3) n;',
  'select p_event, v_consulting, v_company, n from generate_series(1, case when v_event.format = ''PRIMUS'' then 1 else 3 end) n;');

delete from public.calls k
 using public.events e
 where e.id = k.event_id and e.format = 'PRIMUS' and k.call_no > 1 and k.judged_price is null;

-- 2. Round 3 keeps its order when the draft starts late. A draft that needs more time than planned moves the rest of
--    Round 3 later with it (hiring, the due time, the rating and the rounds keep their planned gaps); the older rule
--    on top of that, "hiring closes at least 10 minutes after the draft", counted real minutes, so on a fast rehearsal
--    clock it moved hiring past the due time and the rating. It is dropped: at the real speed hiring already runs
--    15 minutes after the draft.
select app.patch_functions(
  '  -- Every company gets its 20 seconds: the draft''s deadline moves later if the schedule left too little time, and
  -- hiring for Round 3 keeps at least 10 minutes after it.',
  '  -- Every company gets its 20 seconds: if the schedule left too little time, the draft''s deadline moves later and
  -- the rest of Round 3 with it (hiring, the due time and the rating keep their planned gaps).');
select app.patch_functions(
  '  update public.deadlines set at = v_end + interval ''10 minutes''
   where event_id = p_event and code = ''HIRE_5'' and at < v_end + interval ''10 minutes'';
',
  '');
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000046', 'rehearsal_fixes') on conflict (version) do nothing;
commit;

-- ========== 20261116000047_held_rounds.sql ==========
begin;
-- The clock never skips a round that is waiting for scores.
--
-- Some rounds open only once scores are released: in a PRIMUS event the last round of each crisis (for that crisis's
-- plan scores) and Round 3's last round (for the solution scores), on the classic night round 18 (for the flash
-- scores). When the scores come out late, the round opens late with its full length and the rest of the night moves
-- later with it. But auto-advance ended a phase on time whenever no round of it had a closing time still ahead, so a
-- round held past its planned close was skipped: in the PRIMUS bot rehearsal the solution scores came out after
-- Round 3's planned end, the market closed without the last round, and the solutions never moved a price. Now
-- auto-advance also waits while a round of the phase is held for scores (the organiser console says which, and an
-- organiser can still advance by hand, which skips it).

create or replace function app.round_waits(p_event uuid, p_number integer, p_waits_for public.submission_type)
returns boolean
language sql
stable
as $$
  select (p_waits_for is not null and not app.score_released(p_event, p_waits_for))
      or (p_waits_for is null and p_number = 18 and not app.score_released(p_event, 'FLASH')
          and exists (select 1 from public.events e where e.id = p_event and e.format = 'CLASSIC'))
$$;
revoke all on function app.round_waits(uuid, integer, public.submission_type) from public, anon, authenticated;

select app.patch_functions(
  '    if now() >= v_phase.ends_at
       and not exists (select 1 from public.rounds where event_id = p_event and phase = v_event.current_phase
                          and status <> ''CLEARED'' and closes_at > now()) then',
  '    if now() >= v_phase.ends_at
       and not exists (select 1 from public.rounds where event_id = p_event and phase = v_event.current_phase
                          and status <> ''CLEARED'' and closes_at > now())
       and not exists (select 1 from public.rounds where event_id = p_event and phase = v_event.current_phase
                          and status = ''SCHEDULED'' and app.round_waits(p_event, number, waits_for)) then');
insert into supabase_migrations.schema_migrations (version, name) values ('20261116000047', 'held_rounds') on conflict (version) do nothing;
commit;

-- ========== 20261117000048_desk_check_in.sql ==========
begin;
-- The registration desk: a team can sign in only after the desk has checked it in.
--
-- On the night every team's login card is printed in advance, but a card does nothing until an organiser checks that
-- team in at the registration desk (control panel → Desk): the organiser types the team's name and members, presses
-- Check in, and hands over the card. Until then the login is refused ("check in at the registration desk first"), and a
-- signed-in team that is checked out again loses access at once: the identity helpers below treat it as no team, so it
-- reads nothing of the game and can do nothing.
--
-- The rule is per event (events.desk_check_in). A live event starts with it on; a rehearsal starts with it off, and an
-- organiser can switch it either way on the Desk page (for example to try the desk on the demo event). Events that
-- existed before this migration keep it off, so nobody already playing is locked out.

alter table public.events add column desk_check_in boolean not null default false;
alter table public.teams add column checked_in_at timestamptz;
alter table public.teams add column checked_in_by uuid references auth.users (id) on delete set null;

create or replace function app.events_desk_default()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'INSERT' then
    new.desk_check_in := not coalesce(new.is_rehearsal, false);
  end if;
  return new;
end
$$;
create trigger events_desk_default before insert on public.events
  for each row execute function app.events_desk_default();

-- Whether a team may use the game now: its event does not require the desk, or the desk has checked it in.
create or replace function app.team_admitted(p_team uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select not e.desk_check_in or t.checked_in_at is not null
       from public.teams t join public.events e on e.id = t.event_id
      where t.id = p_team),
    false)
$$;

-- The identity helpers see a team only once it is admitted.
create or replace function app.my_team_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select a.team_id from public.accounts a
   where a.user_id = auth.uid() and (a.team_id is null or app.team_admitted(a.team_id))
$$;

create or replace function app.my_event_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select t.event_id
  from public.accounts a
  join public.teams t on t.id = a.team_id
  where a.user_id = auth.uid() and app.team_admitted(t.id)
$$;

create or replace function app.my_squad_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select s.id
  from public.accounts a
  join public.squads s
    on a.team_id in (s.product_team_id, s.consulting_team_id, s.finance_team_id)
  where a.user_id = auth.uid() and app.team_admitted(a.team_id)
$$;

create or replace function app.lock_caller_team()
returns public.teams
language sql
as $$
  select t.* from public.accounts a join public.teams t on t.id = a.team_id
   where a.user_id = auth.uid() and app.team_admitted(t.id)
   for no key update of t
$$;

-- Asked by the sign-in page right after the password is accepted: is this login a team the desk has not checked in?
create or replace function public.my_desk_status()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select jsonb_build_object('team', a.team_id is not null, 'admitted', a.team_id is null or app.team_admitted(a.team_id))
       from public.accounts a where a.user_id = auth.uid()),
    jsonb_build_object('team', false, 'admitted', false))
$$;

-- The team list (the roster): the registered teams' details, uploaded from the organisers' Excel sheet before the night
-- (control panel → Desk → Upload team list). The desk finds a team in it, corrects the details and admits it onto a
-- login card. Only staff read it; teams and the projector never see it.
create table public.roster (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  number int not null check (number between 1 and 99999),
  team_name text not null check (length(btrim(team_name)) between 1 and 80),
  track public.track,
  college text check (college is null or length(college) <= 160),
  email text check (email is null or length(email) <= 160),
  phone text check (phone is null or length(phone) <= 40),
  -- [{full_name, roll_number}], the team leader first.
  members jsonb not null default '[]' check (jsonb_typeof(members) = 'array' and jsonb_array_length(members) <= 5),
  -- Anything else the sheet had (column name → text), shown to the desk as it is.
  extra jsonb not null default '{}' check (jsonb_typeof(extra) = 'object'),
  source text not null default 'UPLOAD' check (source in ('UPLOAD', 'DESK')),
  -- The login card this team was admitted on.
  team_id uuid unique references public.teams (id) on delete set null,
  admitted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (event_id, number)
);
create index roster_event_idx on public.roster (event_id);
alter table public.roster enable row level security;
create policy roster_read on public.roster for select to authenticated using ((select app.is_staff()));
grant select on public.roster to authenticated;

-- Load the team list. p_rows: [{team_name, track?, college?, email?, phone?, members: [{full_name, roll_number?}],
-- extra?}]. With p_replace, every team not admitted yet is removed first (admitted teams are kept); new rows are
-- numbered after the highest number in use.
create or replace function public.import_roster(p_event uuid, p_rows jsonb, p_replace boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_r jsonb;
  v_next int;
  v_n int := 0;
  v_track public.track;
begin
  perform app.require_organiser();
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    return app.fail('EMPTY', 'The sheet has no teams.');
  end if;
  if jsonb_array_length(p_rows) > 2000 then
    return app.fail('TOO_MANY', 'At most 2,000 teams can be uploaded at once.');
  end if;
  if p_replace then
    delete from public.roster where event_id = p_event and team_id is null;
  end if;
  select coalesce(max(number), 0) + 1 into v_next from public.roster where event_id = p_event;
  for v_r in select x from jsonb_array_elements(p_rows) x loop
    v_track := case upper(left(btrim(coalesce(v_r ->> 'track', '')), 1))
                 when 'P' then 'PRODUCT' when 'C' then 'CONSULTING' when 'F' then 'FINANCE' end;
    insert into public.roster (event_id, number, team_name, track, college, email, phone, members, extra)
    values (p_event, v_next, left(btrim(v_r ->> 'team_name'), 80), v_track,
            nullif(left(btrim(coalesce(v_r ->> 'college', '')), 160), ''),
            nullif(left(btrim(coalesce(v_r ->> 'email', '')), 160), ''),
            nullif(left(btrim(coalesce(v_r ->> 'phone', '')), 40), ''),
            coalesce(v_r -> 'members', '[]'), coalesce(v_r -> 'extra', '{}'));
    v_next := v_next + 1;
    v_n := v_n + 1;
  end loop;
  return app.ok(jsonb_build_object('added', v_n, 'total', (select count(*) from public.roster where event_id = p_event)));
end
$$;

-- Admit a team (check it in), or save changes to one already in (p_edit): its name and 1 to 5 members (the leader
-- first), each a name and an optional roll number. With no card given, the team gets the lowest card of the track not
-- yet checked in. p_roster is the team-list row it came from (null for a walk-in, which is added to the list);
-- p_details holds the list's other fields (college, email, phone), saved back to that row.
create or replace function public.desk_check_in(p_event uuid, p_track public.track, p_code text, p_name text, p_members jsonb,
  p_roster uuid default null, p_edit boolean default false, p_details jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_name text := btrim(coalesce(p_name, ''));
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_m jsonb;
  v_n int;
  v_new boolean;
  v_roll text;
  v_roster public.roster;
begin
  perform app.require_organiser();
  if v_name = '' or length(v_name) > 80 then
    return app.fail('BAD_NAME', 'Enter the team name (up to 80 characters).');
  end if;
  if p_members is null or jsonb_typeof(p_members) <> 'array' then
    return app.fail('BAD_MEMBERS', 'Enter the team''s members.');
  end if;
  select count(*) into v_n from jsonb_array_elements(p_members) x where btrim(coalesce(x ->> 'full_name', '')) <> '';
  if v_n not between 1 and 5 then
    return app.fail('BAD_MEMBERS', 'A team has 1 to 5 members.');
  end if;

  if p_roster is not null then
    select * into v_roster from public.roster where id = p_roster and event_id = p_event for update;
    if not found then
      return app.fail('NO_ROSTER', 'That team is not in the team list.');
    end if;
    if v_roster.team_id is not null and v_code = '' then
      select code into v_code from public.teams where id = v_roster.team_id;
      p_edit := true;
    end if;
  end if;

  if v_code <> '' then
    select * into v_team from public.teams where event_id = p_event and code = v_code for update;
    if not found then
      return app.fail('NO_CARD', format('There is no login card %s in this event.', v_code));
    end if;
    if v_team.checked_in_at is not null and not coalesce(p_edit, false) then
      return app.fail('CARD_TAKEN', format('Card %s is already checked in to %s.', v_code, v_team.name));
    end if;
  else
    if p_track is null then
      return app.fail('NO_TRACK', 'Choose the team''s track.');
    end if;
    select * into v_team from public.teams
     where event_id = p_event and track = p_track and checked_in_at is null and not disqualified
     order by code limit 1 for update skip locked;
    if not found then
      return app.fail('NO_FREE_CARD', 'Every login card of this track is already checked in.');
    end if;
  end if;

  v_new := v_team.checked_in_at is null;
  update public.teams
     set name = v_name,
         checked_in_at = coalesce(checked_in_at, now()),
         checked_in_by = coalesce(checked_in_by, auth.uid())
   where id = v_team.id
  returning * into v_team;

  delete from public.members where team_id = v_team.id;
  for v_m in select x from jsonb_array_elements(p_members) x where btrim(coalesce(x ->> 'full_name', '')) <> '' loop
    v_roll := nullif(btrim(coalesce(v_m ->> 'roll_number', '')), '');
    if v_roll is not null and exists (select 1 from public.members where event_id = p_event and roll_number = v_roll) then
      raise exception 'roll number % is already in another team', v_roll using errcode = '23505';
    end if;
    insert into public.members (event_id, team_id, full_name, roll_number)
    values (p_event, v_team.id, left(btrim(v_m ->> 'full_name'), 120), v_roll);
  end loop;

  -- The team list keeps the corrected details and which card the team is on.
  if v_roster.id is null then
    select * into v_roster from public.roster where team_id = v_team.id;
  end if;
  if v_roster.id is null then
    insert into public.roster (event_id, number, team_name, track, source)
    values (p_event, (select coalesce(max(number), 0) + 1 from public.roster where event_id = p_event), v_name, v_team.track, 'DESK')
    returning * into v_roster;
  end if;
  update public.roster
     set team_name = v_name, track = v_team.track, team_id = v_team.id, admitted_at = coalesce(admitted_at, now()),
         members = (select coalesce(jsonb_agg(jsonb_build_object('full_name', btrim(x ->> 'full_name'),
                      'roll_number', nullif(btrim(coalesce(x ->> 'roll_number', '')), ''))), '[]')
                      from jsonb_array_elements(p_members) x where btrim(coalesce(x ->> 'full_name', '')) <> ''),
         college = case when p_details ? 'college' then nullif(left(btrim(coalesce(p_details ->> 'college', '')), 160), '') else college end,
         email = case when p_details ? 'email' then nullif(left(btrim(coalesce(p_details ->> 'email', '')), 160), '') else email end,
         phone = case when p_details ? 'phone' then nullif(left(btrim(coalesce(p_details ->> 'phone', '')), 40), '') else phone end,
         updated_at = now()
   where id = v_roster.id;

  return app.ok(jsonb_build_object(
    'card', v_team.code, 'track', v_team.track, 'new', v_new,
    'checked_in', (select count(*) from public.teams where event_id = p_event and checked_in_at is not null)));
exception
  when unique_violation then
    return app.fail('ROLL_TAKEN', sqlerrm);
end
$$;

-- Take a team off again: its login stops working at once (a team already signed in loses access on its next request).
-- Allowed until the lottery draw; after it the squads are fixed.
create or replace function public.desk_check_out(p_event uuid, p_team uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
begin
  perform app.require_organiser();
  if (select drawn_at from public.events where id = p_event) is not null then
    return app.fail('DRAWN', 'The squads have been drawn: a team cannot be checked out any more.');
  end if;
  update public.teams set checked_in_at = null, checked_in_by = null
   where id = p_team and event_id = p_event
  returning * into v_team;
  if not found then
    return app.fail('NO_CARD', 'That team is not in this event.');
  end if;
  delete from public.members where team_id = v_team.id;
  update public.roster set team_id = null, admitted_at = null, updated_at = now() where team_id = v_team.id;
  return app.ok(jsonb_build_object('card', v_team.code));
end
$$;

-- Switch the rule on or off for an event.
create or replace function public.set_desk_check_in(p_event uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  update public.events set desk_check_in = coalesce(p_on, false) where id = p_event;
  if not found then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  return app.ok(jsonb_build_object('on', coalesce(p_on, false)));
end
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.desk_check_in(uuid, public.track, text, text, jsonb, uuid, boolean, jsonb)', 'public.import_roster(uuid, jsonb, boolean)', 'public.desk_check_out(uuid, uuid)',
    'public.set_desk_check_in(uuid, boolean)', 'public.my_desk_status()'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- Internal: called only from the SECURITY DEFINER helpers and the trigger.
revoke all on function app.team_admitted(uuid) from public, anon, authenticated;
revoke all on function app.events_desk_default() from public, anon, authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261117000048', 'desk_check_in') on conflict (version) do nothing;
commit;

-- ========== 20261118000049_online_registration.sql ==========
begin;
-- Online registration before the night: a public form (/register) where a team signs up and is given its serial
-- number, the team's ID until the night. Sign-ups land in the team list (roster) as source ONLINE, so the desk finds
-- them by number, edits their details, picks their track from the dropdown and admits them onto a login card.
--
-- The form is served by the web app's server, which calls register_team with the service role: anon still executes
-- no function, and every sign-up passes the server's checks first.

alter table public.events add column if not exists registration_open boolean not null default false;

alter table public.roster drop constraint if exists roster_source_check;
alter table public.roster add constraint roster_source_check check (source in ('UPLOAD', 'DESK', 'ONLINE'));

-- The event the form signs teams up for: the named one, or else the newest event with registration open.
create or replace function public.registration_info(p_slug text default null)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select jsonb_build_object('slug', e.slug, 'name', e.name, 'open', e.registration_open,
                               'registered', (select count(*) from public.roster r where r.event_id = e.id))
       from public.events e
      where (p_slug is not null and e.slug = p_slug) or (p_slug is null and e.registration_open)
      order by e.created_at desc limit 1),
    jsonb_build_object('open', false))
$$;

-- One team's sign-up. p_form: {category: THAPAR|OUTSIDE, team_name, college (OUTSIDE), leader_email, leader_phone,
-- members: [{full_name, roll_number}] with the leader first, 2 to 5 of them; Thapar teams give every roll number}.
-- Returns the team's serial number. The same leader email signs up once per event.
create or replace function public.register_team(p_slug text, p_form jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_cat text := upper(btrim(coalesce(p_form ->> 'category', '')));
  v_name text := btrim(coalesce(p_form ->> 'team_name', ''));
  v_college text := btrim(coalesce(p_form ->> 'college', ''));
  v_email text := lower(btrim(coalesce(p_form ->> 'leader_email', '')));
  v_phone text := btrim(coalesce(p_form ->> 'leader_phone', ''));
  v_members jsonb;
  v_n int;
  v_missing_roll int;
  v_number int;
  v_dup int;
begin
  select * into v_event from public.events where slug = p_slug;
  if not found or not v_event.registration_open then
    return app.fail('CLOSED', 'Registration is closed.');
  end if;
  if v_cat not in ('THAPAR', 'OUTSIDE') then
    return app.fail('BAD_CATEGORY', 'Choose Thapar student or outside Thapar.');
  end if;
  if v_name = '' or length(v_name) > 80 then
    return app.fail('BAD_NAME', 'Enter the team name (up to 80 characters).');
  end if;
  if v_cat = 'OUTSIDE' and (v_college = '' or length(v_college) > 160) then
    return app.fail('BAD_COLLEGE', 'Enter your college name.');
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 160 then
    return app.fail('BAD_EMAIL', 'Enter the team leader''s email.');
  end if;
  if regexp_replace(v_phone, '[^0-9]', '', 'g') !~ '^[0-9]{10,13}$' or length(v_phone) > 40 then
    return app.fail('BAD_PHONE', 'Enter the team leader''s phone number (10 digits).');
  end if;
  if p_form -> 'members' is null or jsonb_typeof(p_form -> 'members') <> 'array' then
    return app.fail('BAD_MEMBERS', 'Enter the team''s members.');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'full_name', left(btrim(x ->> 'full_name'), 120),
           'roll_number', nullif(left(btrim(coalesce(x ->> 'roll_number', '')), 40), '')) order by i), '[]')
    into v_members
    from jsonb_array_elements(p_form -> 'members') with ordinality as m(x, i)
   where btrim(coalesce(x ->> 'full_name', '')) <> '';
  v_n := jsonb_array_length(v_members);
  if v_n not between 2 and 5 then
    return app.fail('BAD_MEMBERS', 'A team has 2 to 5 members, the leader included.');
  end if;
  if v_cat = 'THAPAR' then
    select count(*) into v_missing_roll from jsonb_array_elements(v_members) x where x ->> 'roll_number' is null;
    if v_missing_roll > 0 then
      return app.fail('BAD_ROLL', 'Enter every member''s roll number.');
    end if;
  end if;

  -- One number at a time per event, so two sign-ups never get the same one.
  perform pg_advisory_xact_lock(hashtextextended('roster:' || v_event.id::text, 0));
  select number into v_dup from public.roster where event_id = v_event.id and lower(email) = v_email limit 1;
  if found then
    return app.fail('ALREADY', format('This email has already registered a team: your team number is %s.', v_dup),
                    jsonb_build_object('number', v_dup));
  end if;
  if (select count(*) from public.roster where event_id = v_event.id) >= 3000 then
    return app.fail('FULL', 'Registration is full.');
  end if;
  select coalesce(max(number), 0) + 1 into v_number from public.roster where event_id = v_event.id;
  insert into public.roster (event_id, number, team_name, college, email, phone, members, extra, source)
  values (v_event.id, v_number, v_name,
          case when v_cat = 'THAPAR' then 'Thapar Institute' else v_college end,
          v_email, v_phone, v_members,
          jsonb_build_object('Category', case when v_cat = 'THAPAR' then 'Thapar student' else 'Outside Thapar' end,
                             'Registered', to_char(now() at time zone v_event.timezone, 'DD Mon HH24:MI')),
          'ONLINE');
  return app.ok(jsonb_build_object('number', v_number, 'team_name', v_name));
end
$$;

-- Open or close the online form.
create or replace function public.set_registration_open(p_event uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  update public.events set registration_open = coalesce(p_on, false) where id = p_event;
  if not found then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  return app.ok(jsonb_build_object('on', coalesce(p_on, false)));
end
$$;

-- Edit a registered team that is not admitted yet: name, track, contact details and members. (An admitted team is
-- edited through desk_check_in, which also updates its login card.)
create or replace function public.update_roster(p_roster uuid, p_name text, p_track public.track, p_members jsonb,
  p_details jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_row public.roster;
  v_name text := btrim(coalesce(p_name, ''));
  v_n int;
begin
  perform app.require_organiser();
  select * into v_row from public.roster where id = p_roster for update;
  if not found then
    return app.fail('NO_ROSTER', 'That team is not in the team list.');
  end if;
  if v_row.team_id is not null then
    return app.fail('ADMITTED', 'This team is already admitted: edit it from the admitted list.');
  end if;
  if v_name = '' or length(v_name) > 80 then
    return app.fail('BAD_NAME', 'Enter the team name (up to 80 characters).');
  end if;
  if p_members is null or jsonb_typeof(p_members) <> 'array' then
    return app.fail('BAD_MEMBERS', 'Enter the team''s members.');
  end if;
  select count(*) into v_n from jsonb_array_elements(p_members) x where btrim(coalesce(x ->> 'full_name', '')) <> '';
  if v_n not between 1 and 5 then
    return app.fail('BAD_MEMBERS', 'A team has 1 to 5 members.');
  end if;
  update public.roster
     set team_name = v_name, track = p_track,
         members = (select coalesce(jsonb_agg(jsonb_build_object('full_name', left(btrim(x ->> 'full_name'), 120),
                      'roll_number', nullif(left(btrim(coalesce(x ->> 'roll_number', '')), 40), '')) order by i), '[]')
                      from jsonb_array_elements(p_members) with ordinality as m(x, i) where btrim(coalesce(x ->> 'full_name', '')) <> ''),
         college = case when p_details ? 'college' then nullif(left(btrim(coalesce(p_details ->> 'college', '')), 160), '') else college end,
         email = case when p_details ? 'email' then nullif(left(btrim(coalesce(p_details ->> 'email', '')), 160), '') else email end,
         phone = case when p_details ? 'phone' then nullif(left(btrim(coalesce(p_details ->> 'phone', '')), 40), '') else phone end,
         updated_at = now()
   where id = p_roster;
  return app.ok(jsonb_build_object('number', v_row.number));
end
$$;

revoke all on function public.registration_info(text) from public, anon, authenticated;
revoke all on function public.register_team(text, jsonb) from public, anon, authenticated;
grant execute on function public.registration_info(text) to service_role;
grant execute on function public.register_team(text, jsonb) to service_role;

do $$
declare f text;
begin
  foreach f in array array['public.set_registration_open(uuid, boolean)', 'public.update_roster(uuid, text, public.track, jsonb, jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261118000049', 'online_registration') on conflict (version) do nothing;
commit;

-- ========== 20261119000050_run_the_event.sql ==========
begin;
-- Run the event by hand. The night's clock runs on planned times (phases, deadlines, trading rounds); these
-- functions let the organiser move that plan instead of waiting for it:
--
--   start_step_now(event, at)      what is planned at `at` happens now, and everything planned after it moves earlier
--                                  by the same amount (the gaps between later steps are kept)
--   delay_step(event, at, minutes) what is planned at `at` and everything after it moves later
--   start_next_phase_now(event, from)  end the current phase and start the next one now, with its schedule pulled in
--   set_manual_starts(event, on)   manual mode: no phase advances by itself, and in Round 2 the clock holds before
--                                  each crisis until the organiser starts it (trading stays open while it holds)
--
-- Every phase start and end, crisis step and trading round is written to event_log (staff only), with whether the
-- organiser did it or the clock did.

alter table public.events add column manual_starts boolean not null default false;

create table public.event_log (
  id bigint generated always as identity primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  at timestamptz not null default clock_timestamp(),
  kind text not null check (kind in ('PHASE', 'CRISIS', 'TRADING', 'CONTROL')),
  what text not null,
  by_organiser boolean not null default false,
  by_name text
);
create index event_log_event_idx on public.event_log (event_id, at);
alter table public.event_log enable row level security;
create policy event_log_read on public.event_log for select to authenticated using (app.is_staff());
grant select on public.event_log to authenticated;

-- Set for the rest of the transaction by the organiser's own actions, so the log can say who did it.
create or replace function app.mark_manual()
returns void
language sql
as $$
  select set_config('msim.manual', coalesce((select display_name from public.accounts where user_id = auth.uid()), 'Organiser'), true);
$$;

create or replace function app.log_event(p_event uuid, p_kind text, p_what text)
returns void
language plpgsql
as $$
declare
  v_by text := nullif(current_setting('msim.manual', true), '');
begin
  insert into public.event_log (event_id, kind, what, by_organiser, by_name)
  values (p_event, p_kind, p_what, v_by is not null, coalesce(v_by, 'Clock'));
end
$$;

create or replace function app.phase_name(p_code public.phase_code)
returns text
language sql immutable
as $$
  select case p_code
    when 'SETUP' then 'Setup' when 'CHECKIN' then 'Check-in' when 'BRIEFING' then 'Briefing'
    when 'SQUAD_DRAW' then 'Squad draw' when 'BUILD' then 'Round 1: Build' when 'READING' then 'Round 1: Judging'
    when 'IPO' then 'IPO' when 'PRESSURE' then 'Round 2: Pressure' when 'SATURATION' then 'Round 3: Saturation'
    when 'CLOSE' then 'Market close' when 'SETTLEMENT' then 'Settlement' when 'APPEALS' then 'Appeals'
    when 'AWARDS' then 'Awards' else initcap(replace(p_code::text, '_', ' ')) end
$$;

-- ───────────────────────────── The log, from the tables themselves ─────────────────────────────

create or replace function app.log_phase()
returns trigger
language plpgsql
as $$
begin
  if new.ended_at is not null and old.ended_at is null then
    perform app.log_event(new.event_id, 'PHASE', app.phase_name(new.code) || ' ended');
  end if;
  if new.started_at is not null and old.started_at is null then
    perform app.log_event(new.event_id, 'PHASE', app.phase_name(new.code) || ' started');
  end if;
  return null;
end
$$;
create trigger log_phase after update of started_at, ended_at on public.phases for each row execute function app.log_phase();

create or replace function app.log_subround()
returns trigger
language plpgsql
as $$
declare
  v_name text := case when new.k = 5 then 'Round 3' else 'Crisis ' || new.k end;
begin
  if new.revealed_at is not null and old.revealed_at is null then
    perform app.log_event(new.event_id, 'CRISIS', 'Crisis ' || new.k || ' revealed (sub-round ' || new.k || ' started)');
  end if;
  if new.hiring_closed_at is not null and old.hiring_closed_at is null then
    perform app.log_event(new.event_id, 'CRISIS', v_name || ': hiring closed');
  end if;
  if new.due_closed_at is not null and old.due_closed_at is null then
    perform app.log_event(new.event_id, 'CRISIS', v_name || ': work due, escrow settled');
  end if;
  if new.rated_at is not null and old.rated_at is null then
    perform app.log_event(new.event_id, 'CRISIS', v_name || ': ratings closed');
  end if;
  return null;
end
$$;
create trigger log_subround after update of revealed_at, hiring_closed_at, due_closed_at, rated_at on public.subrounds
  for each row execute function app.log_subround();

create or replace function app.log_round()
returns trigger
language plpgsql
as $$
begin
  if new.status = 'OPEN' and old.status = 'SCHEDULED' then
    perform app.log_event(new.event_id, 'TRADING', 'Trading round ' || new.number || ' opened');
  elsif new.status = 'CLEARED' and old.status <> 'CLEARED' then
    perform app.log_event(new.event_id, 'TRADING', 'Trading round ' || new.number || ' closed and cleared');
  end if;
  return null;
end
$$;
create trigger log_round after update of status on public.rounds for each row execute function app.log_round();

create or replace function app.log_pause()
returns trigger
language plpgsql
as $$
begin
  if new.paused and not old.paused then
    perform app.log_event(new.id, 'CONTROL', 'Event paused');
  elsif old.paused and not new.paused then
    perform app.log_event(new.id, 'CONTROL', 'Event resumed');
  end if;
  return null;
end
$$;
create trigger log_pause after update of paused on public.events for each row execute function app.log_pause();

revoke all on function app.mark_manual(), app.log_event(uuid, text, text), app.phase_name(public.phase_code), app.log_phase(), app.log_subround(),
  app.log_round(), app.log_pause() from public, anon, authenticated;

-- The organiser's existing buttons count as the organiser's.
select app.patch_functions(
  '  if (select paused from public.events where id = p_event) then
    return app.fail(''PAUSED'', ''Resume the event before advancing.'');
  end if;
  return app.do_advance(p_event, p_from);',
  '  if (select paused from public.events where id = p_event) then
    return app.fail(''PAUSED'', ''Resume the event before advancing.'');
  end if;
  perform app.mark_manual();
  return app.do_advance(p_event, p_from);');

-- ───────────────────────────── Moving the plan earlier ─────────────────────────────

-- Everything planned at or after p_from that has not happened yet moves earlier by p_delta (> 0). Nothing that has
-- happened moves, and an open round never closes before it opened.
create or replace function app.pull_schedule(p_event uuid, p_from timestamptz, p_delta interval)
returns void
language plpgsql
as $$
begin
  if p_delta <= interval '0' then
    return;
  end if;
  update public.phases set starts_at = starts_at - p_delta where event_id = p_event and starts_at >= p_from and started_at is null;
  update public.phases set ends_at = greatest(ends_at - p_delta, starts_at)
   where event_id = p_event and ends_at >= p_from and ended_at is null;
  update public.rounds set opens_at = opens_at - p_delta where event_id = p_event and opens_at >= p_from and status = 'SCHEDULED';
  update public.rounds set closes_at = greatest(closes_at - p_delta, opens_at + interval '1 second')
   where event_id = p_event and closes_at >= p_from and status in ('SCHEDULED', 'OPEN');
  update public.deadlines set at = at - p_delta where event_id = p_event and at >= p_from;
end
$$;
revoke all on function app.pull_schedule(uuid, timestamptz, interval) from public, anon, authenticated;

-- What was planned at p_at happens now: p_at and everything after it moves earlier. p_label names it for the log.
create or replace function public.start_step_now(p_event uuid, p_at timestamptz, p_label text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_now timestamptz := now() - interval '1 second';
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if v_event.paused then
    return app.fail('PAUSED', 'Resume the event first.');
  end if;
  if p_at is null or p_at <= now() then
    return app.fail('ALREADY', 'That has already happened.');
  end if;
  perform app.mark_manual();
  perform app.pull_schedule(p_event, p_at, p_at - v_now);
  if p_label is not null then
    perform app.log_event(p_event, 'CONTROL', left(p_label, 120) || ' (started now)');
  end if;
  perform app.broadcast(p_event, 'extended', jsonb_build_object('minutes', -round(extract(epoch from p_at - v_now) / 60)));
  -- Run the clock once now, so what was just pulled in happens at once.
  perform public.tick(p_event);
  return app.ok(jsonb_build_object('moved_minutes', round(extract(epoch from p_at - v_now) / 60)));
end
$$;

-- What is planned at p_at and everything after it moves later by p_minutes.
create or replace function public.delay_step(p_event uuid, p_at timestamptz, p_minutes integer, p_label text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  perform app.require_organiser();
  if p_minutes < 1 or p_minutes > 120 then
    return app.fail('BAD_MINUTES', 'Add 1 to 120 minutes.');
  end if;
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if p_at is null or p_at <= now() then
    return app.fail('ALREADY', 'That has already happened.');
  end if;
  perform app.mark_manual();
  perform app.shift_schedule(p_event, p_at, make_interval(mins => p_minutes));
  perform app.log_event(p_event, 'CONTROL', coalesce(left(p_label, 120), 'Next step') || ': +' || p_minutes || ' min');
  perform app.broadcast(p_event, 'extended', jsonb_build_object('minutes', p_minutes));
  return app.ok();
end
$$;

-- End the current phase and start the next one now. If the next phase was planned for later, its plan (and
-- everything after it) is pulled in first, so its crisis, draft and rounds run on time from now.
create or replace function public.start_next_phase_now(p_event uuid, p_from public.phase_code)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_next public.phase_code;
  v_starts timestamptz;
  v_now timestamptz := now() - interval '1 second';
  v_res jsonb;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.current_phase is distinct from p_from then
    return app.fail('STALE', format('The event is already in %s.', app.phase_name(v_event.current_phase)));
  end if;
  if v_event.paused then
    return app.fail('PAUSED', 'Resume the event before you start the next phase.');
  end if;
  if app.gate_blocker(p_event) is not null then
    return app.fail('GATE', app.gate_blocker(p_event));
  end if;
  v_next := app.phase_after(p_event, p_from);
  if v_next is null then
    return app.fail('LAST', 'This is the last phase.');
  end if;
  perform app.mark_manual();
  select starts_at into v_starts from public.phases where event_id = p_event and code = v_next;
  if v_starts > v_now then
    perform app.pull_schedule(p_event, v_starts, v_starts - v_now);
  end if;
  -- Round 2 opens with crisis 1: make sure it is due now, not at a time planned apart from the phase.
  if v_next = 'PRESSURE' then
    select at into v_starts from public.deadlines where event_id = p_event and code = 'REVEAL_1';
    if v_starts > v_now then
      perform app.pull_schedule(p_event, v_starts, v_starts - v_now);
    end if;
  end if;
  v_res := app.do_advance(p_event, p_from);
  if (v_res ->> 'ok')::boolean then
    perform public.tick(p_event);
  end if;
  return v_res;
end
$$;

-- Manual mode on: nothing advances by itself (auto-advance off) and Round 2 holds before each crisis. Off: auto-advance
-- back on, and the clock runs the plan.
create or replace function public.set_manual_starts(p_event uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform app.require_organiser();
  perform 1 from public.events where id = p_event for no key update;
  perform app.mark_manual();
  update public.events set manual_starts = p_on, auto_advance = not p_on where id = p_event;
  perform app.log_event(p_event, 'CONTROL', case when p_on then 'Manual mode on: every round and crisis waits for the organiser'
                                                 else 'Manual mode off: the clock runs the plan' end);
  perform app.broadcast_staff(p_event, 'manual');
  return app.ok();
end
$$;

-- The hold: in manual mode, a Round 2 crisis that is due within a minute and not started is kept two minutes away
-- (with everything after it), until the organiser starts it. The trading round before it stays open meanwhile.
create or replace function app.hold_tick(p_event uuid)
returns text[]
language plpgsql
as $$
declare
  v_event public.events;
  v_at timestamptz;
  v_k int;
begin
  select * into v_event from public.events where id = p_event;
  -- Not while the organiser's own action runs this tick (starting a crisis now must not be held back).
  if not v_event.manual_starts or v_event.current_phase <> 'PRESSURE' or nullif(current_setting('msim.manual', true), '') is not null then
    return '{}';
  end if;
  for v_k in 2..4 loop
    continue when exists (select 1 from public.subrounds s where s.event_id = p_event and s.k = v_k and s.revealed_at is not null);
    select at into v_at from public.deadlines where event_id = p_event and code = ('REVEAL_' || v_k)::public.deadline_code;
    if v_at is not null and v_at < now() + interval '1 minute' then
      perform app.shift_schedule(p_event, v_at, (now() + interval '2 minutes') - v_at);
      return array['holding before crisis ' || v_k];
    end if;
    return '{}';
  end loop;
  return '{}';
end
$$;
revoke all on function app.hold_tick(uuid) from public, anon, authenticated;

select app.patch_functions(
  '  if v_event.format = ''PRIMUS'' then
    v_actions := v_actions || app.primus_tick(p_event);',
  '  if v_event.format = ''PRIMUS'' then
    v_actions := v_actions || app.hold_tick(p_event);
    v_actions := v_actions || app.primus_tick(p_event);');

revoke all on function public.start_step_now(uuid, timestamptz, text), public.delay_step(uuid, timestamptz, integer, text),
  public.start_next_phase_now(uuid, public.phase_code), public.set_manual_starts(uuid, boolean) from public, anon;
grant execute on function public.start_step_now(uuid, timestamptz, text), public.delay_step(uuid, timestamptz, integer, text),
  public.start_next_phase_now(uuid, public.phase_code), public.set_manual_starts(uuid, boolean) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261119000050', 'run_the_event') on conflict (version) do nothing;
commit;

-- ========== 20261120000051_full_control.sql ==========
begin;
-- Full control of every round (Run event page).
--
--   set_hold_steps(event, on)    in manual mode, every step inside a round also waits for the organiser: when the next
--                                step of the current phase (problem pick, PRD due, consultant call, IPO bids, each
--                                crisis's hiring, plans due and ratings, the Round 3 draft, hiring, solutions and
--                                ratings) comes due, the clock holds two minutes before it, with everything after it,
--                                until the organiser presses "Do it now". Off: those steps run on their timers.
--   open_round_now(event, n)     opens trading window n now (the next one), for its planned length.
--
-- The hold moves the plan the way "+ time" does (app.shift_schedule): an open trading window stays open while it holds.

alter table public.events add column if not exists hold_steps boolean not null default false;

-- The phase a deadline belongs to on a PRIMUS night (NULL for the classic game's codes).
create or replace function app.step_phase(p_code public.deadline_code)
returns public.phase_code
language sql immutable
as $$
  select case
    when p_code::text in ('PROBLEM_PICK', 'PITCH') then 'BUILD'::public.phase_code
    when p_code::text = 'CALL_1' then 'READING'::public.phase_code
    when p_code::text = 'IPO_BIDS' then 'IPO'::public.phase_code
    when p_code::text ~ '^(REVEAL|HIRE|DUE|RATE)_[1-4]$' then 'PRESSURE'::public.phase_code
    when p_code::text in ('DRAFT', 'HIRE_5', 'DUE_5', 'RATE_5') then 'SATURATION'::public.phase_code
  end
$$;
revoke all on function app.step_phase(public.deadline_code) from public, anon, authenticated;

-- The hold, now for every step when hold_steps is on (before: only Round 2's crises 2 to 4).
create or replace function app.hold_tick(p_event uuid)
returns text[]
language plpgsql
as $$
declare
  v_event public.events;
  v_at timestamptz;
  v_code text;
  v_k int;
begin
  select * into v_event from public.events where id = p_event;
  -- Not while the organiser's own action runs this tick (a step started now must not be held back).
  if not v_event.manual_starts or v_event.paused or nullif(current_setting('msim.manual', true), '') is not null then
    return '{}';
  end if;
  if v_event.hold_steps then
    -- The current phase's next step that has not happened: a crisis not yet revealed, or a deadline still ahead.
    select d.code::text, d.at into v_code, v_at
      from public.deadlines d
     where d.event_id = p_event
       and app.step_phase(d.code) = v_event.current_phase
       and case when d.code::text like 'REVEAL\_%'
                then not exists (select 1 from public.subrounds s
                                  where s.event_id = p_event and s.k = substr(d.code::text, 8)::int and s.revealed_at is not null)
                else d.at > now() end
     order by d.at
     limit 1;
    if v_code is not null and v_at < now() + interval '1 minute' then
      perform app.shift_schedule(p_event, v_at, (now() + interval '2 minutes') - v_at);
      return array['holding before ' || v_code];
    end if;
    return '{}';
  end if;
  if v_event.current_phase <> 'PRESSURE' then
    return '{}';
  end if;
  for v_k in 2..4 loop
    continue when exists (select 1 from public.subrounds s where s.event_id = p_event and s.k = v_k and s.revealed_at is not null);
    select at into v_at from public.deadlines where event_id = p_event and code = ('REVEAL_' || v_k)::public.deadline_code;
    if v_at is not null and v_at < now() + interval '1 minute' then
      perform app.shift_schedule(p_event, v_at, (now() + interval '2 minutes') - v_at);
      return array['holding before crisis ' || v_k];
    end if;
    return '{}';
  end loop;
  return '{}';
end
$$;
revoke all on function app.hold_tick(uuid) from public, anon, authenticated;

-- Every step waits for the organiser (only in manual mode).
create or replace function public.set_hold_steps(p_event uuid, p_on boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if p_on and not v_event.manual_starts then
    return app.fail('NOT_MANUAL', 'Switch to manual first.');
  end if;
  perform app.mark_manual();
  update public.events set hold_steps = p_on where id = p_event;
  perform app.log_event(p_event, 'CONTROL', case when p_on then 'Every step waits for the organiser'
                                                 else 'Steps inside a round run on their timers' end);
  perform app.broadcast_staff(p_event, 'manual');
  return app.ok();
end
$$;

-- Manual mode off also ends "every step waits".
select app.patch_functions(
  'update public.events set manual_starts = p_on, auto_advance = not p_on where id = p_event;',
  'update public.events set manual_starts = p_on, auto_advance = not p_on, hold_steps = hold_steps and p_on where id = p_event;');

-- Open trading window n now, for its planned length. Only the next window, and only when none is open.
create or replace function public.open_round_now(p_event uuid, p_number integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_round public.rounds;
  v_next integer;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if v_event.paused then
    return app.fail('PAUSED', 'Resume the event first.');
  end if;
  if exists (select 1 from public.rounds where event_id = p_event and status = 'OPEN') then
    return app.fail('ROUND_OPEN', 'A trading window is already open. Close it first.');
  end if;
  select min(number) into v_next from public.rounds where event_id = p_event and status = 'SCHEDULED';
  select * into v_round from public.rounds where event_id = p_event and number = p_number for update;
  if v_round.number is null or v_round.status <> 'SCHEDULED' then
    return app.fail('ALREADY', format('Window %s has already opened.', p_number));
  end if;
  if v_next is distinct from p_number then
    return app.fail('NOT_NEXT', format('Window %s opens first.', v_next));
  end if;
  if v_round.phase is distinct from v_event.current_phase then
    return app.fail('WRONG_PHASE', format('Window %s belongs to %s.', p_number, app.phase_name(v_round.phase)));
  end if;
  perform app.mark_manual();
  update public.rounds
     set closes_at = now() + (closes_at - opens_at), opens_at = now() - interval '1 second'
   where event_id = p_event and number = p_number;
  perform app.log_event(p_event, 'CONTROL', format('Trading window %s opened now', p_number));
  perform public.tick(p_event);
  return app.ok();
end
$$;

revoke all on function public.set_hold_steps(uuid, boolean), public.open_round_now(uuid, integer) from public, anon;
grant execute on function public.set_hold_steps(uuid, boolean), public.open_round_now(uuid, integer) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261120000051', 'full_control') on conflict (version) do nothing;
commit;

-- ========== 20261121000052_reset_rehearsal.sql ==========
begin;
-- Reset a rehearsal (the demo) from the Run event page: the event goes back to a fresh Setup with the same teams,
-- staff, logins and cards, its plan starting 5 minutes from now; manual mode stays as it was.
--
--   app.seed_payloads            the payload each rehearsal was seeded with (saved by seed_event)
--   public.reset_rehearsal(ev)   organisers only, rehearsals only: purge the event and seed it again from its payload
--
-- A live (non-rehearsal) event is never reset.

create table if not exists app.seed_payloads (
  slug text primary key,
  payload jsonb not null,
  saved_at timestamptz not null default now()
);
revoke all on app.seed_payloads from public, anon, authenticated;

-- seed_event keeps the payload of every rehearsal it seeds.
select app.patch_functions(
  '  perform set_config(''app.actor'', ''seed'', true);

  select count(*) filter (where x ->> ''track'' = ''PRODUCT''),',
  '  perform set_config(''app.actor'', ''seed'', true);
  if v_rehearsal then
    insert into app.seed_payloads (slug, payload) values (v_e ->> ''slug'', p)
    on conflict (slug) do update set payload = excluded.payload, saved_at = now();
  end if;

  select count(*) filter (where x ->> ''track'' = ''PRODUCT''),');

-- Every time in a payload moved by p_delta (the event's start, phases, trading windows, deadlines).
create or replace function app.shift_payload(p jsonb, p_delta interval)
returns jsonb
language sql immutable
as $$
  select p
    || jsonb_build_object('event', (p -> 'event') || jsonb_build_object('starts_at', (p -> 'event' ->> 'starts_at')::timestamptz + p_delta))
    || jsonb_build_object('schedule', jsonb_build_object(
         'phases', coalesce((select jsonb_agg(x || jsonb_build_object('starts_at', (x ->> 'starts_at')::timestamptz + p_delta,
                                                                         'ends_at', (x ->> 'ends_at')::timestamptz + p_delta) order by o)
                               from jsonb_array_elements(p -> 'schedule' -> 'phases') with ordinality t(x, o)), '[]'),
         'rounds', coalesce((select jsonb_agg(x || jsonb_build_object('opens_at', (x ->> 'opens_at')::timestamptz + p_delta,
                                                                         'closes_at', (x ->> 'closes_at')::timestamptz + p_delta) order by o)
                               from jsonb_array_elements(p -> 'schedule' -> 'rounds') with ordinality t(x, o)), '[]'),
         'deadlines', coalesce((select jsonb_agg(x || jsonb_build_object('at', (x ->> 'at')::timestamptz + p_delta) order by o)
                                  from jsonb_array_elements(p -> 'schedule' -> 'deadlines') with ordinality t(x, o)), '[]')))
$$;
revoke all on function app.shift_payload(jsonb, interval) from public, anon, authenticated;

create or replace function public.reset_rehearsal(p_event uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_payload jsonb;
  v_new uuid;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if not v_event.is_rehearsal then
    return app.fail('LIVE', 'Only a rehearsal can be reset. This is the live event.');
  end if;
  select payload into v_payload from app.seed_payloads where slug = v_event.slug;
  if v_payload is null then
    return app.fail('NO_PAYLOAD', 'This rehearsal was created before resets existed. Create it again once with its SQL file.');
  end if;
  -- The plan starts again 5 minutes from now.
  v_payload := app.shift_payload(v_payload, (now() + interval '5 minutes') - (v_payload -> 'event' ->> 'starts_at')::timestamptz);
  perform public.purge_event(v_event.slug);
  v_new := public.seed_event(v_payload);
  update public.events set manual_starts = v_event.manual_starts, hold_steps = v_event.hold_steps,
                           auto_advance = not v_event.manual_starts
   where id = v_new;
  perform app.log_event(v_new, 'CONTROL', 'Demo reset: back to Setup');
  return app.ok(jsonb_build_object('event_id', v_new));
end
$$;
revoke all on function public.reset_rehearsal(uuid) from public, anon;
grant execute on function public.reset_rehearsal(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name) values ('20261121000052', 'reset_rehearsal') on conflict (version) do nothing;
commit;

-- ========== 20261122000053_judge_context.sql ==========
begin;
-- What the AI judge is given for a PRIMUS submission, completed.
--
-- The judge prompts (prompts/CRISIS.md, ADVICE.md, SOLUTION.md) tell the judge it receives the company's PRD, the
-- crisis card or the Round 3 statement, and the hired firm's advice. The database already supplied them
-- (app.primus_judge_context); the worker now sends them (apps/web/lib/judge/request.ts). This migration adds what
-- was still missing for a fair, anonymous judgement:
--   • whether the company hired a firm at all (the judge is told "hired no firm" or "the firm sent nothing");
--   • the hired firm's team and member names, so they are replaced by the ticker like the squad's own names (a firm
--     from another squad writes the advice memo and co-writes the solution);
--   • for a PRD in an event played in sectors, the sector brief the squad was dealt (prompts/PITCH.md).

create or replace function app.primus_judge_context(p_company uuid, p_type public.submission_type)
returns jsonb
language plpgsql stable
as $$
declare
  v_k int := app.subround_of(p_type);
  v_firm uuid;
  v_out jsonb;
begin
  select g.firm_team_id into v_firm from public.engagements g where g.company_id = p_company and g.k = v_k;
  v_out := jsonb_build_object(
    'pitch_text', (app.current_submission(p_company, 'PITCH')).body_text,
    'firm_hired', v_firm is not null,
    'firm_names', coalesce((
      select jsonb_agg(distinct x.name) from (
        select t.name from public.teams t where t.id = v_firm
        union all select m.full_name from public.members m where m.team_id = v_firm) x
       where x.name is not null and btrim(x.name) <> ''), '[]'::jsonb),
    'firm_member_names', coalesce((
      select jsonb_agg(distinct m.full_name) from public.members m
       where m.team_id = v_firm and btrim(m.full_name) <> ''), '[]'::jsonb));
  if v_k between 1 and 4 then
    v_out := v_out || jsonb_build_object('crisis_card', app.subround_card(p_company, v_k));
  else
    v_out := v_out || jsonb_build_object('statement', app.company_statement(p_company));
  end if;
  if app.submission_kind(p_type) in ('CRISIS', 'SOLUTION') then
    v_out := v_out || jsonb_build_object('advice_text', (app.current_submission(p_company, app.advice_type(v_k))).body_text);
  end if;
  return v_out;
end
$$;

-- The PRD of an event played in sectors is read with its sector brief.
select app.patch_functions(
  '  elsif app.subround_of(v_run.type) is not null then
    v_out := v_out || app.primus_judge_context(v_company.id, v_run.type);',
  '  elsif v_run.type = ''PITCH'' then
    v_out := v_out || jsonb_build_object(''problem_card'', (
      select jsonb_build_object(''sector'', pc.sector, ''title'', pc.title, ''body'', pc.body)
        from public.problem_cards pc
       where pc.id = v_squad.chosen_card_id and btrim(coalesce(pc.sector, '''')) <> ''''));
  elsif app.subround_of(v_run.type) is not null then
    v_out := v_out || app.primus_judge_context(v_company.id, v_run.type);');
insert into supabase_migrations.schema_migrations (version, name) values ('20261122000053', 'judge_context') on conflict (version) do nothing;
commit;

-- ========== 20261122000054_auto_submit.sql ==========
begin;
-- Nobody loses their work for forgetting to press Submit.
--
-- Until now only a submitted version was judged: a team that saved its answer but never pressed Submit scored 0.
-- When a deadline passes, the heartbeat now submits the last saved draft of every company that submitted nothing for
-- that type, if the draft would have been accepted (not empty, within the word limit, and for the PRD a valid name
-- and a free ticker). A team that did submit keeps the version it chose. The submission is marked auto_submitted and
-- timed at the deadline, so the team sees what happened and the judge treats it like any other.

alter table public.submissions add column if not exists auto_submitted boolean not null default false;

create or replace function app.auto_submit_due_drafts(p_event uuid)
returns int
language plpgsql
as $$
declare
  d record;
  v_words int;
  v_name text;
  v_ticker text;
  v_n int := 0;
begin
  for d in
    select dr.*, app.deadline(p_event, app.submission_deadline(dr.type)) as due
      from public.submission_drafts dr
     where dr.event_id = p_event and dr.version > 0
       and app.scoring_closed(p_event, dr.type)
       and not exists (select 1 from public.submissions s where s.company_id = dr.company_id and s.type = dr.type)
     for no key update of dr skip locked
  loop
    v_words := app.submission_words(d.type, d.content);
    continue when v_words = 0 or v_words > app.word_limit(d.type);
    if d.type = 'PITCH' then
      v_name := app.content_field(d.content, 'company_name');
      v_ticker := upper(app.content_field(d.content, 'ticker'));
      continue when length(v_name) < 1 or length(v_name) > 60 or v_ticker !~ '^[A-Z]{3,4}$'
                 or exists (select 1 from public.companies where event_id = p_event and ticker = v_ticker and id <> d.company_id);
      update public.companies set name = v_name, ticker = v_ticker where id = d.company_id;
    end if;
    insert into public.submissions (event_id, squad_id, company_id, type, content, body_text, word_count, submitted_at,
                                    submitted_by_team, auto_submitted)
    values (p_event, d.squad_id, d.company_id, d.type, d.content, app.submission_text(d.type, d.content), v_words,
            coalesce(least(d.due, now()), now()), d.updated_by_team, true);
    v_n := v_n + 1;
  end loop;
  return v_n;
end
$$;
revoke all on function app.auto_submit_due_drafts(uuid) from public, anon, authenticated;

-- The heartbeat runs it on every tick (cheap: only drafts whose type's deadline has passed and with no submission).
select app.patch_functions(
  '  if v_event.format = ''PRIMUS'' then
    v_actions := v_actions || app.hold_tick(p_event);',
  '  v_res := jsonb_build_object(''n'', app.auto_submit_due_drafts(p_event));
  if (v_res ->> ''n'')::int > 0 then
    v_actions := v_actions || (''auto-submitted '' || (v_res ->> ''n''));
  end if;
  if v_event.format = ''PRIMUS'' then
    v_actions := v_actions || app.hold_tick(p_event);');
insert into supabase_migrations.schema_migrations (version, name) values ('20261122000054', 'auto_submit') on conflict (version) do nothing;
commit;

-- ========== 20261122000055_schema_version.sql ==========
begin;
-- Which migration the database is at, so the app can tell a database that is behind it (a migration not yet run in
-- production) before the night starts: /api/health reports it and the control panel warns. Clients cannot call it
-- (anon and authenticated run only the game functions); the app reads it with the server-only service role.
--
-- Every new migration must end by redefining this function with its own version (apps/web/lib/schema.test.ts checks
-- that the newest migration does, and that the app expects that version).

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261122000055'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261122000055', 'schema_version') on conflict (version) do nothing;
commit;

-- ========== 20261122000056_rls_initplan.sql ==========
begin;
-- Row level security that scales to 600 screens refreshing at once.
--
-- The policies call app.my_team_id(), app.is_staff(), auth.uid() and the like directly, and Postgres evaluated them
-- once for every row it looked at (each a lookup of the caller's account): reading 5 offers out of 271 took 10 ms. The
-- app-server load test (scripts/app-load-test.ts --burst) showed the database time per page dominated by this.
--
-- Wrapped as (select app.my_team_id()), a call is an init plan: evaluated once per query. These functions take no
-- arguments and are STABLE (one value for the whole query), so what each policy allows is unchanged; only the speed.
-- Calls that take a row's columns (app.phase_reached(event_id, …)) are left as they are. Already wrapped calls are
-- skipped.

do $$
declare
  p record;
  -- A zero-argument call of an app. or auth. function not already the subject of a SELECT. app.my_dealt_cards()
  -- returns an array used as "= ANY (…)", where a subquery would change the meaning: it stays as it is (it guards
  -- only the problem deck, a handful of rows).
  re constant text := '(?<!SELECT )\m((app|auth)\.(?!my_dealt_cards)[a-z_]+)\(\)';
  v_using text;
  v_check text;
  v_n int := 0;
begin
  for p in
    select schemaname, tablename, policyname, qual, with_check
      from pg_policies
     where schemaname = 'public'
       and (coalesce(qual, '') ~ re or coalesce(with_check, '') ~ re)
  loop
    v_using := regexp_replace(p.qual, re, '(select \1())', 'g');
    v_check := regexp_replace(p.with_check, re, '(select \1())', 'g');
    execute format('alter policy %I on %I.%I', p.policyname, p.schemaname, p.tablename)
         || case when v_using is null then '' else format(' using (%s)', v_using) end
         || case when v_check is null then '' else format(' with check (%s)', v_check) end;
    v_n := v_n + 1;
  end loop;
  raise notice 'rls_initplan: % policies rewritten', v_n;
end
$$;

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261122000056'::text $$;
insert into supabase_migrations.schema_migrations (version, name) values ('20261122000056', 'rls_initplan') on conflict (version) do nothing;
commit;

-- ========== 20261123000057_team_fixes.sql ==========
begin;
-- Team fixes (from Kartik's review, PRs #15, #17, #20): rebuilt as a new migration, since migrations already run in
-- production are never edited.
--   1. Hire chat: 30 messages a minute per team (was 20).
--   2. A company may have at most 3 open offers to firms at once in a sub-round.
--   3. Prompt injection: a squad's first submission with a line aimed at the judge loses 5 points (was 0); the second
--      and later still lose 10. The engine's injectionPenalty (packages/engine/src/judge.ts) matches.

-- 1 ─────────────────────────────── Hire chat rate ───────────────────────────────
select app.patch_functions(
  'if not app.rate_limit(v_team.id, ''chat'', 20, interval ''1 minute'') then
    return app.fail(''RATE_LIMITED'', ''Too many messages in a minute.'');
  end if;
  insert into public.hire_messages',
  'if not app.rate_limit(v_team.id, ''chat'', 30, interval ''1 minute'') then
    return app.fail(''RATE_LIMITED'', ''Too many messages in a minute (the limit is 30).'');
  end if;
  insert into public.hire_messages');

-- 2 ─────────────────────────────── At most 3 open offers ───────────────────────────────
select app.patch_functions(
  '    return app.fail(''OFFER_OPEN'', ''You already have an open offer with that firm.'');
  end if;',
  '    return app.fail(''OFFER_OPEN'', ''You already have an open offer with that firm.'');
  end if;
  if (select count(*) from public.offers where company_id = v_company.id and k = v_k and status = ''OPEN'') >= 3 then
    return app.fail(''TOO_MANY_OFFERS'', ''You can have at most 3 open offers at once. Withdraw one or wait for an answer.'');
  end if;');

-- 3 ─────────────────────────────── First injection costs 5 ───────────────────────────────
create or replace function app.injection_penalty(p_type public.submission_type, p_pitch boolean, p_plan boolean, p_flash boolean)
returns integer
language sql immutable parallel safe
as $$
  select case
    when p_type not in ('PITCH', 'PLAN', 'FLASH') then 0 -- PRIMUS types: app.company_injection_penalty
    when not coalesce(case p_type when 'PITCH' then p_pitch when 'PLAN' then p_plan else p_flash end, false) then 0
    when (coalesce(p_pitch, false)::int
          + (p_type in ('PLAN', 'FLASH') and coalesce(p_plan, false))::int
          + (p_type = 'FLASH' and coalesce(p_flash, false))::int) >= 2 then 10
    else 5
  end
$$;

select app.patch_functions(
  '  return case when v_count >= 2 then 10 else 0 end;',
  '  return case when v_count >= 2 then 10 when v_count = 1 then 5 else 0 end;');

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261123000057'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261123000057', 'team_fixes') on conflict (version) do nothing;
commit;

-- ========== 20261124000058_practice_market.sql ==========
begin;
-- The Round 1 practice market (PRIMUS): while Product teams write their PRDs (phase BUILD), Finance teams trade a
-- scripted market named after the 50 Product teams, with $100,000 of practice money each. Prices tick every 5 seconds
-- along paths with candlestick patterns planted in them (generated in packages/engine/src/candles.ts and stored here
-- by the server, with the service role, when Round 1 starts). A tick is readable only once its time has come. When
-- Round 1 ends (entering READING), each fund's practice profit, capped at $50,000 and never a loss, is paid into its
-- real cash as a PRACTICE_EDGE ledger entry: an edge, not capital received (the return is measured on capital).
--
-- And, for the real market: each trading round's high and low. While a round is open, every order changes the
-- company's indicative price (the clearing rule applied to the orders so far); round_ranges keeps the round's open,
-- high, low and latest indicative price, so the trading screen can show it moving and the candles get real wicks.

alter type public.ledger_kind add value if not exists 'PRACTICE_EDGE';

-- ───────────────────────────── Practice market ─────────────────────────────

create table public.practice_markets (
  event_id uuid primary key references public.events (id) on delete cascade,
  starts_at timestamptz not null,
  tick_seconds int not null default 5 check (tick_seconds between 1 and 60),
  steps int not null check (steps > 0),
  settled_at timestamptz,
  created_at timestamptz not null default now()
);

-- One row per ticker (a Product team) and tick.
create table public.practice_ticks (
  event_id uuid not null references public.events (id) on delete cascade,
  ticker_team_id uuid not null references public.teams (id) on delete cascade,
  step int not null check (step >= 0),
  at timestamptz not null,
  price_cents int not null check (price_cents > 0),
  primary key (ticker_team_id, step)
);
create index practice_ticks_event_at_idx on public.practice_ticks (event_id, at);
-- Every fund's terminal reads the newest tick of all the tickers every 5 seconds, by step.
create index practice_ticks_event_step_idx on public.practice_ticks (event_id, step);

create table public.practice_accounts (
  team_id uuid primary key references public.teams (id) on delete cascade,
  event_id uuid not null references public.events (id) on delete cascade,
  cash_cents bigint not null,
  trades int not null default 0,
  equity_cents bigint,
  -- 1..app.practice_winners() for the prize winners, null for everyone else.
  rank int,
  edge_cents bigint,
  updated_at timestamptz not null default now()
);
create index practice_accounts_event_idx on public.practice_accounts (event_id);

create table public.practice_positions (
  team_id uuid not null references public.teams (id) on delete cascade,
  ticker_team_id uuid not null references public.teams (id) on delete cascade,
  event_id uuid not null references public.events (id) on delete cascade,
  qty int not null default 0 check (qty between -2000 and 4000),
  primary key (team_id, ticker_team_id)
);

create table public.practice_trades (
  id bigserial primary key,
  event_id uuid not null references public.events (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  ticker_team_id uuid not null references public.teams (id) on delete cascade,
  type public.order_type not null,
  qty int not null check (qty > 0),
  price_cents int not null,
  created_at timestamptz not null default now()
);
create index practice_trades_team_idx on public.practice_trades (team_id, created_at desc);

alter table public.practice_markets enable row level security;
alter table public.practice_ticks enable row level security;
alter table public.practice_accounts enable row level security;
alter table public.practice_positions enable row level security;
alter table public.practice_trades enable row level security;

grant select on public.practice_markets, public.practice_ticks, public.practice_accounts, public.practice_positions,
  public.practice_trades to authenticated;

create policy practice_markets_read on public.practice_markets for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));
-- Never a tick from the future: the path is scripted, so it must not be readable before its time.
create policy practice_ticks_read on public.practice_ticks for select to authenticated
  using (at <= now() and ((select app.sees_all_events()) or event_id = (select app.my_event_id())));
-- Every fund's practice result is public within the event (the leaderboard); positions and trades are its own.
create policy practice_accounts_read on public.practice_accounts for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));
create policy practice_positions_read on public.practice_positions for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));
create policy practice_trades_read on public.practice_trades for select to authenticated
  using ((select app.is_staff()) or team_id = (select app.my_team_id()));

-- The latest price of a ticker at a time (the last tick at or before it).
create or replace function app.practice_price(p_ticker uuid, p_at timestamptz default now())
returns int
language sql stable
as $$
  select t.price_cents from public.practice_ticks t
   where t.ticker_team_id = p_ticker and t.at <= p_at order by t.step desc limit 1
$$;
revoke all on function app.practice_price(uuid, timestamptz) from public, anon, authenticated;

-- Stores the scripted paths (server only, with the service role). Rows: [{"ticker": "<team id>", "prices": [..]}],
-- every path the same length; tick k is at p_starts_at + k × tick seconds. Once per event: a second call is a no-op.
create or replace function public.practice_prepare(p_event uuid, p_starts_at timestamptz, p_tick_seconds int, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_steps int;
  v_event public.events;
begin
  select * into v_event from public.events where id = p_event for no key update;
  if v_event.id is null then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  if exists (select 1 from public.practice_markets where event_id = p_event) then
    return app.ok(jsonb_build_object('already', true));
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    return app.fail('BAD_CONTENT', 'No practice prices.');
  end if;
  v_steps := jsonb_array_length(p_rows -> 0 -> 'prices');
  if exists (select 1 from jsonb_array_elements(p_rows) r
              where jsonb_array_length(r -> 'prices') <> v_steps
                 or not exists (select 1 from public.teams t where t.id = (r ->> 'ticker')::uuid and t.event_id = p_event and t.track = 'PRODUCT')) then
    return app.fail('BAD_CONTENT', 'Every path must be the same length and name a Product team of this event.');
  end if;
  insert into public.practice_markets (event_id, starts_at, tick_seconds, steps) values (p_event, p_starts_at, p_tick_seconds, v_steps);
  insert into public.practice_ticks (event_id, ticker_team_id, step, at, price_cents)
  select p_event, (r ->> 'ticker')::uuid, p.ord - 1, p_starts_at + make_interval(secs => (p.ord - 1) * p_tick_seconds), p.price::int
    from jsonb_array_elements(p_rows) r
   cross join lateral jsonb_array_elements_text(r -> 'prices') with ordinality as p(price, ord);
  return app.ok(jsonb_build_object('steps', v_steps, 'tickers', jsonb_array_length(p_rows)));
end
$$;
revoke all on function public.practice_prepare(uuid, timestamptz, int, jsonb) from public, anon, authenticated;
grant execute on function public.practice_prepare(uuid, timestamptz, int, jsonb) to service_role;

-- The prize the top practice funds win, and how many win it. Kept in the database so the SQL and the engine agree.
create or replace function app.practice_prize() returns bigint language sql immutable as $$ select 5000000::bigint $$;
create or replace function app.practice_winners() returns integer language sql immutable as $$ select 3 $$;
revoke all on function app.practice_prize() from public, anon, authenticated;
revoke all on function app.practice_winners() from public, anon, authenticated;

-- A fund's practice equity at a time: cash plus every position at its latest price.
create or replace function app.practice_equity(p_team uuid, p_at timestamptz default now())
returns bigint
language sql stable
as $$
  select a.cash_cents + coalesce((select sum(p.qty::bigint * coalesce(app.practice_price(p.ticker_team_id, p_at), 0))
                                    from public.practice_positions p where p.team_id = a.team_id and p.qty <> 0), 0)
    from public.practice_accounts a where a.team_id = p_team
$$;
revoke all on function app.practice_equity(uuid, timestamptz) from public, anon, authenticated;

-- A practice trade at the current price, filled at once. BUY and SELL work the long side, SHORT and COVER the short
-- side (a company is held long or short, not both). Limits: 4,000 shares long and 2,000 short per company, and the
-- cash left must cover 150% of every short at the current price.
create or replace function public.practice_trade(p_ticker uuid, p_type public.order_type, p_qty integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_event public.events;
  v_market public.practice_markets;
  v_acct public.practice_accounts;
  v_pos int;
  v_new int;
  v_price int;
  v_cash bigint;
  v_shorts bigint;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can trade' using errcode = '42501';
  end if;
  if not app.rate_limit(app.my_team_id(), 'practice', 30, interval '10 seconds') then
    return app.fail('RATE_LIMITED', 'Too many trades at once. Wait a few seconds.');
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'FINANCE' then
    return app.fail('NOT_FINANCE', 'Only Finance teams trade in the practice market.');
  end if;
  select * into v_event from public.events where id = v_team.event_id;
  select * into v_market from public.practice_markets where event_id = v_team.event_id;
  if v_market.event_id is null or v_event.current_phase <> 'BUILD' or v_market.settled_at is not null or v_event.paused then
    return app.fail('PRACTICE_CLOSED', 'The practice market is open during Round 1 only.');
  end if;
  if p_qty is null or p_qty < 1 or p_qty > 4000 then
    return app.fail('BAD_QTY', 'Trade between 1 and 4,000 shares.');
  end if;
  v_price := app.practice_price(p_ticker);
  if v_price is null or not exists (select 1 from public.teams t where t.id = p_ticker and t.event_id = v_team.event_id and t.track = 'PRODUCT') then
    return app.fail('NO_PRICE', 'That company has no price yet.');
  end if;

  insert into public.practice_accounts (team_id, event_id, cash_cents)
  values (v_team.id, v_team.event_id, 10000000) on conflict (team_id) do nothing;
  select * into v_acct from public.practice_accounts where team_id = v_team.id for update;
  select coalesce((select qty from public.practice_positions where team_id = v_team.id and ticker_team_id = p_ticker), 0) into v_pos;

  case p_type
    when 'BUY' then
      if v_pos < 0 then return app.fail('COVER_FIRST', 'You are short this company: COVER first.'); end if;
      v_new := v_pos + p_qty;
      if v_new > 4000 then return app.fail('LIMIT', 'At most 4,000 shares of one company.'); end if;
      v_cash := v_acct.cash_cents - p_qty::bigint * v_price;
    when 'SELL' then
      if p_qty > v_pos then return app.fail('NOT_HELD', 'You can sell only shares you hold (' || greatest(v_pos, 0) || ').'); end if;
      v_new := v_pos - p_qty;
      v_cash := v_acct.cash_cents + p_qty::bigint * v_price;
    when 'SHORT' then
      if v_pos > 0 then return app.fail('SELL_FIRST', 'You hold this company: SELL first.'); end if;
      v_new := v_pos - p_qty;
      if v_new < -2000 then return app.fail('LIMIT', 'At most 2,000 shares short of one company.'); end if;
      v_cash := v_acct.cash_cents + p_qty::bigint * v_price;
    when 'COVER' then
      if p_qty > -v_pos then return app.fail('NOT_SHORT', 'You can cover only shares you are short (' || greatest(-v_pos, 0) || ').'); end if;
      v_new := v_pos + p_qty;
      v_cash := v_acct.cash_cents - p_qty::bigint * v_price;
  end case;

  -- The cash left must cover 150% of every short (this one included) at the current prices.
  select coalesce(sum(-q.qty::bigint * coalesce(app.practice_price(q.ticker_team_id), 0)), 0) into v_shorts
    from (select ticker_team_id, qty from public.practice_positions where team_id = v_team.id and ticker_team_id <> p_ticker
          union all select p_ticker, v_new) q
   where q.qty < 0;
  if v_cash < 0 or v_cash < (v_shorts * 3) / 2 then
    return app.fail('NO_CASH', 'Not enough practice cash for that (shorts need 150% cover).');
  end if;

  insert into public.practice_positions (team_id, ticker_team_id, event_id, qty) values (v_team.id, p_ticker, v_team.event_id, v_new)
  on conflict (team_id, ticker_team_id) do update set qty = excluded.qty;
  update public.practice_accounts set cash_cents = v_cash, trades = trades + 1, updated_at = now() where team_id = v_team.id;
  insert into public.practice_trades (event_id, team_id, ticker_team_id, type, qty, price_cents)
  values (v_team.event_id, v_team.id, p_ticker, p_type, p_qty, v_price);
  return app.ok(jsonb_build_object('price', v_price, 'position', v_new, 'cash', v_cash,
                                   'equity', app.practice_equity(v_team.id)));
end
$$;
revoke all on function public.practice_trade(uuid, public.order_type, integer) from public, anon;
grant execute on function public.practice_trade(uuid, public.order_type, integer) to authenticated;

-- Closes the practice market (on entering READING): every fund's equity at the last price, then the funds that
-- traded at least once are ranked by it (ties to the lower team code) and the top 3 are each paid a $50,000 prize
-- into their real cash by the exchange. The practice money itself stays in the practice market. Once.
create or replace function app.settle_practice(p_event uuid)
returns void
language plpgsql
as $$
declare
  v_txn uuid := gen_random_uuid();
  v_total bigint;
  v_market public.practice_markets;
begin
  select * into v_market from public.practice_markets where event_id = p_event for update;
  if v_market.event_id is null or v_market.settled_at is not null then
    return;
  end if;
  update public.practice_accounts a set equity_cents = app.practice_equity(a.team_id), edge_cents = 0, rank = null, updated_at = now()
   where a.event_id = p_event;
  -- Only the funds that traded are ranked; the prize is the same for each winner.
  update public.practice_accounts a set rank = r.n, edge_cents = app.practice_prize()
    from (select a2.team_id, row_number() over (order by a2.equity_cents desc, t.code collate "C") as n
            from public.practice_accounts a2 join public.teams t on t.id = a2.team_id
           where a2.event_id = p_event and a2.trades > 0) r
   where a.team_id = r.team_id and r.n <= app.practice_winners();
  insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
  select p_event, v_txn, 'PRACTICE_EDGE', a.team_id, a.edge_cents, 'Round 1 practice market: prize for finishing #' || a.rank
    from public.practice_accounts a where a.event_id = p_event and a.edge_cents > 0;
  select coalesce(sum(edge_cents), 0) into v_total from public.practice_accounts where event_id = p_event and edge_cents > 0;
  if v_total > 0 then
    insert into public.ledger_entries (event_id, txn_id, kind, team_id, cash_delta_cents, memo)
    values (p_event, v_txn, 'PRACTICE_EDGE', null, -v_total, 'Paid by the exchange');
    update public.teams t set cash_cents = t.cash_cents + a.edge_cents
      from public.practice_accounts a where a.team_id = t.id and a.event_id = p_event and a.edge_cents > 0;
    update public.events set exchange_cash_cents = exchange_cash_cents - v_total where id = p_event;
    insert into public.public_ledger (event_id, txn_id, kind, label, cash_cents)
    values (p_event, v_txn, 'PRACTICE_EDGE', 'Round 1 practice market: prizes for the top funds', v_total);
  end if;
  update public.practice_markets set settled_at = now() where event_id = p_event;
  insert into public.bulletins (event_id, kind, title, body, published_at)
  select p_event, 'GENERAL', 'The practice market has closed',
         case when w.names is null
           then 'The practice market is closed. No fund traded, so no prize was won.'
           else 'The practice market is closed. The top ' || app.practice_winners() || ' funds each win $50,000 in real cash for the IPO: ' || w.names || '.'
         end, now()
    from (select string_agg(t.code || ' (#' || a.rank || ')', ', ' order by a.rank) as names
            from public.practice_accounts a join public.teams t on t.id = a.team_id
           where a.event_id = p_event and a.rank is not null) w;
end
$$;
revoke all on function app.settle_practice(uuid) from public, anon, authenticated;

select app.patch_functions(
  '    when ''READING'' then perform app.default_tickers(p_event);',
  '    when ''READING'' then perform app.default_tickers(p_event); perform app.settle_practice(p_event);');

-- ───────────────────────────── Real market: each round's high and low ─────────────────────────────

create table public.round_ranges (
  round_id uuid not null references public.rounds (id) on delete cascade,
  company_id uuid not null references public.companies (id) on delete cascade,
  event_id uuid not null references public.events (id) on delete cascade,
  open_cents int not null,
  high_cents int not null,
  low_cents int not null,
  last_cents int not null,
  updated_at timestamptz not null default now(),
  primary key (round_id, company_id)
);
create index round_ranges_event_idx on public.round_ranges (event_id);
alter table public.round_ranges enable row level security;
grant select on public.round_ranges to authenticated;
create policy round_ranges_read on public.round_ranges for select to authenticated
  using ((select app.sees_all_events()) or event_id = (select app.my_event_id()));

-- After every order change in an open round: the company's indicative price (the clearing rule on the pending
-- orders) and the round's high and low so far. The clearing itself (which fills the orders) is skipped.
create or replace function app.track_round_range()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_round uuid := coalesce(new.round_id, old.round_id);
  v_company uuid := coalesce(new.company_id, old.company_id);
  v_event uuid := coalesce(new.event_id, old.event_id);
  v_open int;
  v_price int;
begin
  if coalesce(current_setting('app.price_writer', true), '') = 'CLEARING' then
    return null;
  end if;
  if not exists (select 1 from public.rounds r where r.id = v_round and r.status = 'OPEN') then
    return null;
  end if;
  select c.market_price into v_open from public.companies c where c.id = v_company;
  if v_open is null then
    return null;
  end if;
  insert into public.round_ranges (round_id, company_id, event_id, open_cents, high_cents, low_cents, last_cents)
  values (v_round, v_company, v_event, v_open, v_open, v_open, v_open) on conflict do nothing;
  perform 1 from public.round_ranges where round_id = v_round and company_id = v_company for update;
  -- After the lock, so an order committed while waiting is counted.
  select app.clearing_price(v_open, coalesce(sum(case when o.type in ('BUY', 'COVER') then o.qty else -o.qty end), 0))
    into v_price
    from public.orders o where o.round_id = v_round and o.company_id = v_company and o.status = 'PENDING';
  update public.round_ranges
     set last_cents = v_price, high_cents = greatest(high_cents, v_price), low_cents = least(low_cents, v_price), updated_at = now()
   where round_id = v_round and company_id = v_company;
  return null;
end
$$;
revoke all on function app.track_round_range() from public, anon, authenticated;

create trigger orders_track_range
  after insert or update of qty, status or delete on public.orders
  for each row execute function app.track_round_range();

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261124000058'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261124000058', 'practice_market') on conflict (version) do nothing;
commit;

-- ========== 20261125000059_phase_end.sql ==========
begin;
-- The organiser sets the current phase's end to an exact time, earlier or later, and everything after it moves with
-- it. `extend_event` could only ever push the night later, in whole minutes; on the night an organiser also needs to
-- pull a phase in, because the briefing finished early or the schedule has drifted. The projector and every team
-- screen count down to the phase's end, so they follow this with no further work.
--
-- Nothing already past moves: a phase that has started keeps its start, an opened round keeps its opening time, and a
-- cleared round never moves. Bringing the schedule forward is refused if it would put a round's close or a deadline
-- in the past, so a submission window cannot be closed retroactively by a mistyped time.

-- A phase that has ended keeps both its times. Without this, a phase that was ended without ever being started —
-- SETUP, when the organiser advances past it before its nominal start — had its start moved while its end stayed,
-- which breaks the row's own check that the end is not before the start. `extend_event` then failed outright.
-- Found by the new test below; only the one `ended_at is null` is added.
create or replace function app.shift_schedule(p_event uuid, p_from timestamptz, p_delta interval, p_late boolean default false)
returns void
language plpgsql
as $$
begin
  if p_delta <= interval '0' then
    return;
  end if;
  -- Only what has not happened yet moves: a phase that has started keeps its start, a round that has
  -- opened keeps its opening time, and a cleared round never moves.
  update public.phases set ends_at = ends_at + p_delta where event_id = p_event and ends_at >= p_from and ended_at is null;
  update public.phases set starts_at = starts_at + p_delta where event_id = p_event and starts_at >= p_from and started_at is null and ended_at is null;
  update public.rounds set closes_at = closes_at + p_delta where event_id = p_event and closes_at >= p_from and status in ('SCHEDULED', 'OPEN');
  update public.rounds set opens_at = opens_at + p_delta where event_id = p_event and opens_at >= p_from and status = 'SCHEDULED';
  update public.deadlines set at = at + p_delta
   where event_id = p_event and at >= p_from
     and (not p_late or at > now() or not app.window_opened(p_event, code));
end
$$;

create or replace function public.set_phase_end(p_event uuid, p_ends_at timestamptz)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event public.events;
  v_ends_at timestamptz;
  v_from timestamptz;
  v_delta interval;
begin
  perform app.require_organiser();
  select * into v_event from public.events where id = p_event for no key update;
  if not found then
    return app.fail('NO_EVENT', 'No such event.');
  end if;
  select p.ends_at into v_ends_at
    from public.phases p
   where p.event_id = p_event and p.code = v_event.current_phase and p.ended_at is null;
  if v_ends_at is null then
    return app.fail('NO_PHASE', 'The phase on now has no planned end to change.');
  end if;

  -- While paused, time stands still at the start of the pause: what was ahead then is what moves.
  v_from := case when v_event.paused then v_event.paused_at else now() end;
  if p_ends_at <= v_from + interval '1 minute' then
    return app.fail('TOO_SOON', 'Pick a time at least a minute away.');
  end if;

  v_delta := p_ends_at - v_ends_at;
  if v_delta = interval '0' then
    return app.ok(jsonb_build_object('ends_at', v_ends_at));
  end if;

  if v_delta > interval '0' then
    -- Later: the same path as extend_event, so a shift forward behaves exactly as it always has.
    perform app.shift_schedule(p_event, v_from, v_delta);
  else
    if exists (
      select 1 from public.rounds r
       where r.event_id = p_event and r.status in ('SCHEDULED', 'OPEN')
         and r.closes_at >= v_from and r.closes_at + v_delta <= v_from
    ) then
      return app.fail('ROUND_IN_PAST', 'That would close a trading round in the past. Pick a later time.');
    end if;
    if exists (
      select 1 from public.rounds r
       where r.event_id = p_event and r.status = 'OPEN'
         and r.closes_at >= v_from and r.closes_at + v_delta <= r.opens_at
    ) then
      return app.fail('ROUND_IN_PAST', 'That would close a trading round before it opened. Pick a later time.');
    end if;
    if exists (
      select 1 from public.deadlines d
       where d.event_id = p_event and d.at >= v_from and d.at + v_delta <= v_from
    ) then
      return app.fail('DEADLINE_IN_PAST', 'That would move a deadline into the past. Pick a later time.');
    end if;
    -- Starts move before ends here, the opposite of a shift later: both rows check that the end is not before the
    -- start, and moving the end in first would break that for a phase or round whose start has not moved yet.
    update public.phases set starts_at = starts_at + v_delta
     where event_id = p_event and starts_at >= v_from and started_at is null and ended_at is null;
    update public.phases set ends_at = ends_at + v_delta
     where event_id = p_event and ends_at >= v_from and ended_at is null;
    update public.rounds set opens_at = opens_at + v_delta
     where event_id = p_event and opens_at >= v_from and status = 'SCHEDULED';
    update public.rounds set closes_at = closes_at + v_delta
     where event_id = p_event and closes_at >= v_from and status in ('SCHEDULED', 'OPEN');
    update public.deadlines set at = at + v_delta
     where event_id = p_event and at >= v_from;
  end if;

  perform app.broadcast(p_event, 'extended', jsonb_build_object('minutes', round(extract(epoch from v_delta) / 60)));
  return app.ok(jsonb_build_object('ends_at', p_ends_at));
end
$$;

do $$
begin
  execute 'revoke all on function public.set_phase_end(uuid, timestamptz) from public, anon';
  execute 'grant execute on function public.set_phase_end(uuid, timestamptz) to authenticated, service_role';
end $$;

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261125000059'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261125000059', 'phase_end') on conflict (version) do nothing;
commit;

-- ========== 20261126000060_dilution_floor.sql ==========
begin;
-- A company may never give away more than 60% of itself. It keeps 60,000 of its 100,000 shares at the IPO, so the
-- only way further equity leaves is a consulting fee paid in shares. One fee is capped at 3,000 shares, but a company
-- hires five times over the night, so without a floor it could hand over 15,000 and fall to 45% of itself.
--
-- The floor is 40,000 retained shares (40% of the company): the literal "no more than 60% diluted". It counts the
-- shares of every engagement whose escrow is still HELD, because those are promised but do not leave the holdings
-- until the sub-round settles, and a company could otherwise promise the same shares twice.
--
-- app.offer_problem is the one place offers are validated — make_offer, a counter and the binding accept all call it —
-- so the floor cannot be walked around by the UI or by a direct RPC call.

create or replace function app.min_retained_shares() returns integer language sql immutable as $$ select 40000 $$;
revoke all on function app.min_retained_shares() from public, anon, authenticated;

create or replace function app.offer_problem(p_company public.companies, p_k int, p_cash bigint, p_shares int)
returns text
language plpgsql stable
as $$
declare
  v_cash bigint;
  v_retained int;
  v_promised int;
  v_floor int := app.min_retained_shares();
  v_value bigint;
begin
  if p_cash < 0 or p_shares < 0 or (p_cash = 0 and p_shares = 0) then
    return 'Offer cash, shares or both.';
  end if;
  select cash_cents into v_cash from public.teams where id = p_company.product_team_id;
  select coalesce(sum(qty), 0) into v_retained from public.holdings
   where team_id = p_company.product_team_id and company_id = p_company.id and lot = 'RETAINED';
  if p_cash > v_cash then
    return 'Your company does not have that much cash.';
  end if;
  if p_shares > v_retained then
    return format('Your company retains only %s shares.', v_retained);
  end if;
  -- Promised to a firm this night and not yet handed over.
  select coalesce(sum(e.shares), 0) into v_promised from public.engagements e
   where e.company_id = p_company.id and e.escrow = 'HELD';
  if v_retained - v_promised - p_shares < v_floor then
    return format('A company keeps at least %s shares (60%% of itself). You have %s left to offer.',
                  v_floor, greatest(v_retained - v_promised - v_floor, 0));
  end if;
  if p_k = 5 then
    v_value := p_cash + p_shares::bigint * coalesce(p_company.market_price, 0);
    if v_value < v_cash * 5 / 100 or v_value > v_cash * 20 / 100 then
      return 'In Round 3 a fee is worth 5% to 20% of the company''s cash.';
    end if;
  end if;
  return null;
end
$$;

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261126000060'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261126000060', 'dilution_floor') on conflict (version) do nothing;
commit;

-- ========== 20261127000061_assign_firms.sql ==========
begin;
-- Hiring is compulsory. A company that has not hired by its sub-round's HIRE_k deadline is matched to a firm by the
-- exchange at a base fee, so no company goes through a crisis without advice and no firm is left idle while a company
-- sits out. The match happens in the same step that closes hiring, before the open offers lapse.
--
-- The match is deterministic, so it can be explained and replayed: companies in ticker order take firms in order of
-- how few clients they already have this sub-round, then by team code. A firm still takes at most two clients.
--
-- The fee is cash only, at app.default_hire_fee(), and never more cash than the company has (a company that has spent
-- everything is matched for what is left, including nothing). It goes into escrow exactly as a negotiated fee does,
-- so the firm is paid at the due time if its memo is in, and refunded otherwise.

alter table public.engagements add column if not exists assigned boolean not null default false;

create or replace function app.default_hire_fee() returns bigint language sql immutable as $$ select 2250000::bigint $$;
revoke all on function app.default_hire_fee() from public, anon, authenticated;

create or replace function app.assign_default_firms(p_event uuid, p_k int)
returns int
language plpgsql
as $$
declare
  v_company record;
  v_firm uuid;
  v_fee bigint;
  v_cash bigint;
  v_eng public.engagements;
  v_txn uuid;
  v_done int := 0;
begin
  for v_company in
    select c.id, c.ticker, c.product_team_id from public.companies c
     where c.event_id = p_event
       and not exists (select 1 from public.engagements e where e.company_id = c.id and e.k = p_k)
     order by c.ticker nulls last, c.id
  loop
    -- The least busy firm this sub-round, then the lowest code: recomputed each time, so clients spread evenly.
    select t.id into v_firm from public.teams t
     where t.event_id = p_event and t.track = 'CONSULTING'
       and (select count(*) from public.engagements e where e.firm_team_id = t.id and e.k = p_k) < 2
     order by (select count(*) from public.engagements e where e.firm_team_id = t.id and e.k = p_k), t.code collate "C"
     limit 1;
    exit when v_firm is null; -- every firm is full: the rest keep going without one.

    select cash_cents into v_cash from public.teams where id = v_company.product_team_id;
    v_fee := least(app.default_hire_fee(), greatest(coalesce(v_cash, 0), 0));
    v_txn := gen_random_uuid();
    insert into public.engagements (event_id, k, company_id, firm_team_id, cash_cents, shares, assigned)
    values (p_event, p_k, v_company.id, v_firm, v_fee, 0, true)
    returning * into v_eng;
    if v_fee > 0 then
      update public.teams set cash_cents = cash_cents - v_fee where id = v_company.product_team_id;
      update public.events set exchange_cash_cents = exchange_cash_cents + v_fee where id = p_event;
      insert into public.ledger_entries (event_id, txn_id, kind, team_id, company_id, cash_delta_cents, ref_table, ref_id, memo) values
        (p_event, v_txn, 'ESCROW_HOLD', v_company.product_team_id, v_company.id, -v_fee, 'engagements', v_eng.id, 'Assigned firm: fee into escrow'),
        (p_event, v_txn, 'ESCROW_HOLD', null, v_company.id, v_fee, 'engagements', v_eng.id, 'Held by the exchange');
    end if;
    insert into public.public_ledger (event_id, txn_id, kind, label, company_id, ticker, cash_cents, shares, details)
    values (p_event, v_txn, 'HIRE', format('%s was assigned a firm (%s)', coalesce(v_company.ticker, 'A company'),
              case when p_k = 5 then 'Round 3' else 'crisis ' || p_k end),
            v_company.id, v_company.ticker, v_fee, 0, jsonb_build_object('k', p_k, 'firm', v_firm, 'assigned', true));
    perform app.broadcast_offer(p_event, jsonb_build_object('assigned', true), v_firm, v_company.product_team_id);
    v_done := v_done + 1;
  end loop;
  return v_done;
end
$$;
revoke all on function app.assign_default_firms(uuid, int) from public, anon, authenticated;

-- Hook it into the step that closes hiring, before the open offers lapse.
select app.patch_functions(
$old$    if v_sub.hiring_closed_at is null and app.deadline_passed(p_event, ('HIRE_' || v_k)::public.deadline_code) then
      update public.offers set status = 'LAPSED', decided_at = now(), updated_at = now()
       where event_id = p_event and offers.k = v_k and status = 'OPEN';$old$,
$new$    if v_sub.hiring_closed_at is null and app.deadline_passed(p_event, ('HIRE_' || v_k)::public.deadline_code) then
      n := app.assign_default_firms(p_event, v_k);
      if n > 0 then v_actions := v_actions || ('firms assigned ' || v_k || ': ' || n); end if;
      update public.offers set status = 'LAPSED', decided_at = now(), updated_at = now()
       where event_id = p_event and offers.k = v_k and status = 'OPEN';$new$);

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261127000061'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261127000061', 'assign_firms') on conflict (version) do nothing;
commit;

-- ========== 20261128000062_open_market.sql ==========
begin;
-- The hiring marketplace opens up. Two changes, both small, both in the database so no screen can go round them.
--
-- 1. Any Consulting firm and any Product company can talk before there is a deal. Until now the thread opened only
--    once an engagement existed, so teams had to agree terms across the hall and then chat. Now the thread is the
--    place they negotiate. Who may read a thread is unchanged: the two teams and the staff, nobody else.
--
-- 2. A firm can make the first offer. Until now only a company could open, and a firm could only counter, which made
--    the market one-sided: a firm with time on its hands had no way to pitch. make_offer_to is the mirror image of
--    make_offer, with the same checks, and the turn starts with the company.
--
-- Accepting stays the moment a deal closes: one side proposes terms, the other accepts, and the accept is binding.
--
-- The cap on a company's open offers goes from 3 to 5, and now counts only the offers the company itself opened.
-- Without that, a popular company could be locked out of offering by the pitches it had received.

alter table public.offers add column if not exists opened_by text not null default 'COMPANY' check (opened_by in ('COMPANY', 'FIRM'));

select app.patch_functions(
  '  if (select count(*) from public.offers where company_id = v_company.id and k = v_k and status = ''OPEN'') >= 3 then
    return app.fail(''TOO_MANY_OFFERS'', ''You can have at most 3 open offers at once. Withdraw one or wait for an answer.'');
  end if;',
  '  if (select count(*) from public.offers where company_id = v_company.id and k = v_k and status = ''OPEN''
         and opened_by = ''COMPANY'') >= 5 then
    return app.fail(''TOO_MANY_OFFERS'', ''You can have at most 5 open offers at once. Withdraw one or wait for an answer.'');
  end if;');

-- The pair may talk: the caller is one of the two sides and both are in the same event. No engagement needed.
create or replace function app.in_hire_pair(p_company uuid, p_firm uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.companies c join public.teams f on f.id = p_firm
     where c.id = p_company and f.event_id = c.event_id and f.track = 'CONSULTING'
       and (p_firm = app.my_team_id() or c.product_team_id = app.my_team_id()))
$$;

create or replace function public.post_hire_message(p_company uuid, p_firm uuid, p_body text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_phase public.phase_code;
  v_m public.hire_messages;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can post in a hire chat' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if not app.in_hire_pair(p_company, p_firm) then
    return app.reject(v_team.event_id, 'post_hire_message', 'NOT_YOUR_THREAD', 'This thread is not yours.');
  end if;
  select current_phase into v_phase from public.events where id = v_team.event_id;
  if v_phase >= 'AWARDS' then
    return app.reject(v_team.event_id, 'post_hire_message', 'CHAT_CLOSED', 'The chat has closed.');
  end if;
  if length(btrim(coalesce(p_body, ''))) = 0 or length(btrim(p_body)) > 500 then
    return app.reject(v_team.event_id, 'post_hire_message', 'BAD_LENGTH', 'Messages are 1 to 500 characters.');
  end if;
  if not app.rate_limit(v_team.id, 'chat', 20, interval '1 minute') then
    return app.fail('RATE_LIMITED', 'Too many messages in a minute.');
  end if;
  insert into public.hire_messages (event_id, company_id, firm_team_id, team_id, body)
  values (v_team.event_id, p_company, p_firm, v_team.id, btrim(p_body))
  returning * into v_m;
  return app.ok(jsonb_build_object('message_id', v_m.id));
end
$$;

-- A firm pitches a company: the same rules as a company's own offer, but the company answers first.
create or replace function public.make_offer_to(p_company uuid, p_cash bigint, p_shares integer, p_note text default '')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_team public.teams;
  v_company public.companies;
  v_k smallint;
  v_problem text;
  v_offer public.offers;
begin
  if app.my_team_id() is null then
    raise exception 'only a team can make an offer' using errcode = '42501';
  end if;
  if app.too_fast(app.my_team_id()) then
    return app.fail('RATE_LIMITED', app.too_fast_message());
  end if;
  v_team := app.lock_caller_team();
  if v_team.track <> 'CONSULTING' then
    return app.fail('NOT_ALLOWED', 'Only a Consulting firm pitches a company.');
  end if;
  select * into v_company from public.companies where id = p_company and event_id = v_team.event_id for no key update;
  if v_company.id is null then
    return app.fail('NO_SUCH_COMPANY', 'No such company.');
  end if;
  v_k := app.hiring_subround(v_team.event_id);
  if v_k is null then
    return app.fail('HIRING_CLOSED', 'Hiring is not open now.');
  end if;
  if exists (select 1 from public.engagements where company_id = v_company.id and k = v_k) then
    return app.fail('ALREADY_HIRED', 'That company has already hired a firm this sub-round.');
  end if;
  if (select count(*) from public.engagements where firm_team_id = v_team.id and k = v_k) >= 2 then
    return app.fail('FIRM_FULL', 'You already have two clients this sub-round.');
  end if;
  if exists (select 1 from public.offers where company_id = v_company.id and firm_team_id = v_team.id and k = v_k and status = 'OPEN') then
    return app.fail('OFFER_OPEN', 'You already have an open offer with that company.');
  end if;
  v_problem := app.offer_problem(v_company, v_k, coalesce(p_cash, 0), coalesce(p_shares, 0));
  if v_problem is not null then
    return app.fail('BAD_TERMS', v_problem);
  end if;
  insert into public.offers (event_id, k, company_id, firm_team_id, cash_cents, shares, note, turn, opened_by)
  values (v_team.event_id, v_k, v_company.id, v_team.id, coalesce(p_cash, 0), coalesce(p_shares, 0),
          left(btrim(coalesce(p_note, '')), 300), 'COMPANY', 'FIRM')
  returning * into v_offer;
  perform app.broadcast_offer(v_team.event_id, '{}'::jsonb, v_team.id, v_company.product_team_id);
  return app.ok(jsonb_build_object('offer', to_jsonb(v_offer)));
end
$$;

revoke all on function public.make_offer_to(uuid, bigint, integer, text) from public, anon;
grant execute on function public.make_offer_to(uuid, bigint, integer, text) to authenticated;

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261128000062'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261128000062', 'open_market') on conflict (version) do nothing;
commit;

-- ========== 20261129000063_sealed_crisis.sql ==========
begin;
-- The crisis is sealed until hiring closes.
--
-- Until now a sub-round dealt every company its crisis card and the card was readable at once, so a company knew what
-- it was facing before it hired a firm, and the firms knew what they were bidding on. Teams shopped for a specialist
-- in the exact crisis they had drawn, which made hiring a lookup rather than a judgement.
--
-- Now nobody in the event sees a card until that sub-round's hiring window has closed: the hire is made blind, on the
-- firm's track record and its pitch, and the crisis lands on everybody at the same moment. Staff still see the cards
-- throughout, because the organisers need them to run the night, and the display role is unchanged.
--
-- The reveal itself is untouched: the cards are still dealt when the sub-round opens, every price still falls 5% and
-- the bulletin still announces it. Only the reading of the card waits. Because the crisis_cards deck is readable in a
-- PRIMUS event only through a row of subround_crises, hiding that row hides the card's text with it.

create or replace function app.hiring_closed(p_event uuid, p_k int)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.subrounds s
     where s.event_id = p_event and s.k = p_k and s.hiring_closed_at is not null)
$$;
revoke all on function app.hiring_closed(uuid, int) from public, anon;
grant execute on function app.hiring_closed(uuid, int) to authenticated;

drop policy if exists subround_crises_read on public.subround_crises;
create policy subround_crises_read on public.subround_crises for select to authenticated
  using ((select app.is_staff())
     or (event_id = (select app.my_event_id()) and app.hiring_closed(event_id, k)));

create or replace function public.schema_version()
returns text
language sql immutable
set search_path = ''
as $$ select '20261129000063'::text $$;
revoke all on function public.schema_version() from public, anon, authenticated;
grant execute on function public.schema_version() to service_role;
insert into supabase_migrations.schema_migrations (version, name) values ('20261129000063', 'sealed_crisis') on conflict (version) do nothing;
commit;

-- ========== 20261130000064_bigger_night.sql ==========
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
insert into supabase_migrations.schema_migrations (version, name) values ('20261130000064', 'bigger_night') on conflict (version) do nothing;
commit;

select 'full schema ready (600-team version)' as result, public.schema_version() as version;
