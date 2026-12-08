-- =============================================================================
-- Seed data (lokal / staging)
--
-- PENTING: semua data di sini butuh verifikasi tim ops sebelum dipakai buat
-- laporan atau konten publik. Brand, sponsorship, dan akun sosial di-seed
-- dengan verification_status = 'unverified'. Pipeline ingestion hanya boleh
-- memproses akun yang sudah 'verified'.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Kunci enkripsi nilai kontrak (khusus lokal; hosted dibuat manual, lihat README)
-- -----------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vault.decrypted_secrets where name = 'deal_values_key') then
    perform vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'deal_values_key',
      'Local dev key for deal_values encryption'
    );
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- Cabang olahraga dan kompetisi
-- -----------------------------------------------------------------------------
insert into public.sports (code, name) values
  ('football', 'Football'),
  ('basketball', 'Basketball'),
  ('volleyball', 'Volleyball');

insert into public.competitions (sport_id, code, name, tier)
select s.id, c.code, c.name, c.tier
from (values
  ('football', 'super-league', 'Super League', 1),
  ('football', 'championship', 'Championship', 2),
  ('basketball', 'ibl', 'Indonesian Basketball League', 1)
) as c (sport_code, code, name, tier)
join public.sports s on s.code = c.sport_code;

-- -----------------------------------------------------------------------------
-- Property: 18 klub Super League 2025/26 + Timnas
-- Stadion dan kapasitas sengaja dikosongkan: isi dari sumber resmi.
-- home_city null = belum yakin, perlu dicek.
-- -----------------------------------------------------------------------------
insert into public.properties (type, sport_id, name, short_name, slug, home_city)
select 'club', s.id, p.name, p.short_name, p.slug, p.home_city
from (values
  ('Persib Bandung',                 'Persib',      'persib-bandung',          'Bandung'),
  ('Persija Jakarta',                'Persija',     'persija-jakarta',         'Jakarta'),
  ('Persebaya Surabaya',             'Persebaya',   'persebaya-surabaya',      'Surabaya'),
  ('Arema FC',                       'Arema',       'arema-fc',                'Malang'),
  ('Bali United',                    'Bali United', 'bali-united',             'Gianyar'),
  ('Borneo FC Samarinda',            'Borneo FC',   'borneo-fc-samarinda',     'Samarinda'),
  ('PSM Makassar',                   'PSM',         'psm-makassar',            'Makassar'),
  ('Madura United',                  'Madura Utd',  'madura-united',           null),
  ('Persik Kediri',                  'Persik',      'persik-kediri',           'Kediri'),
  ('Persita Tangerang',              'Persita',     'persita-tangerang',       'Tangerang'),
  ('Dewa United Banten',             'Dewa United', 'dewa-united-banten',      null),
  ('Malut United',                   'Malut Utd',   'malut-united',            'Ternate'),
  ('PSBS Biak',                      'PSBS',        'psbs-biak',               'Biak'),
  ('Persis Solo',                    'Persis',      'persis-solo',             'Surakarta'),
  ('Semen Padang',                   'Semen Padang','semen-padang',            'Padang'),
  ('Persijap Jepara',                'Persijap',    'persijap-jepara',         'Jepara'),
  ('PSIM Yogyakarta',                'PSIM',        'psim-yogyakarta',         'Yogyakarta'),
  ('Bhayangkara Presisi Lampung FC', 'Bhayangkara', 'bhayangkara-presisi-lampung', null)
) as p (name, short_name, slug, home_city)
cross join (select id from public.sports where code = 'football') s;

insert into public.properties (type, sport_id, name, short_name, slug)
select 'national_team', s.id, 'Indonesia National Team', 'Timnas', 'timnas-indonesia'
from public.sports s where s.code = 'football';

insert into public.competition_entries (competition_id, property_id, season)
select c.id, p.id, '2025/26'
from public.properties p
cross join (select id from public.competitions where code = 'super-league') c
where p.type = 'club';

-- -----------------------------------------------------------------------------
-- Kategori brand (draft, PRD pertanyaan terbuka no. 6)
-- -----------------------------------------------------------------------------
insert into public.brand_categories (code, label) values
  ('bank', 'Bank'),
  ('telco', 'Telco'),
  ('fintech', 'Fintech'),
  ('crypto', 'Crypto exchange'),
  ('insurance', 'Insurance'),
  ('ecommerce', 'E-commerce'),
  ('consumer_electronics', 'Consumer electronics'),
  ('fmcg', 'FMCG'),
  ('beverage', 'Beverage'),
  ('health', 'Health and supplements'),
  ('apparel', 'Apparel'),
  ('automotive', 'Automotive'),
  ('energy', 'Energy'),
  ('media', 'Media'),
  ('other', 'Other');

