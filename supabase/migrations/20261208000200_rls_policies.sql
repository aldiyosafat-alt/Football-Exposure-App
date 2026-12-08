-- =============================================================================
-- Row Level Security multi-tenant
--
-- Aturan visibilitas (PRD bagian 3):
-- 1. Data exposure dari post publik: terlihat semua klien berbayar
--    (langganan aktif), termasuk data kompetitor.
-- 2. Nilai kontrak dan ROI: hanya org yang menginput (lihat migrasi deal_values).
-- 3. Data actual dari akun terhubung (impresi asli, demografi): hanya org
--    pemilik akun, kecuali pemilik mengizinkan (share_insights).
--
-- Tim internal (org type internal) mengelola data katalog dan review deteksi,
-- tapi TIDAK bisa melihat nilai kontrak atau data actual akun klien.
-- Worker pipeline pakai service_role yang bypass RLS.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Helper (security definer supaya bisa baca memberships tanpa rekursi RLS)
-- -----------------------------------------------------------------------------
create or replace function private.is_member(p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.memberships m
    where m.org_id = p_org and m.user_id = (select auth.uid())
  );
$$;

create or replace function private.has_role(p_org uuid, p_roles public.member_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.memberships m
    where m.org_id = p_org
      and m.user_id = (select auth.uid())
      and m.role = any (p_roles)
  );
$$;

-- owner atau analyst: boleh menulis data milik org
create or replace function private.can_write(p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_role(p_org, array['owner', 'analyst']::public.member_role[]);
$$;

create or replace function private.is_internal()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    join public.organizations o on o.id = m.org_id
    where m.user_id = (select auth.uid()) and o.type = 'internal'
  );
$$;

-- Klien berbayar (langganan aktif) atau tim internal
create or replace function private.has_data_access()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_internal() or exists (
    select 1
    from public.memberships m
    join public.subscriptions s on s.org_id = m.org_id
    where m.user_id = (select auth.uid())
      and s.status in ('trialing', 'active')
      and s.current_period_start <= now()
      and (s.current_period_end is null or s.current_period_end > now())
  );
$$;

-- Agensi yang memegang brand org ini
create or replace function private.is_agency_of(p_brand_org uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.agency_clients ac
    join public.memberships m on m.org_id = ac.agency_org_id
    where ac.brand_org_id = p_brand_org and m.user_id = (select auth.uid())
  );
$$;

-- Data actual akun terhubung: pemilik, atau klien berbayar kalau pemilik izinkan
create or replace function private.can_see_actual_account(p_account uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.social_accounts a
    where a.id = p_account
      and (
        (a.connected_org_id is not null and private.is_member(a.connected_org_id))
        or (a.share_insights and private.has_data_access())
      )
  );
$$;

