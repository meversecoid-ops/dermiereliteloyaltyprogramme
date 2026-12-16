# Dermière Circle

Portal member **Glowvers** dan dashboard internal **Dermière Lite Aesthetic Clinic – Gading Serpong**. Pasien dan staf masuk lewat satu alamat yang sama. Setelah login, setiap orang otomatis diarahkan sesuai role-nya.

| Role | Yang terlihat |
|---|---|
| Pasien | Beranda, Saldo Glowvers, Circle tier, Katalog reward, Riwayat & klaim, Referral & T&C |
| Front desk | Cari member, Input transaksi, Proses klaim, Refund & koreksi, Audit log |
| Dokter | Approval dokter |
| Finance / Operations | Audit log, KPI bulanan, Cost ratio monitor, Simulasi finansial, Costing katalog, Pilot 90 hari |
| CEO / Admin | Semua menu, termasuk approval koreksi poin dan CEO approval checklist |

## Isi repository

| File | Fungsi |
|---|---|
| `index.html` | Seluruh website dalam satu file. Bagian **PENGATURAN** ada di paling atas. |
| `setup-database.sql` | Seluruh database Supabase: tabel, aturan program, keamanan (RLS), data awal, dan alat admin. |

Semua aturan program dijalankan di database: earning Rp75.000, carry-over, expiry 12 bulan, tier, saldo, kuota, approval dokter, approval koreksi, dan batas actual cost 50%. Mengubah `index.html` tidak bisa melewati aturan tersebut. Pasien hanya bisa melihat datanya sendiri, dan actual cost hanya terlihat oleh Finance dan CEO.

---

## Setup (tanpa instalasi apa pun)

### 1. Supabase
1. Buka https://supabase.com, klik **New project**, dan pilih region **Southeast Asia (Singapore)**.
2. Buka **SQL Editor → New query**, tempel **seluruh isi** `setup-database.sql`, lalu klik **Run**. File ini aman dijalankan ulang.
3. Buka **Authentication → Sign In / Providers**, lalu matikan **Allow new users to sign up**. Dengan begitu hanya admin yang bisa membuat akun.

### 2. Isi pengaturan di `index.html`
1. Di Supabase, buka **Project Settings → API Keys**.
2. Salin **Project URL** dan **Publishable key** (`sb_publishable_...`).
3. Tempel ke bagian **PENGATURAN** di paling atas `index.html`, pada `supabaseUrl` dan `supabaseKey`.

Publishable key aman di-upload ke GitHub. **Jangan** pernah menaruh *Secret key* (`sb_secret_...`) di file ini.

### 3. Buat akun
Setiap akun dibuat dengan dua langkah:

1. **Authentication → Users → Add user → Create new user.** Isi email dan password, lalu centang **Auto Confirm User**.
   - Kalau ingin login cukup dengan username, pakai email berbentuk `username@circle.dermiere.local`. Contoh: `fd.rina@circle.dermiere.local` → login dengan `fd.rina`.
   - Staf juga boleh memakai email kantor asli dan login dengan email tersebut.
2. **SQL Editor:** daftarkan akun tersebut ke Dermière Circle:
   ```sql
   -- staf
   select daftarkan_akun('fd.rina@circle.dermiere.local', 'fd.rina', 'Rina Kartika', 'frontdesk');
   -- pasien (data member + kode referral dibuat otomatis)
   select daftarkan_akun('dewi.k@circle.dermiere.local', 'dewi.k', 'Dewi Kartika', 'pasien', '0812xxxxxxx');
   ```
   Pilihan role: `pasien`, `frontdesk`, `dokter`, `finance`, `ceo`.

**Data demo untuk uji coba** (sama seperti prototype):
1. Buat 8 akun dengan langkah 1 di atas, memakai email `<nama>@circle.dermiere.local`:
   - Pasien: `anisa`, `budi`, `clara`, `dimas`, password `glow12345`
   - Staf: `fd.rina`, `dr.maya`, `fin.dewi`, password `staff12345`
   - CEO: `ceo`, password `admin12345`
2. Jalankan `select isi_data_demo();` di SQL Editor.

Perintah ini mendaftarkan kedelapan akun dan membuat riwayat transaksi serta klaim contoh. Password di atas sama dengan tombol akun demo di halaman login.

### 4. GitHub & publikasi
1. Buat repository di GitHub, misalnya `dermiere-circle`. Disarankan **Private**.
2. Klik **Add file → Upload files**, lalu upload `index.html`, `setup-database.sql`, dan `README.md`.
3. Publikasikan dengan salah satu cara berikut:
   - **Vercel** (disarankan; bisa dari repo private): *Add New → Project → Import* repository, Framework **Other**, lalu **Deploy**.
   - **Netlify**: *Add new site → Import from GitHub*. Kosongkan build command, isi publish directory dengan `/`.
   - **GitHub Pages**: *Settings → Pages → Deploy from a branch → main / root*. Di akun GitHub Free, ini hanya bisa untuk repository **public**.
4. Pasang domain sendiri, misalnya `circle.dermierelite.com`, di Vercel atau Netlify. Lalu isi alamat yang sama di Supabase **Authentication → URL Configuration → Site URL**.

Setiap kali `index.html` di GitHub diubah, website ter-update otomatis.

---

## Operasional

- **Lupa password:** Supabase → Authentication → Users → pilih user → ubah password. Akun dengan domain `circle.dermiere.local` tidak bisa menerima email reset, jadi password diatur oleh admin.
- **KPI historis:** isi tabel `kpi_baseline` per bulan (tanggal 1). Angka dari transaksi dan klaim di sistem otomatis ditambahkan di atasnya.
- **Reserve** (referral, service recovery): sementara diisi per bulan di kolom `reserve` tabel `kpi_baseline`.
- **Tier tahun baru:** dihitung otomatis dari transaksi tahun berjalan. Saldo Glowvers tetap berlaku sampai tanggal expiry masing-masing.

## Sebelum dipakai pasien sungguhan

- [ ] Hapus data KPI contoh: `delete from public.kpi_baseline where is_sample;`
- [ ] Hapus member demo: `delete from public.members where id in ('DC-0127','DC-0208','DC-0033','DC-0311');`. Setelah itu hapus 8 akun demo di Authentication → Users.
- [ ] Ubah `demoAccounts` di `index.html` menjadi `demoAccounts: []`.
- [ ] Minta Finance mengisi actual cost setiap item di **Costing katalog**. Item berstatus Draft tidak tampil sebagai reward resmi.
- [ ] Pastikan setiap staf punya akun sendiri. Jangan berbagi akun, supaya audit log tetap bermakna.
- [ ] Siapkan T&C program dan persetujuan pasien atas data pribadi (UU PDP). Konsultasikan dengan pihak legal klinik.
- [ ] Aktifkan backup database. Cek opsi yang tersedia di paket Supabase Anda.
