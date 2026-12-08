-- =============================================================================
-- Football Exposure App: skema inti
-- Semua tabel ada di schema public (diekspos PostgREST, dijaga RLS).
-- Helper RLS dan fungsi internal ada di schema private (tidak diekspos API).
-- =============================================================================

create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;

-- -----------------------------------------------------------------------------
-- Enum
-- -----------------------------------------------------------------------------
create type public.org_type as enum ('brand', 'property', 'agency', 'internal');
create type public.member_role as enum ('owner', 'analyst', 'viewer');
create type public.property_type as enum ('club', 'national_team', 'team');
create type public.platform as enum ('instagram', 'tiktok', 'youtube', 'x', 'facebook');
create type public.account_type as enum ('club_owned', 'player', 'league', 'media', 'fan');
-- carousel pakai CPM photo; short_video = Reels/TikTok/Shorts; long_video = YouTube biasa
create type public.content_type as enum ('photo', 'carousel', 'short_video', 'long_video');
create type public.media_type as enum ('image', 'video');
create type public.asset_type as enum (
  'jersey_front',
  'jersey_sleeve',
  'jersey_shoulder',
  'jersey_back',
  'shorts',
  'backdrop',
  'led_board',
  'stadium_signage',
  'digital_graphic'
);
create type public.metric_source as enum ('actual', 'estimated');
create type public.review_status as enum ('pending', 'approved', 'rejected', 'auto_approved');
create type public.sponsorship_source as enum ('public', 'announced', 'client_input');
create type public.verification_status as enum ('unverified', 'verified', 'rejected');
create type public.sentiment as enum ('positive', 'neutral', 'negative');
create type public.report_type as enum ('monthly', 'match', 'campaign');
create type public.report_status as enum ('queued', 'generating', 'ready', 'failed');
create type public.subscription_status as enum ('trialing', 'active', 'past_due', 'canceled');
create type public.request_status as enum ('pending', 'approved', 'rejected');

-- -----------------------------------------------------------------------------
-- Trigger util
-- -----------------------------------------------------------------------------
create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- =============================================================================
-- Katalog olahraga: sports, competitions, properties
-- =============================================================================
create table public.sports (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null
);

create table public.competitions (
  id uuid primary key default gen_random_uuid(),
  sport_id uuid not null references public.sports (id),
  code text not null unique,
  name text not null,
  country_code text not null default 'ID',
  tier smallint,
  created_at timestamptz not null default now()
);