create or replace function private.can_see_actual_post(p_post uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.can_see_actual_account(
    (select p.account_id from public.posts p where p.id = p_post)
  );
$$;

create or replace function private.shares_org_with(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships mine
    join public.memberships theirs on theirs.org_id = mine.org_id
    where mine.user_id = (select auth.uid()) and theirs.user_id = p_user
  );
$$;

-- Sponsorship terlihat: publik buat klien berbayar, client_input cuma pemiliknya
create or replace function private.can_see_sponsorship(p_owner_org uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_owner_org is null then private.has_data_access()
    else private.is_member(p_owner_org) or private.is_internal()
  end;
$$;

-- -----------------------------------------------------------------------------
-- Grant
-- -----------------------------------------------------------------------------
grant usage on schema private to anon, authenticated, service_role;
revoke all on all functions in schema private from public;
grant execute on function
  private.is_member(uuid),
  private.has_role(uuid, public.member_role[]),
  private.can_write(uuid),
  private.is_internal(),
  private.has_data_access(),
  private.is_agency_of(uuid),
  private.can_see_actual_account(uuid),
  private.can_see_actual_post(uuid),
  private.shares_org_with(uuid),
  private.can_see_sponsorship(uuid),
  private.qi_weights_valid(jsonb)
to anon, authenticated, service_role;

grant usage on schema public to anon, authenticated, service_role;
grant select, insert, update, delete on all tables in schema public to authenticated, service_role;
grant select on all tables in schema public to anon;
grant usage, select on all sequences in schema public to authenticated, service_role;

-- Aktifkan RLS di semua tabel public. Tabel tanpa policy = tertutup total.
do $$
declare
  t record;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t.tablename);
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- Katalog (bukan data berbayar): semua user login boleh baca, internal menulis
-- -----------------------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array[
    'sports', 'competitions', 'properties', 'competition_entries',
    'brand_categories', 'brands', 'brand_logos', 'matches'
  ] loop
    execute format(
      'create policy "%1$s: read for signed-in users" on public.%1$I
         for select to authenticated using (true)', t);
    execute format(
      'create policy "%1$s: internal manages" on public.%1$I
         for all to authenticated
         using ((select private.is_internal()))
         with check ((select private.is_internal()))', t);
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- Data exposure berbayar: klien dengan langganan aktif + internal
-- -----------------------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array[
    'property_stats', 'posts', 'media_items', 'comments', 'comment_sentiment'
  ] loop
    execute format(
      'create policy "%1$s: paying clients read" on public.%1$I
         for select to authenticated using ((select private.has_data_access()))', t);
    execute format(
      'create policy "%1$s: internal manages" on public.%1$I
         for all to authenticated
         using ((select private.is_internal()))
         with check ((select private.is_internal()))', t);
  end loop;
end;
$$;

-- Registry akun: klien berbayar + org pemilik akun terhubung
create policy "social_accounts: read" on public.social_accounts
  for select to authenticated
  using (
    (select private.has_data_access())
    or (connected_org_id is not null and private.is_member(connected_org_id))
  );
create policy "social_accounts: internal manages" on public.social_accounts
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

-- Metrik: estimated = data berbayar, actual = pemilik akun saja
create policy "post_metrics: read" on public.post_metrics
  for select to authenticated
  using (
    case source
      when 'estimated' then (select private.has_data_access())
      else private.can_see_actual_post(post_id)
    end
  );
create policy "post_metrics: internal writes estimated" on public.post_metrics
  for insert to authenticated
  with check (source = 'estimated' and (select private.is_internal()));

create policy "valuations: read" on public.valuations
  for select to authenticated
  using (
    case impressions_source
      when 'estimated' then (select private.has_data_access())
      else private.can_see_actual_post(post_id)
    end
  );

create policy "audience_profiles: read" on public.audience_profiles
  for select to authenticated
  using (
    case source
      when 'estimated' then (select private.has_data_access())
      else private.can_see_actual_account(account_id)
    end
  );

-- Deteksi: klien cuma lihat yang lolos review; internal lihat & review semua
create policy "detections: clients read reviewed" on public.detections
  for select to authenticated
  using (
    review_status in ('approved', 'auto_approved')
    and (select private.has_data_access())
  );
create policy "detections: internal manages" on public.detections
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

-- -----------------------------------------------------------------------------
-- Metodologi: versi yang sudah dipublish terbuka untuk umum (halaman Methodology)
-- -----------------------------------------------------------------------------
create policy "methodology_versions: public reads published" on public.methodology_versions
  for select to anon, authenticated
  using (published_at is not null or (select private.is_internal()));
create policy "methodology_versions: internal manages" on public.methodology_versions
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "cpm_versions: public reads published" on public.cpm_versions
  for select to anon, authenticated
  using (published_at is not null or (select private.is_internal()));
create policy "cpm_versions: internal manages" on public.cpm_versions
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "cpm_benchmarks: public reads published" on public.cpm_benchmarks
  for select to anon, authenticated
  using (
    exists (
      select 1 from public.cpm_versions v
      where v.version = cpm_benchmarks.version and v.published_at is not null
    )
    or (select private.is_internal())
  );
create policy "cpm_benchmarks: internal manages" on public.cpm_benchmarks
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

-- -----------------------------------------------------------------------------
-- Sponsorship: publik untuk klien berbayar, client_input privat milik org
-- -----------------------------------------------------------------------------
create policy "sponsorships: read" on public.sponsorships
  for select to authenticated
  using (private.can_see_sponsorship(owner_org_id));
create policy "sponsorships: internal manages public" on public.sponsorships
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));
create policy "sponsorships: org inserts own client_input" on public.sponsorships
  for insert to authenticated
  with check (source = 'client_input' and private.can_write(owner_org_id));
create policy "sponsorships: org updates own client_input" on public.sponsorships
  for update to authenticated
  using (source = 'client_input' and private.can_write(owner_org_id))
  with check (source = 'client_input' and private.can_write(owner_org_id));
create policy "sponsorships: org deletes own client_input" on public.sponsorships
  for delete to authenticated
  using (source = 'client_input' and private.can_write(owner_org_id));

-- -----------------------------------------------------------------------------
-- Tenant: organisasi, profil, keanggotaan
-- -----------------------------------------------------------------------------
create policy "organizations: members, agencies, internal read" on public.organizations
  for select to authenticated
  using (
    private.is_member(id)
    or private.is_agency_of(id)
    or (select private.is_internal())
  );
create policy "organizations: internal manages" on public.organizations
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "organization_brands: read" on public.organization_brands
  for select to authenticated
  using (private.is_member(org_id) or private.is_agency_of(org_id) or (select private.is_internal()));
create policy "organization_brands: internal manages" on public.organization_brands
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "organization_properties: read" on public.organization_properties
  for select to authenticated
  using (private.is_member(org_id) or (select private.is_internal()));
create policy "organization_properties: internal manages" on public.organization_properties
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "profiles: read self and teammates" on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or private.shares_org_with(id) or (select private.is_internal()));
create policy "profiles: update self" on public.profiles
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

create policy "memberships: read own orgs" on public.memberships
  for select to authenticated
  using (private.is_member(org_id) or (select private.is_internal()));
create policy "memberships: owners and internal manage" on public.memberships
  for all to authenticated
  using (private.has_role(org_id, array['owner']::public.member_role[]) or (select private.is_internal()))
  with check (private.has_role(org_id, array['owner']::public.member_role[]) or (select private.is_internal()));

create policy "agency_clients: read" on public.agency_clients
  for select to authenticated
  using (private.is_member(agency_org_id) or private.is_member(brand_org_id) or (select private.is_internal()));
create policy "agency_clients: internal manages" on public.agency_clients
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "account_requests: read" on public.account_requests
  for select to authenticated
  using (private.is_member(org_id) or (select private.is_internal()));
create policy "account_requests: org requests" on public.account_requests
  for insert to authenticated
  with check (
    private.can_write(org_id)
    and requested_by = (select auth.uid())
    and status = 'pending'
  );
create policy "account_requests: internal reviews" on public.account_requests
  for update to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

-- -----------------------------------------------------------------------------
-- Data milik org: kampanye, langganan, laporan
-- -----------------------------------------------------------------------------
create policy "campaigns: members read" on public.campaigns
  for select to authenticated
  using (private.is_member(org_id) or private.is_agency_of(org_id));
create policy "campaigns: writers manage" on public.campaigns
  for all to authenticated
  using (private.can_write(org_id))
  with check (private.can_write(org_id));

create policy "subscriptions: members read" on public.subscriptions
  for select to authenticated
  using (private.is_member(org_id) or (select private.is_internal()));
create policy "subscriptions: internal manages" on public.subscriptions
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "report_purchases: members read" on public.report_purchases
  for select to authenticated
  using (private.is_member(org_id) or (select private.is_internal()));
create policy "report_purchases: internal manages" on public.report_purchases
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

create policy "reports: members read" on public.reports
  for select to authenticated
  using (private.is_member(org_id) or private.is_agency_of(org_id) or (select private.is_internal()));
create policy "reports: writers request" on public.reports
  for insert to authenticated
  with check (private.can_write(org_id) and status = 'queued' and created_by = (select auth.uid()));
create policy "reports: internal manages" on public.reports
  for all to authenticated
  using ((select private.is_internal()))
  with check ((select private.is_internal()));

-- -----------------------------------------------------------------------------
-- Audit log: internal baca, tidak ada yang bisa nulis langsung
-- -----------------------------------------------------------------------------
create policy "audit_log: internal reads" on public.audit_log
  for select to authenticated
  using ((select private.is_internal()));
revoke insert, update, delete on public.audit_log from anon, authenticated;
