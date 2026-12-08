-- Tes skema, seed, dan RLS multi-tenant.
-- Jalankan: npx supabase test db   (atau scripts/db-test-local.sh tanpa Docker)
begin;
create extension if not exists pgtap with schema extensions;

select plan(44);

-- =============================================================================
-- Fixture (sebagai postgres, bypass RLS)
-- =============================================================================
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'ops@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'brand-a-analyst@test.local'),
  ('00000000-0000-0000-0000-000000000003', 'brand-a-viewer@test.local'),
  ('00000000-0000-0000-0000-000000000004', 'brand-b@test.local'),
  ('00000000-0000-0000-0000-000000000005', 'club@test.local'),
  ('00000000-0000-0000-0000-000000000006', 'nosub@test.local'),
  ('00000000-0000-0000-0000-000000000007', 'agency@test.local');

insert into public.organizations (id, type, name, slug) values
  ('a0000000-0000-0000-0000-00000000000a', 'brand',    'Brand A',     'brand-a'),
  ('b0000000-0000-0000-0000-00000000000b', 'brand',    'Brand B',     'brand-b'),
  ('c0000000-0000-0000-0000-00000000000c', 'property', 'Persija Org', 'persija-org'),
  ('d0000000-0000-0000-0000-00000000000d', 'brand',    'No Sub',      'no-sub'),
  ('e0000000-0000-0000-0000-00000000000e', 'agency',   'Agency',      'agency');

insert into public.memberships (user_id, org_id, role) values
  ('00000000-0000-0000-0000-000000000001', (select id from public.organizations where slug = 'internal-ops'), 'owner'),
  ('00000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-00000000000a', 'analyst'),
  ('00000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-00000000000a', 'viewer'),
  ('00000000-0000-0000-0000-000000000004', 'b0000000-0000-0000-0000-00000000000b', 'owner'),
  ('00000000-0000-0000-0000-000000000005', 'c0000000-0000-0000-0000-00000000000c', 'owner'),
  ('00000000-0000-0000-0000-000000000006', 'd0000000-0000-0000-0000-00000000000d', 'owner'),
  ('00000000-0000-0000-0000-000000000007', 'e0000000-0000-0000-0000-00000000000e', 'owner');

insert into public.agency_clients (agency_org_id, brand_org_id) values
  ('e0000000-0000-0000-0000-00000000000e', 'a0000000-0000-0000-0000-00000000000a');

insert into public.subscriptions (org_id, plan, status) values
  ('a0000000-0000-0000-0000-00000000000a', 'pro', 'active'),
  ('b0000000-0000-0000-0000-00000000000b', 'pro', 'active'),
  ('d0000000-0000-0000-0000-00000000000d', 'pro', 'canceled');

-- akun Persija terhubung ke org klub, data actual tidak dibagikan
update public.social_accounts
set connected_org_id = 'c0000000-0000-0000-0000-00000000000c'
where handle = 'persija';

insert into public.posts (id, account_id, external_id, posted_at, content_type)
select 'f0000000-0000-0000-0000-00000000000f', id, 'post-1', now(), 'photo'
from public.social_accounts where handle = 'persija';

insert into public.post_metrics (post_id, likes, impressions, source) values
  ('f0000000-0000-0000-0000-00000000000f', 1000, 50000, 'estimated'),
  ('f0000000-0000-0000-0000-00000000000f', 1000, 81234, 'actual');

insert into public.media_items (id, post_id, type) values
  ('f1000000-0000-0000-0000-00000000000f', 'f0000000-0000-0000-0000-00000000000f', 'image');

insert into public.detections (id, media_item_id, brand_id, asset_type, bbox, confidence, review_status)
select x.id::uuid, 'f1000000-0000-0000-0000-00000000000f', b.id, 'jersey_back',
       '{"x":0.4,"y":0.3,"w":0.1,"h":0.05}', x.conf, x.status::public.review_status
from (values
  ('f2000000-0000-0000-0000-000000000001', 0.95, 'approved'),
  ('f2000000-0000-0000-0000-000000000002', 0.40, 'pending')
) as x (id, conf, status)
cross join (select id from public.brands where slug = 'hongsam-ball') b;