create table public.properties (
  id uuid primary key default gen_random_uuid(),
  type public.property_type not null,
  sport_id uuid not null references public.sports (id),
  name text not null,
  short_name text,
  slug text not null unique,
  home_city text,
  -- stadium, capacity, founded, dll. Bebas tambah tanpa migrasi.
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Keanggotaan liga per musim (promosi/degradasi bikin ini berubah tiap musim)
create table public.competition_entries (
  competition_id uuid not null references public.competitions (id) on delete cascade,
  property_id uuid not null references public.properties (id) on delete cascade,
  season text not null check (season ~ '^\d{4}(/\d{2})?$'),
  primary key (competition_id, property_id, season)
);
create index competition_entries_property_idx on public.competition_entries (property_id);

create table public.property_stats (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties (id) on delete cascade,
  period_start date not null,
  period_end date not null,
  avg_attendance integer check (avg_attendance >= 0),
  followers_by_platform jsonb not null default '{}'::jsonb,
  broadcast_matches integer check (broadcast_matches >= 0),
  league_position smallint,
  squad_market_value_eur numeric(14, 2),
  source text,
  captured_at timestamptz not null default now(),
  check (period_end >= period_start),
  unique (property_id, period_start, period_end)
);

create table public.matches (
  id uuid primary key default gen_random_uuid(),
  competition_id uuid references public.competitions (id),
  season text,
  home_property_id uuid not null references public.properties (id),
  away_property_id uuid not null references public.properties (id),
  kickoff_at timestamptz not null,
  venue text,
  attendance integer check (attendance >= 0),
  check (home_property_id <> away_property_id)
);
create index matches_kickoff_idx on public.matches (kickoff_at);

-- =============================================================================
-- Brand dan sponsorship
-- =============================================================================
create table public.brand_categories (
  code text primary key,
  label text not null
);

create table public.brands (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  category_code text not null references public.brand_categories (code),
  parent_brand_id uuid references public.brands (id),
  website text,
  verification_status public.verification_status not null default 'unverified',
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index brands_category_idx on public.brands (category_code);

create table public.brand_logos (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references public.brands (id) on delete cascade,
  variant text not null default 'primary',
  storage_path text not null,
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  unique (brand_id, variant)
);

-- =============================================================================
-- Organisasi (tenant), user, keanggotaan
-- =============================================================================
create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  type public.org_type not null,
  name text not null,
  slug text not null unique,
  -- label paket buat tampilan; hak akses sebenarnya dari tabel subscriptions
  plan text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Org brand bisa mewakili satu atau beberapa brand (grup)
create table public.organization_brands (
  org_id uuid not null references public.organizations (id) on delete cascade,
  brand_id uuid not null references public.brands (id) on delete cascade,
  primary key (org_id, brand_id)
);

-- Org property mewakili klub / timnas / tim lain
create table public.organization_properties (
  org_id uuid not null references public.organizations (id) on delete cascade,
  property_id uuid not null references public.properties (id) on delete cascade,
  primary key (org_id, property_id)
);

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.memberships (
  user_id uuid not null references public.profiles (id) on delete cascade,
  org_id uuid not null references public.organizations (id) on delete cascade,
  role public.member_role not null default 'viewer',
  created_at timestamptz not null default now(),
  primary key (user_id, org_id)
);
create index memberships_org_idx on public.memberships (org_id);

create table public.agency_clients (
  agency_org_id uuid not null references public.organizations (id) on delete cascade,
  brand_org_id uuid not null references public.organizations (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (agency_org_id, brand_org_id)
);
create index agency_clients_brand_idx on public.agency_clients (brand_org_id);

create or replace function private.check_agency_client()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (select type from public.organizations where id = new.agency_org_id) <> 'agency' then
    raise exception 'agency_org_id must be an organization of type agency';
  end if;
  if (select type from public.organizations where id = new.brand_org_id) <> 'brand' then
    raise exception 'brand_org_id must be an organization of type brand';
  end if;
  return new;
end;
$$;

create trigger agency_clients_check
  before insert or update on public.agency_clients
  for each row execute function private.check_agency_client();

-- Sponsorship: brand x (property ATAU competition), misal title sponsor liga
create table public.sponsorships (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references public.brands (id),
  property_id uuid references public.properties (id),
  competition_id uuid references public.competitions (id),
  role text,
  assets public.asset_type[] not null default '{}',
  season text,
  start_date date,
  end_date date,
  source public.sponsorship_source not null,
  -- wajib diisi kalau source = client_input; baris begini privat milik org itu
  owner_org_id uuid references public.organizations (id) on delete cascade,
  verification_status public.verification_status not null default 'unverified',
  source_url text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (num_nonnulls(property_id, competition_id) = 1),
  check (end_date is null or start_date is null or end_date >= start_date),
  check ((source = 'client_input') = (owner_org_id is not null))
);
create index sponsorships_brand_idx on public.sponsorships (brand_id);
create index sponsorships_property_idx on public.sponsorships (property_id);
create index sponsorships_competition_idx on public.sponsorships (competition_id);
create index sponsorships_owner_idx on public.sponsorships (owner_org_id) where owner_org_id is not null;

-- =============================================================================
-- Sosial media: registry akun, post, metrik, media
-- =============================================================================
create table public.social_accounts (
  id uuid primary key default gen_random_uuid(),
  platform public.platform not null,
  handle text not null,
  account_type public.account_type not null,
  property_id uuid references public.properties (id),
  competition_id uuid references public.competitions (id),
  player_name text,
  display_name text,
  external_id text,
  url text,
  -- diisi kalau akun ini terhubung via OAuth milik org klien
  connected_org_id uuid references public.organizations (id) on delete set null,
  -- pemilik akun terhubung mengizinkan data actual-nya dilihat klien lain
  share_insights boolean not null default false,
  -- pipeline ingestion cuma boleh proses akun yang verified
  verification_status public.verification_status not null default 'unverified',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (account_type <> 'player' or player_name is not null)
);
create unique index social_accounts_platform_handle_key on public.social_accounts (platform, lower(handle));
create index social_accounts_property_idx on public.social_accounts (property_id);
create index social_accounts_connected_org_idx on public.social_accounts (connected_org_id) where connected_org_id is not null;

create table public.account_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations (id) on delete cascade,
  requested_by uuid not null references public.profiles (id),
  platform public.platform not null,
  handle text not null,
  account_type public.account_type,
  property_id uuid references public.properties (id),
  notes text,
  status public.request_status not null default 'pending',
  reviewed_by uuid references public.profiles (id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index account_requests_org_idx on public.account_requests (org_id);

create table public.posts (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.social_accounts (id),
  -- diisi otomatis dari akun (denormalisasi buat filter)
  platform public.platform not null,
  external_id text not null,
  url text,
  posted_at timestamptz not null,
  content_type public.content_type not null,
  caption text,
  created_at timestamptz not null default now(),
  unique (platform, external_id)
);
create index posts_account_posted_idx on public.posts (account_id, posted_at desc);
create index posts_posted_idx on public.posts (posted_at desc);

create or replace function private.set_post_platform()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.platform := (select platform from public.social_accounts where id = new.account_id);
  return new;
end;
$$;

create trigger posts_set_platform
  before insert or update of account_id on public.posts
  for each row execute function private.set_post_platform();

-- Snapshot metrik berkala (H+1, H+7, dst). Tiap angka punya label sumber.
create table public.post_metrics (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts (id) on delete cascade,
  captured_at timestamptz not null default now(),
  views bigint check (views >= 0),
  likes bigint check (likes >= 0),
  comments bigint check (comments >= 0),
  shares bigint check (shares >= 0),
  impressions bigint check (impressions >= 0),
  source public.metric_source not null,
  unique (post_id, captured_at, source)
);
create index post_metrics_post_idx on public.post_metrics (post_id, captured_at desc);

create table public.media_items (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts (id) on delete cascade,
  type public.media_type not null,
  -- urutan slide carousel, mulai dari 0
  position smallint not null default 0,
  duration_sec numeric(10, 2) check (duration_sec >= 0),
  width integer,
  height integer,
  storage_path text,
  unique (post_id, position),
  check (type = 'video' or duration_sec is null)
);

-- =============================================================================
-- Metodologi: CPM dan bobot Quality Index (berversi)
-- =============================================================================
create table public.cpm_versions (
  version text primary key,
  notes text,
  created_at timestamptz not null default now(),
  -- null = draft, belum tampil di halaman Methodology publik
  published_at timestamptz
);

create table public.cpm_benchmarks (
  id uuid primary key default gen_random_uuid(),
  version text not null references public.cpm_versions (version),
  platform public.platform not null,
  content_type public.content_type not null,
  cpm_idr numeric(14, 2) not null check (cpm_idr >= 0),
  source text not null,
  valid_from date not null,
  unique (version, platform, content_type)
);

create or replace function private.qi_weights_valid(w jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select jsonb_typeof(w) = 'object'
    and w ?& array['size', 'clarity', 'prominence', 'duration', 'clutter']
    and (select bool_and(jsonb_typeof(v) = 'number' and (v::text)::numeric >= 0) from jsonb_each(w) as e(k, v))
    and abs((select sum((v::text)::numeric) from jsonb_each(w) as e(k, v)) - 1) < 0.0001;
$$;

create table public.methodology_versions (
  version text primary key,
  qi_weights jsonb not null check (private.qi_weights_valid(qi_weights)),
  cpm_version text references public.cpm_versions (version),
  -- ambang confidence: di bawah ini deteksi masuk antrean review manusia
  review_confidence_threshold numeric(4, 3) not null default 0.8
    check (review_confidence_threshold between 0 and 1),
  notes text,
  is_current boolean not null default false,
  created_at timestamptz not null default now(),
  published_at timestamptz,
  check (not is_current or (published_at is not null and cpm_version is not null))
);
create unique index methodology_versions_one_current on public.methodology_versions (is_current) where is_current;

-- =============================================================================
-- Deteksi logo dan valuasi
-- =============================================================================
create table public.detections (
  id uuid primary key default gen_random_uuid(),
  media_item_id uuid not null references public.media_items (id) on delete cascade,
  brand_id uuid not null references public.brands (id),
  asset_type public.asset_type not null,
  -- {x, y, w, h} dinormalisasi 0-1 terhadap frame
  bbox jsonb not null,
  -- video: awal segmen kemunculan dan durasinya (gabungan frame berurutan)
  frame_time_sec numeric(10, 2),
  duration_sec numeric(10, 2) check (duration_sec >= 0),
  confidence numeric(4, 3) not null check (confidence between 0 and 1),
  qi_size numeric(4, 3) check (qi_size between 0 and 1),
  qi_clarity numeric(4, 3) check (qi_clarity between 0 and 1),
  qi_prominence numeric(4, 3) check (qi_prominence between 0 and 1),
  qi_duration numeric(4, 3) check (qi_duration between 0 and 1),
  qi_clutter numeric(4, 3) check (qi_clutter between 0 and 1),
  qi_total numeric(4, 3) check (qi_total between 0 and 1),
  methodology_version text references public.methodology_versions (version),
  model text,
  review_status public.review_status not null default 'pending',
  reviewed_by uuid references public.profiles (id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index detections_media_idx on public.detections (media_item_id);
create index detections_brand_idx on public.detections (brand_id);
create index detections_pending_idx on public.detections (created_at) where review_status = 'pending';

create table public.valuations (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts (id) on delete cascade,
  brand_id uuid not null references public.brands (id),
  property_id uuid references public.properties (id),
  asset_type public.asset_type not null,
  impressions bigint not null check (impressions >= 0),
  -- actual = dari akun terhubung (privat), estimated = estimasi publik
  impressions_source public.metric_source not null,
  qi numeric(4, 3) not null check (qi between 0 and 1),
  cpm_idr numeric(14, 2) not null check (cpm_idr >= 0),
  media_value_idr numeric(16, 2) not null check (media_value_idr >= 0),
  methodology_version text not null references public.methodology_versions (version),
  computed_at timestamptz not null default now(),
  unique (post_id, brand_id, asset_type, methodology_version, impressions_source)
);
create index valuations_brand_idx on public.valuations (brand_id);
create index valuations_property_idx on public.valuations (property_id);

-- =============================================================================
-- Respons fans
-- =============================================================================
create table public.comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts (id) on delete cascade,
  external_id text not null,
  text text not null,
  posted_at timestamptz,
  unique (post_id, external_id)
);

create table public.comment_sentiment (
  id uuid primary key default gen_random_uuid(),
  comment_id uuid not null references public.comments (id) on delete cascade,
  brand_id uuid not null references public.brands (id),
  sentiment public.sentiment not null,
  confidence numeric(4, 3) check (confidence between 0 and 1),
  model text,
  created_at timestamptz not null default now(),
  unique (comment_id, brand_id)
);

create table public.audience_profiles (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.social_accounts (id) on delete cascade,
  captured_at timestamptz not null default now(),
  age_buckets jsonb not null default '{}'::jsonb,
  gender jsonb not null default '{}'::jsonb,
  top_cities jsonb not null default '[]'::jsonb,
  source public.metric_source not null
);
create index audience_profiles_account_idx on public.audience_profiles (account_id, captured_at desc);

-- =============================================================================
-- Komersial: kampanye, langganan, laporan
-- =============================================================================
create table public.campaigns (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations (id) on delete cascade,
  name text not null,
  brand_id uuid references public.brands (id),
  start_date date not null,
  end_date date not null,
  hashtags text[] not null default '{}',
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);
create index campaigns_org_idx on public.campaigns (org_id);

create table public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations (id) on delete cascade,
  plan text not null,
  status public.subscription_status not null,
  features jsonb not null default '{}'::jsonb,
  -- cakupan data: kompetisi, platform, dll
  coverage jsonb not null default '{}'::jsonb,
  current_period_start timestamptz not null default now(),
  current_period_end timestamptz,
  created_at timestamptz not null default now()
);
create index subscriptions_org_idx on public.subscriptions (org_id);

create table public.report_purchases (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations (id) on delete cascade,
  report_type public.report_type not null,
  scope jsonb not null default '{}'::jsonb,
  period_start date,
  period_end date,
  price_idr numeric(14, 2),
  purchased_at timestamptz not null default now()
);
create index report_purchases_org_idx on public.report_purchases (org_id);

create table public.reports (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations (id) on delete cascade,
  type public.report_type not null,
  period_start date,
  period_end date,
  scope jsonb not null default '{}'::jsonb,
  status public.report_status not null default 'queued',
  file_path text,
  language text not null default 'en',
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);
create index reports_org_idx on public.reports (org_id);

-- =============================================================================
-- Audit log (diisi trigger, tidak pernah berisi nilai kontrak)
-- =============================================================================
create table public.audit_log (
  id bigint generated always as identity primary key,
  occurred_at timestamptz not null default now(),
  actor_id uuid,
  org_id uuid,
  table_name text not null,
  action text not null,
  record_id text,
  details jsonb
);
create index audit_log_occurred_idx on public.audit_log (occurred_at desc);

-- -----------------------------------------------------------------------------
-- updated_at triggers
-- -----------------------------------------------------------------------------
create trigger properties_updated_at before update on public.properties
  for each row execute function private.set_updated_at();
create trigger brands_updated_at before update on public.brands
  for each row execute function private.set_updated_at();
create trigger organizations_updated_at before update on public.organizations
  for each row execute function private.set_updated_at();
create trigger profiles_updated_at before update on public.profiles
  for each row execute function private.set_updated_at();
create trigger sponsorships_updated_at before update on public.sponsorships
  for each row execute function private.set_updated_at();
create trigger social_accounts_updated_at before update on public.social_accounts
  for each row execute function private.set_updated_at();

-- -----------------------------------------------------------------------------
-- Profil otomatis waktu user daftar
-- -----------------------------------------------------------------------------
create or replace function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, new.raw_user_meta_data ->> 'full_name')
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();
