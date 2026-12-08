# Football Exposure App: catatan buat AI yang bantu ngoding

Platform valuasi exposure sponsor sepak bola Indonesia dari data sosial media. Pemilik: Aldi (@BisnisBola). Diskusi dan komentar kode boleh Bahasa Indonesia santai, tapi **seluruh UI, laporan PDF, dan teks yang dilihat klien wajib Bahasa Inggris**, lewat i18n (jangan hardcode string UI).

## Perintah
- `npm run db:test` migrasi + seed + tes pgTAP di Postgres sementara (tanpa Docker). Wajib lulus sebelum commit.
- Dengan Docker: `npx supabase db reset` lalu `npx supabase test db`.

## Arsitektur
- Supabase (Postgres + Auth + RLS + Storage). Next.js di `apps/web`, worker pipeline di `services/pipeline`, tipe dan config metodologi di `packages/shared` (menyusul).
- Migrasi baru = file baru di `supabase/migrations/`, jangan edit migrasi yang sudah di-push.
- Helper RLS ada di schema `private` (security definer, `search_path = ''`). Schema itu tidak diekspos API.
- Tabel baru di `public` otomatis harus punya RLS + policy + tes di `supabase/tests/`.

## Aturan data (wajib)
- Nilai kontrak cuma boleh lewat RPC `upsert_deal_value` / `list_deal_values` / `delete_deal_value`. Tabel `deal_values` tidak boleh punya policy SELECT atau grant ke `authenticated`. Tim internal juga tidak boleh lihat.
- Data `actual` dari akun terhubung cuma untuk org pemilik, kecuali `share_insights`.
- Setiap angka estimasi harus bisa dilabeli "Estimated" di UI dan PDF.
- Valuasi selalu menyimpan `methodology_version`. Ubah bobot QI atau CPM = bikin versi baru, jangan update versi lama.
- Pipeline ingestion cuma memproses akun `verification_status = 'verified'`.
- Ambil data sosial lewat API resmi atau penyedia berlisensi. Jangan bikin scraper.
- Jangan mengarang data pasar (CPM, nilai kontrak, handle akun, susunan sponsor). Kalau belum ada sumber, kosongkan atau tandai unverified.
