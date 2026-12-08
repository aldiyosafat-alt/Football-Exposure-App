-- =============================================================================
-- Nilai kontrak sponsor (rahasia) + audit trigger
--
-- contract_value disimpan terenkripsi (pgp_sym_encrypt, pgcrypto). Kuncinya ada
-- di Supabase Vault dengan nama 'deal_values_key', tidak pernah di tabel.
-- Tabel deal_values tertutup total untuk anon/authenticated: akses hanya lewat
-- RPC di bawah, yang mengecek keanggotaan org. Tim internal pun tidak bisa baca.
--
-- Setup sekali per environment (hosted), jalankan di SQL editor:
--   select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'deal_values_key');
-- Lokal: seed.sql sudah membuatnya.
-- =============================================================================

create table public.deal_values (
  id uuid primary key default gen_random_uuid(),
  sponsorship_id uuid not null references public.sponsorships (id) on delete cascade,
  owner_org_id uuid not null references public.organizations (id) on delete cascade,
  contract_value_encrypted bytea not null,
  currency text not null default 'IDR' check (currency ~ '^[A-Z]{3}$'),
  contract_start date not null,
  contract_end date not null,
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (contract_end >= contract_start),
  unique (sponsorship_id, owner_org_id)
);
create index deal_values_owner_idx on public.deal_values (owner_org_id);

create trigger deal_values_updated_at before update on public.deal_values
  for each row execute function private.set_updated_at();

alter table public.deal_values enable row level security;
-- sengaja tanpa policy, dan tanpa grant: ciphertext pun tidak bisa dibaca klien
revoke all on public.deal_values from anon, authenticated;
grant select, insert, update, delete on public.deal_values to service_role;

-- -----------------------------------------------------------------------------
-- Kunci enkripsi: hanya bisa dipanggil oleh owner fungsi (postgres)
-- -----------------------------------------------------------------------------
create or replace function private.deal_values_key()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  k text;
begin
  select decrypted_secret into k
  from vault.decrypted_secrets
  where name = 'deal_values_key'
  limit 1;

  if k is null then
    raise exception 'deal_values_key is missing from Vault';
  end if;
  return k;
end;
$$;
revoke all on function private.deal_values_key() from public, anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- RPC: simpan / ubah nilai kontrak (owner atau analyst org)
-- -----------------------------------------------------------------------------
create or replace function public.upsert_deal_value(
  p_sponsorship_id uuid,
  p_org_id uuid,
  p_contract_value numeric,
  p_contract_start date,
  p_contract_end date,
  p_currency text default 'IDR'
)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
  v_id uuid;
begin
  if not private.can_write(p_org_id) then
    raise exception 'not allowed to write deal values for this organization'
      using errcode = '42501';
  end if;

  if p_contract_value is null or p_contract_value < 0 then
    raise exception 'contract value must be zero or positive';
  end if;

  -- org hanya boleh menempelkan nilai ke sponsorship publik atau miliknya sendiri
  select owner_org_id into v_owner from public.sponsorships where id = p_sponsorship_id;
  if not found then
    raise exception 'sponsorship not found';
  end if;
  if v_owner is not null and v_owner <> p_org_id then
    raise exception 'sponsorship belongs to another organization' using errcode = '42501';
  end if;

  insert into public.deal_values as d (
    sponsorship_id, owner_org_id, contract_value_encrypted, currency,
    contract_start, contract_end, created_by
  )
  values (
    p_sponsorship_id, p_org_id,
    extensions.pgp_sym_encrypt(p_contract_value::text, private.deal_values_key()),
    upper(p_currency), p_contract_start, p_contract_end, (select auth.uid())
  )
  on conflict (sponsorship_id, owner_org_id) do update
    set contract_value_encrypted = excluded.contract_value_encrypted,
        currency = excluded.currency,
        contract_start = excluded.contract_start,
        contract_end = excluded.contract_end
  returning d.id into v_id;

  return v_id;
end;
$$;

-- -----------------------------------------------------------------------------
-- RPC: baca nilai kontrak milik org (semua role anggota, termasuk viewer)
-- -----------------------------------------------------------------------------
create or replace function public.list_deal_values(p_org_id uuid)
returns table (
  id uuid,
  sponsorship_id uuid,
  brand_id uuid,
  property_id uuid,
  competition_id uuid,
  contract_value numeric,
  currency text,
  contract_start date,
  contract_end date,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_member(p_org_id) then
    raise exception 'not a member of this organization' using errcode = '42501';
  end if;

  return query
    select
      d.id,
      d.sponsorship_id,
      s.brand_id,
      s.property_id,
      s.competition_id,
      extensions.pgp_sym_decrypt(d.contract_value_encrypted, private.deal_values_key())::numeric,
      d.currency,
      d.contract_start,
      d.contract_end,
      d.updated_at
    from public.deal_values d
    join public.sponsorships s on s.id = d.sponsorship_id
    where d.owner_org_id = p_org_id
    order by d.contract_start desc;
end;
$$;

create or replace function public.delete_deal_value(p_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select owner_org_id into v_org from public.deal_values where id = p_id;
  if v_org is null or not private.can_write(v_org) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  delete from public.deal_values where id = p_id;
end;
$$;

revoke all on function public.upsert_deal_value(uuid, uuid, numeric, date, date, text) from public, anon;
revoke all on function public.list_deal_values(uuid) from public, anon;
revoke all on function public.delete_deal_value(uuid) from public, anon;
grant execute on function public.upsert_deal_value(uuid, uuid, numeric, date, date, text) to authenticated;
grant execute on function public.list_deal_values(uuid) to authenticated;
grant execute on function public.delete_deal_value(uuid) to authenticated;

-- =============================================================================
-- Audit trigger: catat siapa mengubah apa. Isi baris disimpan kecuali tabel
-- sensitif (deal_values: cuma id dan org, tanpa nilai).
-- =============================================================================
create or replace function private.audit_row()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(coalesce(new, old));
begin
  insert into public.audit_log (actor_id, org_id, table_name, action, record_id, details)
  values (
    (select auth.uid()),
    coalesce(v_row ->> 'org_id', v_row ->> 'owner_org_id')::uuid,
    tg_table_name,
    lower(tg_op),
    v_row ->> 'id',
    case
      when tg_table_name = 'deal_values' then null
      else v_row
    end
  );
  return null;
end;
$$;

create trigger audit_organizations after insert or update or delete on public.organizations
  for each row execute function private.audit_row();
create trigger audit_memberships after insert or update or delete on public.memberships
  for each row execute function private.audit_row();
create trigger audit_sponsorships after insert or update or delete on public.sponsorships
  for each row execute function private.audit_row();
create trigger audit_deal_values after insert or update or delete on public.deal_values
  for each row execute function private.audit_row();
create trigger audit_social_accounts after insert or update or delete on public.social_accounts
  for each row execute function private.audit_row();
create trigger audit_subscriptions after insert or update or delete on public.subscriptions
  for each row execute function private.audit_row();
create trigger audit_methodology_versions after insert or update or delete on public.methodology_versions
  for each row execute function private.audit_row();
create trigger audit_cpm_versions after insert or update or delete on public.cpm_versions
  for each row execute function private.audit_row();
create trigger audit_cpm_benchmarks after insert or update or delete on public.cpm_benchmarks
  for each row execute function private.audit_row();
create trigger audit_detection_review after update of review_status on public.detections
  for each row execute function private.audit_row();