insert into public.valuations (post_id, brand_id, asset_type, impressions, impressions_source,
                               qi, cpm_idr, media_value_idr, methodology_version)
select 'f0000000-0000-0000-0000-00000000000f', b.id, 'jersey_back', x.imp, x.src::public.metric_source,
       0.5, 20000, x.imp * 20 * 0.5, 'v0.1-draft'
from (values (50000, 'estimated'), (81234, 'actual')) as x (imp, src)
cross join (select id from public.brands where slug = 'hongsam-ball') b;

-- sponsorship privat milik Brand A
insert into public.sponsorships (id, brand_id, property_id, role, source, owner_org_id)
select 'f3000000-0000-0000-0000-000000000001', b.id, p.id, 'sleeve', 'client_input',
       'a0000000-0000-0000-0000-00000000000a'
from public.brands b, public.properties p
where b.slug = 'bri' and p.slug = 'persib-bandung';

insert into public.methodology_versions (version, qi_weights, published_at) values
  ('v-test-published', '{"size":0.2,"clarity":0.2,"prominence":0.2,"duration":0.2,"clutter":0.2}', now());

-- =============================================================================
-- Skema dan seed
-- =============================================================================
select is(
  (select count(*) from public.competition_entries ce
   join public.competitions c on c.id = ce.competition_id
   where c.code = 'super-league' and ce.season = '2025/26'),
  18::bigint, 'seed: 18 Super League clubs for 2025/26');

select is(
  (select count(*) from public.properties where type = 'national_team'),
  1::bigint, 'seed: Timnas exists');

select is(
  (select count(*) from public.social_accounts where verification_status <> 'unverified'),
  0::bigint, 'seed: every social account starts unverified');

select is(
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
  0::bigint, 'RLS enabled on every public table');

select throws_ok(
  $$insert into public.methodology_versions (version, qi_weights)
    values ('bad', '{"size":0.5,"clarity":0.1,"prominence":0.1,"duration":0.1,"clutter":0.1}')$$,
  '23514', null, 'QI weights must sum to 1');

select is(
  (select platform::text from public.posts where id = 'f0000000-0000-0000-0000-00000000000f'),
  'instagram', 'post platform is copied from its account');

-- =============================================================================
-- anon
-- =============================================================================
set local role anon;

select is((select count(*) from public.properties), 0::bigint, 'anon: no catalog access');
select is((select count(*) from public.methodology_versions), 1::bigint,
  'anon: sees published methodology only');
select throws_ok($$select * from public.list_deal_values('a0000000-0000-0000-0000-00000000000a')$$,
  '42501', null, 'anon: cannot call deal value RPC');

reset role;

-- =============================================================================
-- User tanpa langganan aktif
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000006"}';

select is((select count(*) from public.properties), 19::bigint, 'no sub: sees catalog (18 clubs + Timnas)');
select is((select count(*) from public.posts), 0::bigint, 'no sub: no exposure data');
select is((select count(*) from public.sponsorships), 0::bigint, 'no sub: no sponsorship data');
select is((select count(*) from public.organizations), 1::bigint, 'no sub: sees only own org');

reset role;

-- =============================================================================
-- Brand A analyst (berlangganan)
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000002"}';

select is((select count(*) from public.posts), 1::bigint, 'brand A: sees public posts');
select is((select count(*) from public.post_metrics), 1::bigint, 'brand A: sees estimated metrics only');
select is((select count(*) from public.detections), 1::bigint, 'brand A: sees reviewed detections only');
select is((select count(*) from public.valuations), 1::bigint, 'brand A: sees estimated valuation only');
select is((select count(*) from public.sponsorships), 7::bigint,
  'brand A: sees 6 public sponsorships + own client_input');
select lives_ok(
  $$select public.upsert_deal_value('f3000000-0000-0000-0000-000000000001',
    'a0000000-0000-0000-0000-00000000000a', 1500000000, '2026-01-01', '2026-12-31')$$,
  'brand A analyst: can store a deal value');
select is(
  (select contract_value from public.list_deal_values('a0000000-0000-0000-0000-00000000000a')),
  1500000000::numeric, 'brand A: reads decrypted deal value');
select throws_ok($$select * from public.deal_values$$, '42501', null,
  'brand A: cannot read deal_values table directly');
