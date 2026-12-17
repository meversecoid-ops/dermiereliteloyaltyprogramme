# Dermière Circle · v2

Portal member **Glowvers** dan dashboard internal **Dermière Lite Aesthetic Clinic – Gading Serpong**. Pasien dan tim klinik masuk lewat satu alamat yang sama.

## Perubahan v2

- **Skema GV baru.** Pasien mendapat GV sebesar **2% dari nilai transaksi**, dengan 1 GV = Rp1. Contoh: belanja Rp1.000.000 → 20.000 GV. Tidak ada lagi "sisa rupiah dibawa".
- **Nomor invoice wajib dan unik.** Satu nomor invoice hanya bisa dikonversi menjadi GV satu kali. Duplikat otomatis ditolak, termasuk kalau formatnya berbeda (`INV-001` dianggap sama dengan `inv 001`).
- **Upload invoice.** Front desk bisa melampirkan foto/PDF invoice saat input transaksi. Pasien juga bisa mengunggah invoice sendiri (opsional). Invoice dari pasien masuk ke menu **Verifikasi invoice**, dan GV baru masuk setelah front desk menyetujuinya.
- **Patient journey** (CEO & Marketing). Menampilkan jumlah kunjungan treatment per periode, kapan terakhir datang, berapa hari tidak kembali, jarak rata-rata antar kunjungan, dan status (Aktif, Perlu follow-up, Tidak aktif).
- **Katalog bisa ditambah dan diubah** oleh Finance/CEO di menu **Katalog & costing**. Reward baru berstatus Draft sampai actual cost disetujui.
- **Login pasien dengan Nomor HP + PIN 6 digit**, tanpa email. Front desk mendaftarkan pasien dan mengatur ulang PIN dari menu **Cari member**.
- **Sapaan personal:** "Selamat datang, (nama pasien)".
- **Role baru: Marketing.** Hanya bisa membuka Patient journey.

| Role | Menu |
|---|---|
| Pasien | Beranda, Saldo Glowvers, Circle tier, Katalog reward, Riwayat & klaim, **Upload invoice**, Referral & T&C |
| Front desk | Cari member (+ daftar pasien, atur ulang PIN), Input transaksi, **Verifikasi invoice**, Proses klaim, Refund & koreksi, Audit log |
| Dokter | Approval dokter |
| Finance | Audit log, KPI, Cost ratio, Simulasi, **Katalog & costing**, Pilot 90 hari |
| Marketing | **Patient journey** |
| CEO / Admin | Semua menu |

---

## Upgrade dari v1 (project Supabase yang sudah berjalan)

1. **SQL Editor → New query.** Tempel seluruh isi `setup-database.sql` yang baru, lalu klik **Run**.
   - Database lama otomatis di-upgrade. Saldo GV lama dikonversi dengan nilai yang sama (1 GV lama senilai Rp1.500 = 1.500 GV baru).
   - Folder penyimpanan invoice (`invoices`) juga dibuat otomatis.
2. Untuk data demo baru, jalankan:
   ```sql
   select isi_data_demo(true);
   ```
   Perintah ini otomatis membuat akun demo yang belum ada, lalu membuat ulang transaksi demo dengan skema GV 2%.
3. Ganti `index.html` di GitHub dengan versi baru. URL dan key Supabase sudah terisi.

## Setup baru (project Supabase kosong)

1. Jalankan `setup-database.sql` di SQL Editor.
2. Matikan pendaftaran mandiri: **Authentication → Sign In / Providers → Allow new users to sign up = off**. Provider **Email** tetap aktif.
3. Isi `supabaseUrl` dan `supabaseKey` di bagian **PENGATURAN** paling atas `index.html`.
4. Upload `index.html` ke GitHub dan aktifkan GitHub Pages (atau Vercel/Netlify).

## Akun

**Staf:** dibuat lewat SQL Editor, tanpa perlu langkah di Authentication → Users:
```sql
select buat_akun_staf('mkt.sari', 'PasswordKuat123', 'Sari Wulandari', 'marketing');
-- role: frontdesk | dokter | finance | marketing | ceo
-- opsional parameter ke-5: email kantor asli
```

**Pasien:** front desk membuka **Cari member → Daftarkan pasien baru**, lalu mengisi nama, nomor HP, dan PIN awal 6 digit. Pasien login di website dengan **nomor HP + PIN**. Kalau pasien lupa PIN, buka **Cari member → pilih pasien → Atur ulang PIN**.

**Demo** (setelah `select isi_data_demo(true);`):

| Akun | Login | Password / PIN |
|---|---|---|
| Anisa (Sapphire) | 0812-8800-1271 | 123456 |
| Budi (Pearl) | 0813-2208-0412 | 123456 |
| Clara (Privé) | 0811-3300-7788 | 123456 |
| Dimas (Entry) | 0857-3110-2290 | 123456 |
| Front desk / Dokter / Finance / Marketing | fd.rina / dr.maya / fin.dewi / mkt.sari | staff12345 |
| CEO | ceo | password yang sudah Anda buat (akun baru: admin12345) |

Ada juga tiga member tanpa akun login (Eka, Fajar, Gita) sebagai contoh di Patient journey.

## Sebelum dipakai pasien sungguhan

- [ ] Ubah `demoAccounts` di `index.html` menjadi `demoAccounts: []`.
- [ ] Hapus data KPI contoh: `delete from public.kpi_baseline where is_sample;`
- [ ] Hapus member demo: `delete from public.members where id in ('DC-0127','DC-0208','DC-0033','DC-0311','DC-0402','DC-0415','DC-0420');`. Setelah itu hapus akun demo di Authentication → Users.
- [ ] Minta Finance menyetujui actual cost semua reward di **Katalog & costing**.
- [ ] Setiap staf memakai akun sendiri.
- [ ] Siapkan T&C dan persetujuan data pasien (UU PDP), termasuk untuk foto invoice yang diunggah.
- [ ] Aktifkan backup database.

## Catatan teknis

- Foto/PDF invoice disimpan **privat** di Supabase Storage (bucket `invoices`, maksimal 5 MB, format JPG/PNG/WebP/HEIC/PDF). Pasien hanya bisa membuka file miliknya sendiri. Front desk, Finance, dan CEO bisa membuka semua file.
- Kunjungan di Patient journey dihitung dari transaksi berkategori **Treatment**. Pembelian produk tidak dihitung sebagai kunjungan.
- Akun pasien dan staf dibuat langsung di database Supabase. Kalau suatu saat pembuatan akun gagal, gunakan cara cadangan: buat user di **Authentication → Users → Add user** (centang Auto Confirm), lalu jalankan `select daftarkan_akun('email', 'username', 'Nama', 'role', 'nomor HP');`.