-- -----------------------------------------------------------------------------
-- Brand dan sponsorship dari riset PRD (8 Des 2026). Semua unverified.
-- -----------------------------------------------------------------------------
insert into public.brands (name, slug, category_code, notes) values
  ('BRI', 'bri', 'bank', 'Bank Rakyat Indonesia'),
  ('OPPO', 'oppo', 'consumer_electronics', null),
  ('adidas', 'adidas', 'apparel', null),
  ('Upbit', 'upbit', 'crypto', null),
  ('Hongsam Ball', 'hongsam-ball', 'other', 'Category to verify'),
  ('Se''Indonesia', 'se-indonesia', 'other', 'Category to verify');

insert into public.sponsorships (brand_id, competition_id, role, season, source, notes)
select b.id, c.id, x.role, x.season, 'announced', x.notes
from (values
  ('bri',  'title_sponsor',               '2026/27', 'Returning title sponsor (PRD research, 8 Dec 2026)'),
  ('oppo', 'official_smartphone_partner', null,      'Season to verify (PRD research, 8 Dec 2026)')
) as x (brand_slug, role, season, notes)
join public.brands b on b.slug = x.brand_slug
cross join (select id from public.competitions where code = 'super-league') c;

insert into public.sponsorships (brand_id, property_id, role, assets, source, notes)
select b.id, p.id, x.role, x.assets::public.asset_type[], 'announced', x.notes
from (values
  ('hongsam-ball', 'back_of_shirt', '{jersey_back}',     'PRD research, 8 Dec 2026. Season to verify'),
  ('se-indonesia', 'shoulder',      '{jersey_shoulder}', 'PRD research, 8 Dec 2026. Season to verify'),
  ('upbit',        'sponsor',       '{}',                'Position not confirmed. PRD research, 8 Dec 2026'),
  ('adidas',       'kit_supplier',  '{}',                '5-season apparel deal per PRD research. Start season to verify')
) as x (brand_slug, role, assets, notes)
join public.brands b on b.slug = x.brand_slug
cross join (select id from public.properties where slug = 'persija-jakarta') p;

-- -----------------------------------------------------------------------------
-- Akun sosial awal. SEMUA unverified: handle ditulis dari ingatan, wajib dicek
-- manual di aplikasinya sebelum diubah ke verified. Sisanya diisi tim ops
-- lewat ops/social_accounts_checklist.csv.
-- -----------------------------------------------------------------------------
insert into public.social_accounts (platform, handle, account_type, property_id)
select 'instagram', x.handle, 'club_owned', p.id
from (values
  ('persib-bandung',     'persib'),
  ('persija-jakarta',    'persija'),
  ('persebaya-surabaya', 'officialpersebaya'),
  ('arema-fc',           'aremafcofficial'),
  ('bali-united',        'baliunitedfc'),
  ('psm-makassar',       'psm_makassar'),
  ('timnas-indonesia',   'pssi')
) as x (property_slug, handle)
join public.properties p on p.slug = x.property_slug;

-- -----------------------------------------------------------------------------
-- Metodologi draft. Bobot QI = usulan awal, bukan hasil kalibrasi.
-- Tabel CPM sengaja kosong: sumber benchmark CPM Indonesia masih pertanyaan
-- terbuka (PRD no. 1). Diisi di build step 4.
-- -----------------------------------------------------------------------------
insert into public.methodology_versions (version, qi_weights, notes) values (
  'v0.1-draft',
  '{"size": 0.25, "clarity": 0.25, "prominence": 0.20, "duration": 0.15, "clutter": 0.15}',
  'Initial proposal. For photos the duration weight is redistributed proportionally (rule to be implemented in step 4). CPM table pending.'
);

-- -----------------------------------------------------------------------------
-- Org internal (tim ops). Tambah diri sendiri setelah sign up, lihat README.
-- -----------------------------------------------------------------------------
insert into public.organizations (type, name, slug, plan)
values ('internal', 'Internal Ops', 'internal-ops', 'internal');