select throws_ok(
  $$insert into public.social_accounts (platform, handle, account_type) values ('tiktok', 'x', 'fan')$$,
  '42501', null, 'brand A: cannot edit the account registry');
select is((select count(*) from public.audit_log), 0::bigint, 'brand A: cannot read audit log');

reset role;

-- =============================================================================
-- Brand A viewer
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000003"}';

select throws_ok(
  $$select public.upsert_deal_value('f3000000-0000-0000-0000-000000000001',
    'a0000000-0000-0000-0000-00000000000a', 1, '2026-01-01', '2026-12-31')$$,
  '42501', null, 'viewer: cannot write deal values');
select is((select count(*) from public.list_deal_values('a0000000-0000-0000-0000-00000000000a')),
  1::bigint, 'viewer: can read own org deal values');
select throws_ok(
  $$insert into public.memberships (user_id, org_id, role)
    values ('00000000-0000-0000-0000-000000000006', 'a0000000-0000-0000-0000-00000000000a', 'owner')$$,
  '42501', null, 'viewer: cannot add members');

reset role;

-- =============================================================================
-- Brand B (kompetitor berlangganan)
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000004"}';

select is((select count(*) from public.posts), 1::bigint, 'brand B: competitor exposure data is visible');
select is((select count(*) from public.sponsorships), 6::bigint,
  'brand B: cannot see brand A private sponsorship');
select throws_ok($$select * from public.list_deal_values('a0000000-0000-0000-0000-00000000000a')$$,
  '42501', null, 'brand B: cannot read brand A deal values');
select throws_ok(
  $$select public.upsert_deal_value('f3000000-0000-0000-0000-000000000001',
    'b0000000-0000-0000-0000-00000000000b', 1, '2026-01-01', '2026-12-31')$$,
  '42501', null, 'brand B: cannot attach a value to brand A private sponsorship');
select is((select count(*) from public.organizations), 1::bigint, 'brand B: sees only own org');

reset role;

-- =============================================================================
-- Klub (akun terhubung, tanpa langganan)
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000005"}';

select is((select impressions from public.post_metrics), 81234::bigint,
  'club: sees actual metrics of its connected account');
select is((select count(*) from public.valuations), 1::bigint, 'club: sees actual valuation');
select is((select count(*) from public.social_accounts), 1::bigint, 'club: sees its connected account');

reset role;

-- =============================================================================
-- Internal ops
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000001"}';

select is((select count(*) from public.detections), 2::bigint, 'internal: sees review queue');
select is((select count(*) from public.post_metrics), 1::bigint,
  'internal: cannot see private actual metrics');
select throws_ok($$select * from public.list_deal_values('a0000000-0000-0000-0000-00000000000a')$$,
  '42501', null, 'internal: cannot read client deal values');
select lives_ok(
  $$update public.detections set review_status = 'approved',
      reviewed_by = '00000000-0000-0000-0000-000000000001', reviewed_at = now()
    where id = 'f2000000-0000-0000-0000-000000000002'$$,
  'internal: can approve a detection');
select is((select count(*) from public.audit_log where table_name = 'detections'), 1::bigint,
  'internal: review is written to the audit log');
select ok((select count(*) from public.organizations) >= 6, 'internal: sees all organizations');

reset role;

-- =============================================================================
-- Agensi
-- =============================================================================
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000007"}';

select is((select count(*) from public.organizations), 2::bigint, 'agency: sees own org + client brand');

reset role;

-- =============================================================================
-- Pemilik akun mengizinkan berbagi data actual
-- =============================================================================
update public.social_accounts set share_insights = true where handle = 'persija';

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000004"}';
select is((select count(*) from public.post_metrics), 2::bigint,
  'brand B: sees actual metrics once the owner shares them');
reset role;

-- =============================================================================
-- Enkripsi dan audit nilai kontrak
-- =============================================================================
select is(
  position(convert_to('1500000000', 'UTF8') in (select contract_value_encrypted from public.deal_values)),
  0, 'deal value is not stored in plain text');
select is(
  (select count(*) from public.audit_log where table_name = 'deal_values' and details is not null),
  0::bigint, 'audit log never stores deal value details');

select * from finish();
rollback;
