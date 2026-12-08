# Football Exposure App

Platform pengukur exposure dan nilai media sponsor di sepak bola Indonesia dari data media sosial publik. Detail produk ada di PRD (draft v0.1, 8 Des 2026, nama kerja awal: Sponsor Valuation App).

Status: **build step 1 selesai**: skema database, RLS multi-tenant, dan seed.

## Struktur

```
supabase/
  migrations/   skema, RLS, nilai kontrak terenkripsi + audit
  seed.sql      18 klub Super League 2025/26, Timnas, brand, sponsorship, akun sosial awal
  tests/        tes pgTAP (skema, seed, RLS)
scripts/
  db-test-local.sh     jalankan migrasi + seed + tes tanpa Docker
  supabase-stubs.sql   stub auth/vault/role khusus tes lokal
ops/
  social_accounts_checklist.csv   daftar akun resmi yang harus diverifikasi tim ops
```

Folder `apps/web`, `services/pipeline`, dan `packages/shared` menyusul di step berikutnya.

## Setup lokal (dengan Docker)

```bash
npx supabase init        # sekali, bikin supabase/config.toml
npx supabase start
npx supabase db reset    # migrasi + seed
npx supabase test db     # tes RLS
```

## Tes tanpa Docker

Butuh Postgres 15+ dan pgTAP (`apt-get install postgresql postgresql-16-pgtap`).

```bash
npm run db:test
```

## Setup project Supabase hosted

1. `npx supabase link --project-ref <ref>` lalu `npx supabase db push`.
2. Bikin kunci enkripsi nilai kontrak sekali di SQL editor:
   ```sql
   select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'deal_values_key');
   ```
   Jangan pernah rotasi kunci ini tanpa re-enkripsi data lama.
3. Seed di hosted: jalankan isi `supabase/seed.sql` di SQL editor (blok Vault di atasnya otomatis dilewati kalau kunci sudah ada).
4. Setelah sign up, jadikan diri sendiri owner tim internal:
   ```sql
   insert into public.memberships (user_id, org_id, role)
   select '<user-id>', id, 'owner' from public.organizations where slug = 'internal-ops';
   ```

## Model akses (ringkas)

| Data | Siapa yang bisa lihat |
|---|---|
| Katalog (cabang, kompetisi, klub, brand) | Semua user login |
| Data exposure publik (post, metrik estimated, deteksi yang lolos review, valuasi estimated) | Org dengan langganan aktif + internal |
| Data actual akun terhubung (impresi asli, demografi) | Org pemilik akun saja, kecuali `share_insights = true` |
| Sponsorship `client_input` | Org yang menginput + internal |
| Nilai kontrak (`deal_values`) | Anggota org pemilik saja, lewat RPC. Internal pun tidak bisa |
| Metodologi dan CPM yang sudah publish | Publik (termasuk anon) |
| Antrean review deteksi, audit log | Internal |

Worker pipeline pakai `service_role` (bypass RLS) dan wajib cuma memproses akun sosial yang `verified`.

## Catatan data seed

Semua data seed perlu dicek tim ops sebelum dipakai di laporan atau konten publik:
- Daftar 18 klub adalah Super League **2025/26**. Peserta 2026/27 belum dimasukkan.
- Stadion dan kapasitas dikosongkan. `home_city` kosong untuk klub yang belum pasti.
- Handle akun sosial ditulis dari ingatan dan berstatus `unverified`. Lengkapi lewat `ops/social_accounts_checklist.csv`.
- Brand dan sponsorship diambil dari riset di PRD, semua `unverified`, musim banyak yang belum pasti.
- Tabel CPM sengaja kosong (PRD pertanyaan terbuka no. 1). Bobot QI `v0.1-draft` cuma usulan awal.
