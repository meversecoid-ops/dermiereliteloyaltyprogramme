-- =====================================================================
--  DERMIÈRE CIRCLE · SETUP DATABASE v2 (Supabase)
--  Cara pakai: Supabase → SQL Editor → New query → tempel SELURUH isi file ini → Run.
--  Aman dijalankan ulang, dan otomatis meng-upgrade database v1 (GV lama → GV 2%).
-- =====================================================================

-- =====================================================================
-- Dermière Circle · 01 · Struktur tabel (v2)
-- v2: GV = 2% dari transaksi (1 GV = Rp1), nomor invoice unik, upload invoice pasien,
--     role marketing, patient journey, katalog bisa ditambah manual, login pasien via nomor HP.
-- =====================================================================

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

-- Normalisasi nomor HP Indonesia → 62xxxxxxxxxx
create or replace function public.norm_phone(p text) returns text
language sql immutable as $$
  select case when d = '' then null
              when d like '62%' then d
              when d like '0%'  then '62' || substr(d, 2)
              when d like '8%'  then '62' || d
              else d end
  from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) x
$$;

-- Normalisasi nomor invoice: huruf besar, tanpa spasi/tanda baca ("inv-001" = "INV 001")
create or replace function public.norm_invoice(p text) returns text
language sql immutable as $$
  select nullif(upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')), '')
$$;

create table if not exists public.app_meta (key text primary key, value text, at timestamptz default now());

create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  username    text unique not null,
  full_name   text not null,
  role        text not null,
  member_id   text unique,
  created_at  timestamptz not null default now()
);
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('pasien','frontdesk','dokter','finance','marketing','ceo'));

create table if not exists public.members (
  id          text primary key,
  full_name   text not null,
  phone       text,
  ref_code    text unique,
  carry       integer not null default 0,   -- tidak dipakai lagi sejak v2
  created_at  timestamptz not null default now()
);
alter table public.members drop constraint if exists members_carry_check;
alter table public.members add column if not exists phone_norm text generated always as (public.norm_phone(phone)) stored;
create unique index if not exists members_phone_norm on public.members(phone_norm) where phone_norm is not null;

do $$ begin
  alter table public.profiles add constraint profiles_member_fk
    foreign key (member_id) references public.members(id) on delete set null;
exception when duplicate_object then null; end $$;

create table if not exists public.catalogue (
  id            text primary key,
  tier          smallint not null check (tier between 0 and 4),
  name          text not null,
  description   text,
  pts           integer not null check (pts >= 0),               -- GV yang dibutuhkan (1 GV = Rp1)
  quota         integer not null default 0 check (quota >= 0),
  needs_doctor  boolean not null default false,
  status        text not null default 'Draft' check (status in ('Draft','Approved')),
  actual_cost   integer check (actual_cost >= 0),
  frozen        boolean not null default false,
  sort          smallint not null default 0
);
alter table public.catalogue add column if not exists active boolean not null default true;

create table if not exists public.transactions (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  tx_date      date not null default current_date,
  amount       bigint not null,
  description  text not null,
  pts          integer not null default 0,
  kind         text not null default 'sale' check (kind in ('sale','refund')),
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now()
);
alter table public.transactions add column if not exists invoice_no text;
alter table public.transactions add column if not exists invoice_norm text generated always as (public.norm_invoice(invoice_no)) stored;
alter table public.transactions add column if not exists category text not null default 'treatment';
alter table public.transactions add column if not exists file_path text;
alter table public.transactions add column if not exists source text not null default 'staf';
alter table public.transactions drop constraint if exists transactions_category_check;
alter table public.transactions add constraint transactions_category_check check (category in ('treatment','produk'));
create index if not exists transactions_member_date on public.transactions(member_id, tx_date);
create unique index if not exists transactions_invoice_unique on public.transactions(invoice_norm) where invoice_norm is not null;

create table if not exists public.glowvers_lots (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  earned_on    date not null default current_date,
  description  text,
  pts          integer not null check (pts > 0),
  remaining    integer not null check (remaining >= 0),
  expires_on   date generated always as ((earned_on + interval '12 months')::date) stored
);
create index if not exists lots_member on public.glowvers_lots(member_id, earned_on);

create table if not exists public.ledger (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  entry_date   date not null default current_date,
  description  text not null,
  pts          integer not null,
  kind         text not null check (kind in ('earn','redeem','adjust')),
  created_at   timestamptz not null default now()
);
create index if not exists ledger_member on public.ledger(member_id, entry_date);

create table if not exists public.claims (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  item_id      text not null references public.catalogue(id),
  claim_date   date not null default current_date,
  status       text not null default 'Diajukan'
               check (status in ('Diajukan','Menunggu dokter','Disetujui','Dipakai','Ditolak')),
  cost         integer,
  approved_on  date,
  decided_by   uuid references public.profiles(id),
  doctor_id    uuid references public.profiles(id),
  note         text,
  created_at   timestamptz not null default now()
);
create index if not exists claims_member on public.claims(member_id);
create index if not exists claims_item_date on public.claims(item_id, claim_date);

-- Invoice yang diunggah pasien (menunggu verifikasi front desk)
create table if not exists public.invoice_submissions (
  id             bigserial primary key,
  member_id      text not null references public.members(id) on delete cascade,
  invoice_no     text not null,
  invoice_norm   text generated always as (public.norm_invoice(invoice_no)) stored,
  amount         bigint not null check (amount > 0),
  tx_date        date not null,
  category       text not null default 'treatment' check (category in ('treatment','produk')),
  description    text,
  file_path      text not null,
  status         text not null default 'Menunggu' check (status in ('Menunggu','Diterima','Ditolak')),
  note           text,
  reviewed_by    uuid references public.profiles(id),
  reviewed_at    timestamptz,
  transaction_id bigint references public.transactions(id) on delete set null,
  created_at     timestamptz not null default now()
);
create unique index if not exists submissions_invoice_active on public.invoice_submissions(invoice_norm)
  where status in ('Menunggu','Diterima');

create table if not exists public.corrections (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  kind         text not null check (kind in ('refund','plus','minus')),
  value        bigint not null check (value > 0),
  reason       text not null check (length(reason) >= 10),
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  status       text not null default 'Menunggu' check (status in ('Menunggu','Disetujui','Ditolak')),
  approved_by  uuid references public.profiles(id),
  approved_at  timestamptz
);

create table if not exists public.audit_log (
  id          bigserial primary key,
  at          timestamptz not null default now(),
  actor       uuid,
  actor_name  text,
  actor_role  text,
  action      text not null,
  detail      text
);
create index if not exists audit_at on public.audit_log(at desc);

create table if not exists public.pilot_phases (
  id        smallint primary key,
  label     text not null,
  activity  text not null,
  output    text not null,
  status    smallint not null default 0 check (status between 0 and 2)
);

create table if not exists public.ceo_approvals (
  area        text primary key,
  title       text not null,
  description text not null,
  status      text check (status in ('ok','rev')),
  note        text,
  decided_by  text,
  decided_at  timestamptz
);

create table if not exists public.kpi_baseline (
  month           date primary key,
  revenue         bigint  not null default 0,
  issued          bigint  not null default 0,
  redeemed        bigint  not null default 0,
  cost            bigint  not null default 0,
  reserve         bigint  not null default 0,
  outstanding     bigint  not null default 0,
  active_members  integer not null default 0,
  repeat_rate     numeric not null default 0,
  is_sample       boolean not null default true
);
alter table public.kpi_baseline alter column issued type bigint, alter column redeemed type bigint, alter column outstanding type bigint;

-- ---------------------------------------------------------------------
-- Migrasi v1 → v2 (sekali saja): 1 GV lama (nilai Rp1.500) = 1.500 GV baru (Rp1)
-- ---------------------------------------------------------------------
do $$ begin
  if not exists (select 1 from public.app_meta where key = 'gv_v2') then
    update public.catalogue     set pts = pts * 1500 where pts > 0;
    update public.glowvers_lots set pts = pts * 1500, remaining = remaining * 1500;
    update public.ledger        set pts = pts * 1500;
    update public.transactions  set pts = pts * 1500;
    update public.corrections   set value = value * 1500 where kind in ('plus','minus');
    update public.kpi_baseline  set issued = (revenue * 0.02)::bigint, redeemed = redeemed * 1500, outstanding = outstanding * 1500;
    update public.members       set carry = 0;
    insert into public.app_meta(key, value) values ('gv_v2', 'GV 2%, 1 GV = Rp1');
  end if;
end $$;

-- =====================================================================
-- Dermière Circle · 02 · Fungsi & aturan bisnis (v2)
-- Semua perubahan data dilakukan lewat fungsi ini (bukan langsung ke tabel),
-- sehingga aturan tier, saldo, kuota, dan approval tidak bisa diakali dari browser.
-- =====================================================================

drop function if exists public.record_transaction(text, bigint, text);
drop function if exists public.kpi_series(int);
drop function if exists public.get_catalogue();

-- ---------- Helper identitas ----------
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid()
$$;

create or replace function public.my_member() returns text
language sql stable security definer set search_path = public as $$
  select member_id from public.profiles where id = auth.uid()
$$;

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('frontdesk','dokter','finance','ceo'), false)
$$;

create or replace function public._require(roles text[]) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if public.my_role() is null or not (public.my_role() = any(roles)) then
    raise exception 'Akses ditolak untuk role ini' using errcode = '42501';
  end if;
end $$;

create or replace function public._audit(p_action text, p_detail text) returns void
language sql security definer set search_path = public as $$
  insert into public.audit_log(actor, actor_name, actor_role, action, detail)
  select auth.uid(), coalesce(p.username, '-'), coalesce(p.role, '-'), p_action, p_detail
  from (select 1) x left join public.profiles p on p.id = auth.uid();
$$;

-- ---------- Rumus program ----------
create or replace function public.tier_of(spend bigint) returns smallint
language sql immutable as $$
  select case when spend > 20000000 then 4
              when spend > 12500000 then 3
              when spend >  7500000 then 2
              when spend >  3500000 then 1
              else 0 end::smallint
$$;

create or replace function public.tier_name(t smallint) returns text
language sql immutable as $$
  select (array['Entry','Pearl','Sapphire','Diamond','Privé'])[t + 1]
$$;

-- Eligible spend tahun kalender berjalan (refund mengurangi)
create or replace function public.spend_ytd(m text) returns bigint
language sql stable security definer set search_path = public as $$
  select greatest(coalesce(sum(amount), 0), 0)::bigint from public.transactions
  where member_id = m and tx_date >= date_trunc('year', current_date)::date
$$;

create or replace function public.available_pts(m text) returns integer
language sql stable security definer set search_path = public as $$
  select coalesce(sum(remaining), 0)::int from public.glowvers_lots
  where member_id = m and remaining > 0 and expires_on > current_date
$$;

create or replace function public.pending_pts(m text) returns integer
language sql stable security definer set search_path = public as $$
  select coalesce(sum(c.pts), 0)::int from public.claims k join public.catalogue c on c.id = k.item_id
  where k.member_id = m and k.status in ('Diajukan','Menunggu dokter')
$$;

create or replace function public.used_this_month(p_item text) returns integer
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.claims
  where item_id = p_item and status <> 'Ditolak'
    and claim_date >= date_trunc('month', current_date)::date
$$;

-- Potong Glowvers dari lot paling lama (FIFO), hanya lot yang belum expired
create or replace function public._consume(m text, p_pts integer) returns integer
language plpgsql security definer set search_path = public as $$
declare need int := p_pts; l record; take int;
begin
  if need <= 0 then return 0; end if;
  for l in select id, remaining from public.glowvers_lots
           where member_id = m and remaining > 0 and expires_on > current_date
           order by earned_on, id for update loop
    take := least(l.remaining, need);
    update public.glowvers_lots set remaining = remaining - take where id = l.id;
    need := need - take;
    exit when need = 0;
  end loop;
  return p_pts - need;
end $$;

-- ---------- Data untuk layar ----------
-- Spend per member: pasien hanya melihat miliknya, staf melihat semua
create or replace function public.member_spend()
returns table(member_id text, spend bigint)
language sql stable security definer set search_path = public as $$
  select m.id, public.spend_ytd(m.id) from public.members m
  where public.is_staff() or m.id = public.my_member()
$$;

-- Katalog: actual cost hanya untuk Finance & CEO; reward nonaktif hanya terlihat oleh Finance & CEO
create or replace function public.get_catalogue()
returns table(id text, tier smallint, name text, description text, pts int, quota int,
              needs_doctor boolean, status text, frozen boolean, actual_cost int, used int, sort smallint, active boolean)
language sql stable security definer set search_path = public as $$
  select c.id, c.tier, c.name, c.description, c.pts, c.quota, c.needs_doctor, c.status, c.frozen,
         case when public.my_role() in ('finance','ceo') then c.actual_cost end,
         public.used_this_month(c.id), c.sort, c.active
  from public.catalogue c
  where auth.uid() is not null and (c.active or public.my_role() in ('finance','ceo'))
  order by c.sort, c.tier, c.pts
$$;

-- ---------- Transaksi ----------
-- Cek apakah nomor invoice sudah pernah dipakai (transaksi atau pengajuan pasien yang masih aktif)
create or replace function public._invoice_used(p_norm text, p_except_sub bigint default null) returns text
language sql stable security definer set search_path = public as $$
  select case
    when exists (select 1 from public.transactions where invoice_norm = p_norm) then 'transaksi'
    when exists (select 1 from public.invoice_submissions where invoice_norm = p_norm
                 and status in ('Menunggu','Diterima') and id is distinct from p_except_sub) then 'pengajuan'
  end
$$;

-- Mencatat transaksi + menerbitkan GV (2% dari nilai transaksi, dibulatkan ke bawah)
create or replace function public._earn(m text, p_amount bigint, p_desc text, p_invoice text, p_cat text,
                                        p_file text, p_date date, p_src text)
returns json language plpgsql security definer set search_path = public as $$
declare mname text; earned int; t0 smallint; t1 smallint; txid bigint;
begin
  select full_name into mname from public.members where id = m for update;
  if mname is null then raise exception 'Member tidak ditemukan'; end if;
  t0 := public.tier_of(public.spend_ytd(m));
  earned := floor(p_amount * 0.02)::int;
  insert into public.transactions(member_id, tx_date, amount, description, pts, created_by, invoice_no, category, file_path, source)
    values (m, p_date, p_amount, left(p_desc, 80), earned, auth.uid(), trim(p_invoice), coalesce(p_cat, 'treatment'), p_file, p_src)
    returning id into txid;
  if earned > 0 then
    insert into public.glowvers_lots(member_id, earned_on, description, pts, remaining) values (m, p_date, left(p_desc, 80), earned, earned);
  end if;
  insert into public.ledger(member_id, entry_date, description, pts, kind) values (m, p_date, 'Transaksi: ' || left(p_desc, 80), earned, 'earn');
  t1 := public.tier_of(public.spend_ytd(m));
  perform public._audit('Input transaksi', format('%s · %s · Rp%s · +%s GV', mname, trim(p_invoice), p_amount, earned));
  return json_build_object('pts', earned, 'tx_id', txid, 'tier_before', public.tier_name(t0), 'tier_after', public.tier_name(t1));
end $$;

-- Input transaksi oleh front desk (nomor invoice wajib & unik)
create or replace function public.record_transaction(p_member text, p_amount bigint, p_desc text, p_invoice text,
                                                     p_category text default 'treatment', p_file text default null)
returns json language plpgsql security definer set search_path = public as $$
declare used text;
begin
  perform public._require(array['frontdesk','ceo']);
  if p_amount is null or p_amount < 1000 then raise exception 'Nilai transaksi tidak valid'; end if;
  if coalesce(trim(p_desc), '') = '' then raise exception 'Keterangan wajib diisi'; end if;
  if public.norm_invoice(p_invoice) is null then raise exception 'Nomor invoice wajib diisi'; end if;
  used := public._invoice_used(public.norm_invoice(p_invoice));
  if used = 'transaksi' then raise exception 'Nomor invoice % sudah tercatat. Invoice yang sama tidak bisa dikonversi dua kali.', trim(p_invoice); end if;
  if used = 'pengajuan' then raise exception 'Nomor invoice % sudah diunggah pasien. Proses lewat menu Verifikasi invoice.', trim(p_invoice); end if;
  return public._earn(p_member, p_amount, p_desc, p_invoice, p_category, p_file, current_date, 'staf');
end $$;

-- Pasien mengunggah invoice (opsional). Duplikat ditolak otomatis.
create or replace function public.submit_invoice(p_invoice text, p_amount bigint, p_date date, p_category text,
                                                 p_desc text, p_file text)
returns json language plpgsql security definer set search_path = public as $$
declare m text := public.my_member(); n text := public.norm_invoice(p_invoice);
begin
  perform public._require(array['pasien']);
  if m is null then raise exception 'Akun belum terhubung ke data member'; end if;
  if n is null then raise exception 'Nomor invoice wajib diisi'; end if;
  if p_amount is null or p_amount < 1000 then raise exception 'Nilai transaksi tidak valid'; end if;
  if p_date is null or p_date > current_date or p_date < current_date - 365 then
    raise exception 'Tanggal invoice harus dalam 12 bulan terakhir';
  end if;
  if p_file is null or split_part(p_file, '/', 1) <> m then raise exception 'Foto/file invoice wajib diunggah'; end if;
  if public._invoice_used(n) is not null then
    perform public._audit('Invoice ditolak otomatis', format('%s · duplikat nomor %s', m, trim(p_invoice)));
    return json_build_object('ok', false, 'message',
      format('Nomor invoice %s sudah pernah diunggah atau tercatat. Sistem menolak invoice duplikat.', trim(p_invoice)));
  end if;
  begin
    insert into public.invoice_submissions(member_id, invoice_no, amount, tx_date, category, description, file_path)
    values (m, trim(p_invoice), p_amount, p_date, coalesce(p_category, 'treatment'), left(coalesce(nullif(trim(p_desc), ''), 'Invoice ' || trim(p_invoice)), 80), p_file);
  exception when unique_violation then
    return json_build_object('ok', false, 'message', 'Nomor invoice ini sudah pernah diunggah. Sistem menolak invoice duplikat.');
  end;
  perform public._audit('Unggah invoice', format('%s · %s · Rp%s', m, trim(p_invoice), p_amount));
  return json_build_object('ok', true, 'message', 'Invoice terkirim. GV akan masuk setelah diverifikasi klinik.');
end $$;

-- Front desk memverifikasi invoice pasien
create or replace function public.review_invoice(p_id bigint, p_ok boolean, p_amount bigint default null, p_note text default null)
returns json language plpgsql security definer set search_path = public as $$
declare s public.invoice_submissions; r json; amt bigint;
begin
  perform public._require(array['frontdesk','ceo']);
  select * into s from public.invoice_submissions where id = p_id for update;
  if not found or s.status <> 'Menunggu' then raise exception 'Invoice ini sudah diproses'; end if;
  if not p_ok then
    if coalesce(trim(p_note), '') = '' then raise exception 'Isi alasan penolakan'; end if;
    update public.invoice_submissions set status = 'Ditolak', note = left(p_note, 200), reviewed_by = auth.uid(), reviewed_at = now() where id = p_id;
    perform public._audit('Tolak invoice', format('%s · %s · %s', s.member_id, s.invoice_no, p_note));
    return json_build_object('ok', true, 'status', 'Ditolak');
  end if;
  if public._invoice_used(s.invoice_norm, s.id) = 'transaksi' then
    update public.invoice_submissions set status = 'Ditolak', note = 'Nomor invoice sudah tercatat (duplikat)', reviewed_by = auth.uid(), reviewed_at = now() where id = p_id;
    perform public._audit('Tolak invoice', s.invoice_no || ' · duplikat');
    return json_build_object('ok', false, 'status', 'Ditolak', 'message', 'Nomor invoice sudah tercatat, pengajuan ditolak otomatis.');
  end if;
  amt := coalesce(p_amount, s.amount);
  if amt < 1000 then raise exception 'Nilai transaksi tidak valid'; end if;
  r := public._earn(s.member_id, amt, coalesce(s.description, 'Invoice ' || s.invoice_no), s.invoice_no, s.category, s.file_path, s.tx_date, 'pasien');
  update public.invoice_submissions set status = 'Diterima', amount = amt, note = nullif(left(coalesce(p_note, ''), 200), ''),
         reviewed_by = auth.uid(), reviewed_at = now(), transaction_id = (r->>'tx_id')::bigint where id = p_id;
  return json_build_object('ok', true, 'status', 'Diterima', 'pts', (r->>'pts')::int);
end $$;

-- ---------- Klaim ----------
create or replace function public.submit_claim(p_item text) returns bigint
language plpgsql security definer set search_path = public as $$
declare m text := public.my_member(); c public.catalogue; new_id bigint;
begin
  perform public._require(array['pasien']);
  if m is null then raise exception 'Akun belum terhubung ke data member'; end if;
  perform 1 from public.members where id = m for update;     -- cegah klaim ganda bersamaan
  select * into c from public.catalogue where id = p_item;
  if not found or c.status <> 'Approved' or not c.active then raise exception 'Reward belum tersedia'; end if;
  if c.frozen then raise exception 'Reward sedang ditutup sementara'; end if;
  if c.tier > public.tier_of(public.spend_ytd(m)) then raise exception 'Tier Anda belum membuka reward ini'; end if;
  if c.pts > public.available_pts(m) - public.pending_pts(m) then raise exception 'Saldo Glowvers tidak cukup'; end if;
  if public.used_this_month(c.id) >= c.quota then raise exception 'Kuota bulan ini sudah habis'; end if;
  if exists (select 1 from public.claims where member_id = m and item_id = c.id and status <> 'Ditolak'
             and claim_date >= date_trunc('month', current_date)::date) then
    raise exception 'Satu klaim per jenis reward per bulan';
  end if;
  insert into public.claims(member_id, item_id) values (m, c.id) returning id into new_id;
  perform public._audit('Ajukan klaim', format('%s (%s Glowvers)', c.name, c.pts));
  return new_id;
end $$;

create or replace function public._approve_claim(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare k public.claims; c public.catalogue; mname text;
begin
  select * into k from public.claims where id = p_id for update;
  select * into c from public.catalogue where id = k.item_id;
  perform 1 from public.members where id = k.member_id for update;
  if public.available_pts(k.member_id) < c.pts then raise exception 'Saldo Glowvers member tidak cukup'; end if;
  perform public._consume(k.member_id, c.pts);
  update public.claims set status = 'Disetujui', approved_on = current_date, decided_by = auth.uid(),
         cost = coalesce(c.actual_cost, (c.pts * 0.5)::int) where id = p_id;
  if c.pts > 0 then
    insert into public.ledger(member_id, description, pts, kind) values (k.member_id, 'Tukar: ' || c.name, -c.pts, 'redeem');
  end if;
  select full_name into mname from public.members where id = k.member_id;
  perform public._audit('Setujui klaim', format('%s · %s · -%s GV', mname, c.name, c.pts));
end $$;

-- p_action: 'approve' | 'reject' | 'used'
create or replace function public.process_claim(p_id bigint, p_action text) returns text
language plpgsql security definer set search_path = public as $$
declare k public.claims; c public.catalogue; mname text;
begin
  perform public._require(array['frontdesk','ceo']);
  select * into k from public.claims where id = p_id for update;
  if not found then raise exception 'Klaim tidak ditemukan'; end if;
  select * into c from public.catalogue where id = k.item_id;
  select full_name into mname from public.members where id = k.member_id;
  if p_action = 'approve' and k.status = 'Diajukan' then
    if c.needs_doctor then
      update public.claims set status = 'Menunggu dokter' where id = p_id;
      perform public._audit('Teruskan klaim ke dokter', mname || ' · ' || c.name);
      return 'Menunggu dokter';
    end if;
    perform public._approve_claim(p_id);
    return 'Disetujui';
  elsif p_action = 'reject' and k.status = 'Diajukan' then
    update public.claims set status = 'Ditolak', decided_by = auth.uid() where id = p_id;
    perform public._audit('Tolak klaim', mname || ' · ' || c.name);
    return 'Ditolak';
  elsif p_action = 'used' and k.status = 'Disetujui' then
    update public.claims set status = 'Dipakai' where id = p_id;
    perform public._audit('Reward dipakai', mname || ' · ' || c.name);
    return 'Dipakai';
  end if;
  raise exception 'Aksi tidak sesuai dengan status klaim (%).', k.status;
end $$;

create or replace function public.doctor_decide(p_id bigint, p_ok boolean, p_note text default null) returns text
language plpgsql security definer set search_path = public as $$
declare k public.claims; c public.catalogue; mname text;
begin
  perform public._require(array['dokter','ceo']);
  select * into k from public.claims where id = p_id for update;
  if not found or k.status <> 'Menunggu dokter' then raise exception 'Klaim tidak menunggu evaluasi dokter'; end if;
  select * into c from public.catalogue where id = k.item_id;
  select full_name into mname from public.members where id = k.member_id;
  update public.claims set doctor_id = auth.uid(), note = left(p_note, 200) where id = p_id;
  if p_ok then
    perform public._approve_claim(p_id);
    return 'Disetujui';
  end if;
  update public.claims set status = 'Ditolak', note = coalesce(left(p_note, 200), 'Tidak layak secara medis') where id = p_id;
  perform public._audit('Dokter menolak', mname || ' · ' || c.name);
  return 'Ditolak';
end $$;

-- ---------- Refund & koreksi ----------
create or replace function public.submit_correction(p_member text, p_kind text, p_value bigint, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare new_id bigint; mname text;
begin
  perform public._require(array['frontdesk','ceo']);
  select full_name into mname from public.members where id = p_member;
  if mname is null then raise exception 'Member tidak ditemukan'; end if;
  insert into public.corrections(member_id, kind, value, reason, created_by)
    values (p_member, p_kind, p_value, left(trim(p_reason), 200), auth.uid()) returning id into new_id;
  perform public._audit('Ajukan koreksi', format('%s · %s %s', mname, p_kind, p_value));
  return new_id;
end $$;

create or replace function public.decide_correction(p_id bigint, p_ok boolean) returns text
language plpgsql security definer set search_path = public as $$
declare k public.corrections; mname text; taken int;
begin
  perform public._require(array['ceo']);
  select * into k from public.corrections where id = p_id for update;
  if not found or k.status <> 'Menunggu' then raise exception 'Koreksi sudah diputuskan'; end if;
  select full_name into mname from public.members where id = k.member_id for update;
  if not p_ok then
    update public.corrections set status = 'Ditolak', approved_by = auth.uid(), approved_at = now() where id = p_id;
    perform public._audit('Tolak koreksi', format('%s · %s %s', mname, k.kind, k.value));
    return 'Ditolak';
  end if;
  if k.kind = 'refund' then
    insert into public.transactions(member_id, amount, description, kind, created_by)
      values (k.member_id, -k.value, 'Refund: ' || left(k.reason, 60), 'refund', auth.uid());
    taken := public._consume(k.member_id, floor(k.value * 0.02)::int);
    insert into public.ledger(member_id, description, pts, kind) values (k.member_id, 'Refund transaksi Rp' || k.value, -taken, 'adjust');
  elsif k.kind = 'plus' then
    insert into public.glowvers_lots(member_id, description, pts, remaining)
      values (k.member_id, 'Koreksi: ' || left(k.reason, 60), k.value, k.value);
    insert into public.ledger(member_id, description, pts, kind) values (k.member_id, 'Koreksi poin (+)', k.value, 'adjust');
  else
    taken := public._consume(k.member_id, k.value::int);
    insert into public.ledger(member_id, description, pts, kind) values (k.member_id, 'Koreksi poin (-)', -taken, 'adjust');
  end if;
  update public.corrections set status = 'Disetujui', approved_by = auth.uid(), approved_at = now() where id = p_id;
  perform public._audit('Setujui koreksi', format('%s · %s %s', mname, k.kind, k.value));
  return 'Disetujui';
end $$;

-- ---------- Katalog & kontrol biaya ----------
create or replace function public.approve_costing(p_item text, p_actual int, p_quota int) returns void
language plpgsql security definer set search_path = public as $$
declare c public.catalogue;
begin
  perform public._require(array['finance','ceo']);
  select * into c from public.catalogue where id = p_item for update;
  if not found then raise exception 'Item tidak ditemukan'; end if;
  if p_actual is null or p_actual < 0 then raise exception 'Isi actual cost'; end if;
  if c.pts > 0 and p_actual > c.pts * 0.5 then
    raise exception 'Actual cost melebihi 50%% nilai GV (maks Rp%)', (c.pts * 0.5)::bigint;
  end if;
  update public.catalogue set actual_cost = p_actual, quota = coalesce(nullif(p_quota, 0), quota), status = 'Approved' where id = p_item;
  perform public._audit('Setujui costing', format('%s · actual Rp%s · kuota %s', c.name, p_actual, coalesce(nullif(p_quota, 0), c.quota)));
end $$;

create or replace function public.set_item_draft(p_item text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require(array['finance','ceo']);
  update public.catalogue set status = 'Draft' where id = p_item;
  perform public._audit('Kembalikan ke draft', p_item);
end $$;

create or replace function public.set_freeze(p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require(array['finance','ceo']);
  if p_on then update public.catalogue set frozen = true where pts >= 150000;
  else update public.catalogue set frozen = false where frozen; end if;
  perform public._audit(case when p_on then 'Freeze reward' else 'Buka freeze' end,
                        case when p_on then 'Reward >= 150.000 GV ditutup sementara' else 'Reward dibuka kembali' end);
end $$;

-- Tambah reward baru (masuk sebagai Draft, Finance mengisi actual cost lalu menyetujui)
create or replace function public.add_reward(p_name text, p_desc text, p_tier smallint, p_pts int, p_quota int, p_doctor boolean)
returns text language plpgsql security definer set search_path = public as $$
declare nid text; nxt int;
begin
  perform public._require(array['finance','ceo']);
  if coalesce(trim(p_name), '') = '' then raise exception 'Nama reward wajib diisi'; end if;
  if p_tier not between 0 and 4 then raise exception 'Tier tidak valid'; end if;
  if p_pts is null or p_pts < 0 then raise exception 'GV tidak valid'; end if;
  select coalesce(max(nullif(regexp_replace(id, '\D', '', 'g'), '')::int), 0) + 1 into nxt from public.catalogue where id like 'R%';
  nid := 'R' || lpad(nxt::text, 3, '0');
  insert into public.catalogue(id, tier, name, description, pts, quota, needs_doctor, status, sort)
  values (nid, p_tier, trim(p_name), left(trim(coalesce(p_desc, '')), 200), p_pts, greatest(coalesce(p_quota, 0), 0), coalesce(p_doctor, false), 'Draft',
          (select coalesce(max(sort), 0) + 1 from public.catalogue));
  perform public._audit('Tambah reward', format('%s · %s · %s GV', nid, trim(p_name), p_pts));
  return nid;
end $$;

create or replace function public.update_reward(p_id text, p_name text, p_desc text, p_tier smallint, p_pts int, p_quota int, p_doctor boolean)
returns void language plpgsql security definer set search_path = public as $$
declare c public.catalogue;
begin
  perform public._require(array['finance','ceo']);
  select * into c from public.catalogue where id = p_id for update;
  if not found then raise exception 'Reward tidak ditemukan'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Nama reward wajib diisi'; end if;
  if p_tier not between 0 and 4 or p_pts is null or p_pts < 0 then raise exception 'Tier atau GV tidak valid'; end if;
  update public.catalogue set name = trim(p_name), description = left(trim(coalesce(p_desc, '')), 200), tier = p_tier, pts = p_pts,
         quota = greatest(coalesce(p_quota, 0), 0), needs_doctor = coalesce(p_doctor, false),
         status = case when p_pts <> c.pts then 'Draft' else c.status end
  where id = p_id;
  perform public._audit('Ubah reward', format('%s · %s · %s GV%s', p_id, trim(p_name), p_pts,
                        case when p_pts <> c.pts then ' (kembali ke Draft karena GV berubah)' else '' end));
end $$;

create or replace function public.set_reward_active(p_id text, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require(array['finance','ceo']);
  update public.catalogue set active = p_on where id = p_id;
  perform public._audit(case when p_on then 'Aktifkan reward' else 'Nonaktifkan reward' end, p_id);
end $$;

-- ---------- Patient journey (CEO & Marketing) ----------
-- Kunjungan = tanggal dengan transaksi kategori treatment
create or replace function public.patient_journey(p_from date, p_to date)
returns table(member_id text, full_name text, phone text, tier smallint, visits_period int, visits_total int,
              first_visit date, last_visit date, days_since int, avg_interval numeric, visits jsonb)
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require(array['ceo','marketing']);
  return query
  with v as (
    select t.member_id as mid, t.tx_date as d, string_agg(t.description, ', ' order by t.id) as items
    from public.transactions t where t.kind = 'sale' and t.category = 'treatment'
    group by t.member_id, t.tx_date
  ), s as (
    select v.mid, count(*) filter (where v.d between p_from and p_to)::int as vp, count(*)::int as vt,
           min(v.d) as fv, max(v.d) as lv,
           jsonb_agg(jsonb_build_object('d', v.d, 'i', v.items) order by v.d desc) as vis
    from v group by v.mid
  )
  select m.id, m.full_name, m.phone, public.tier_of(public.spend_ytd(m.id)), coalesce(s.vp, 0), coalesce(s.vt, 0),
         s.fv, s.lv, (current_date - s.lv)::int,
         case when s.vt > 1 then round((s.lv - s.fv)::numeric / (s.vt - 1), 1) end,
         coalesce(s.vis, '[]'::jsonb)
  from public.members m left join s on s.mid = m.id
  order by (current_date - s.lv) desc nulls last, m.full_name;
end $$;

-- ---------- Pilot & CEO approval ----------
create or replace function public.set_pilot(p_id smallint, p_status smallint) returns void
language plpgsql security definer set search_path = public as $$
declare lbl text;
begin
  perform public._require(array['finance','ceo']);
  update public.pilot_phases set status = p_status where id = p_id returning label into lbl;
  perform public._audit('Update pilot', lbl || ' → ' || (array['Belum mulai','Berjalan','Selesai'])[p_status + 1]);
end $$;

create or replace function public.decide_area(p_area text, p_status text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare t text;
begin
  perform public._require(array['ceo']);
  update public.ceo_approvals set status = p_status, note = left(p_note, 200),
         decided_by = (select full_name from public.profiles where id = auth.uid()), decided_at = now()
  where area = p_area returning title into t;
  perform public._audit(case when p_status = 'ok' then 'CEO menyetujui' else 'CEO minta revisi' end, t);
end $$;

-- ---------- KPI bulanan ----------
-- Angka dasar (kpi_baseline) + angka nyata dari transaksi & klaim di sistem.
create or replace function public.kpi_series(p_months int default 12)
returns table(month date, revenue bigint, issued bigint, redeemed bigint, cost bigint, reserve bigint,
              outstanding bigint, active_members int, repeat_rate numeric)
language plpgsql stable security definer set search_path = public as $$
declare cur date := date_trunc('month', current_date)::date;
begin
  perform public._require(array['finance','ceo']);
  return query
  with months as (
    select (cur - make_interval(months => g))::date as mo
    from generate_series(greatest(p_months, 1) - 1, 0, -1) g
  ),
  live as (
    select mo,
      (select coalesce(sum(t.amount), 0) from public.transactions t
        where t.tx_date >= mo and t.tx_date < (mo + interval '1 month')) as rev,
      (select coalesce(sum(t.pts), 0) from public.transactions t
        where t.kind = 'sale' and t.tx_date >= mo and t.tx_date < (mo + interval '1 month')) as iss,
      (select coalesce(sum(c.pts), 0) from public.claims k join public.catalogue c on c.id = k.item_id
        where k.status in ('Disetujui','Dipakai') and k.approved_on >= mo and k.approved_on < (mo + interval '1 month')) as red,
      (select coalesce(sum(k.cost), 0) from public.claims k
        where k.status in ('Disetujui','Dipakai') and k.approved_on >= mo and k.approved_on < (mo + interval '1 month')) as cst
    from months
  ),
  now_stats as (
    select
      (select coalesce(sum(remaining), 0) from public.glowvers_lots where remaining > 0 and expires_on > current_date) as outst,
      (select count(distinct member_id) from public.transactions where tx_date > current_date - 365) as act,
      (select count(distinct t.member_id) from public.transactions t
        where t.tx_date >= cur and exists (select 1 from public.transactions p where p.member_id = t.member_id and p.tx_date < cur)) as rep
  )
  select l.mo,
    (coalesce(b.revenue, 0) + l.rev)::bigint,
    (coalesce(b.issued, 0) + l.iss)::bigint,
    (coalesce(b.redeemed, 0) + l.red)::bigint,
    (coalesce(b.cost, 0) + l.cst)::bigint,
    coalesce(b.reserve, 0)::bigint,
    (coalesce(b.outstanding, 0) + case when l.mo = cur then n.outst else 0 end)::bigint,
    (coalesce(b.active_members, 0) + case when l.mo = cur then n.act else 0 end)::int,
    case when coalesce(b.repeat_rate, 0) > 0 then b.repeat_rate
         when l.mo = cur and n.act > 0 then round(n.rep::numeric / n.act, 4)
         else 0 end
  from live l
  left join public.kpi_baseline b on b.month = l.mo
  cross join now_stats n
  order by l.mo;
end $$;

-- ---------- Akun & login (v2) ----------
-- Membuat akun login Supabase langsung dari database (tanpa langkah manual di dashboard)
create or replace function public._create_auth_user(p_email text, p_password text) returns uuid
language plpgsql security definer set search_path = public, auth, extensions as $$
declare uid uuid := gen_random_uuid(); mail text := lower(trim(p_email));
begin
  if exists (select 1 from auth.users where lower(email) = mail) then
    raise exception 'Akun % sudah ada', mail;
  end if;
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                          confirmation_token, email_change, email_change_token_new, recovery_token)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', mail,
          extensions.crypt(p_password, extensions.gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now(), '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), uid, uid::text,
          jsonb_build_object('sub', uid::text, 'email', mail, 'email_verified', true), 'email', now(), now(), now());
  return uid;
end $$;

create or replace function public._set_password(p_uid uuid, p_password text) returns void
language sql security definer set search_path = public, auth, extensions as $$
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now()
  where id = p_uid;
$$;

-- Pasien login dengan nomor HP: cari email login di balik nomor tersebut.
-- Jika nomor tidak terdaftar, dikembalikan alamat palsu sehingga login gagal tanpa membocorkan
-- apakah nomor itu terdaftar atau tidak.
create or replace function public.login_lookup(p_phone text) returns text
language sql stable security definer set search_path = public, auth as $$
  select coalesce(
    (select u.email from public.members m
       join public.profiles p on p.member_id = m.id and p.role = 'pasien'
       join auth.users u on u.id = p.id
      where m.phone_norm = public.norm_phone(p_phone) limit 1),
    'x' || md5(coalesce(p_phone, '')) || '@pasien.invalid')
$$;

-- Front desk mendaftarkan pasien baru: data member + akun login (Nomor HP + PIN)
create or replace function public.daftar_pasien(p_nama text, p_hp text, p_pin text) returns json
language plpgsql security definer set search_path = public as $$
declare ph text := public.norm_phone(p_hp); mid text; nxt int; uid uuid;
begin
  perform public._require(array['frontdesk','ceo']);
  if coalesce(trim(p_nama), '') = '' then raise exception 'Nama pasien wajib diisi'; end if;
  if ph is null or length(ph) < 10 or length(ph) > 15 then raise exception 'Nomor HP tidak valid'; end if;
  if p_pin !~ '^\d{6}$' then raise exception 'PIN harus 6 digit angka'; end if;
  select id into mid from public.members where phone_norm = ph;
  if mid is not null and exists (select 1 from public.profiles where member_id = mid) then
    raise exception 'Nomor HP % sudah terdaftar (member %)', p_hp, mid;
  end if;
  if mid is null then
    select coalesce(max(nullif(regexp_replace(id, '\D', '', 'g'), '')::int), 0) + 1 into nxt from public.members;
    mid := 'DC-' || lpad(nxt::text, 4, '0');
    insert into public.members(id, full_name, phone, ref_code)
    values (mid, trim(p_nama), trim(p_hp),
            upper(left(regexp_replace(split_part(trim(p_nama), ' ', 1), '[^A-Za-z]', '', 'g'), 10)) || '-GLOW' || right(lpad(nxt::text, 4, '0'), 2));
  end if;
  uid := public._create_auth_user(ph || '@pasien.dermiere.local', p_pin);
  insert into public.profiles(id, username, full_name, role, member_id) values (uid, ph, trim(p_nama), 'pasien', mid);
  perform public._audit('Daftar pasien', format('%s · %s · %s', mid, trim(p_nama), ph));
  return json_build_object('member_id', mid, 'phone', ph);
end $$;

-- Front desk mengatur ulang PIN pasien yang lupa
create or replace function public.reset_pin_pasien(p_member text, p_pin text) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  perform public._require(array['frontdesk','ceo']);
  if p_pin !~ '^\d{6}$' then raise exception 'PIN harus 6 digit angka'; end if;
  select id into uid from public.profiles where member_id = p_member and role = 'pasien';
  if uid is null then raise exception 'Member ini belum punya akun login'; end if;
  perform public._set_password(uid, p_pin);
  perform public._audit('Atur ulang PIN', p_member);
end $$;

-- =====================================================================
-- Dermière Circle · 03 · Keamanan (Row Level Security, storage & hak eksekusi) (v2)
-- Prinsip: semua orang hanya bisa MEMBACA data sesuai role-nya.
-- Tidak ada yang bisa menulis langsung ke tabel; perubahan hanya lewat fungsi di 02.
-- =====================================================================

alter table public.profiles       enable row level security;
alter table public.members        enable row level security;
alter table public.catalogue      enable row level security;
alter table public.transactions   enable row level security;
alter table public.glowvers_lots  enable row level security;
alter table public.ledger         enable row level security;
alter table public.claims         enable row level security;
alter table public.corrections    enable row level security;
alter table public.audit_log      enable row level security;
alter table public.pilot_phases   enable row level security;
alter table public.ceo_approvals  enable row level security;
alter table public.kpi_baseline   enable row level security;
alter table public.invoice_submissions enable row level security;
alter table public.app_meta       enable row level security;

-- Hapus policy lama bila file ini dijalankan ulang
do $$ declare r record; begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public' loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

-- Pasien: data miliknya sendiri. Staf: semua member.
create policy profiles_read on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_staff());
create policy members_read on public.members for select to authenticated
  using (id = public.my_member() or public.is_staff());
create policy tx_read on public.transactions for select to authenticated
  using (member_id = public.my_member() or public.is_staff());
create policy lots_read on public.glowvers_lots for select to authenticated
  using (member_id = public.my_member() or public.is_staff());
create policy ledger_read on public.ledger for select to authenticated
  using (member_id = public.my_member() or public.is_staff());
create policy claims_read on public.claims for select to authenticated
  using (member_id = public.my_member() or public.is_staff());

-- Katalog lengkap (termasuk actual cost) hanya Finance & CEO.
-- Role lain membaca katalog lewat fungsi get_catalogue() yang menyembunyikan actual cost.
create policy catalogue_read on public.catalogue for select to authenticated
  using (public.my_role() in ('finance','ceo'));

create policy corrections_read on public.corrections for select to authenticated
  using (public.my_role() in ('frontdesk','ceo'));
create policy audit_read on public.audit_log for select to authenticated
  using (public.my_role() in ('frontdesk','finance','ceo'));
create policy pilot_read on public.pilot_phases for select to authenticated
  using (public.my_role() in ('finance','ceo'));
create policy appr_read on public.ceo_approvals for select to authenticated
  using (public.my_role() in ('finance','ceo'));
create policy kpi_read on public.kpi_baseline for select to authenticated
  using (public.my_role() in ('finance','ceo'));
create policy submissions_read on public.invoice_submissions for select to authenticated
  using (member_id = public.my_member() or public.my_role() in ('frontdesk','ceo'));
-- app_meta: tidak ada policy = tidak bisa dibaca dari website

-- Tutup akses tulis langsung & akses anonim
revoke insert, update, delete, truncate on all tables in schema public from anon, authenticated;
revoke select on all tables in schema public from anon;
grant select on all tables in schema public to authenticated;

-- Fungsi: default tertutup, buka hanya yang dipakai aplikasi
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.my_role(), public.my_member(), public.is_staff(),
  public.tier_of(bigint), public.tier_name(smallint),
  public.member_spend(), public.get_catalogue(),
  public.record_transaction(text, bigint, text, text, text, text),
  public.submit_invoice(text, bigint, date, text, text, text),
  public.review_invoice(bigint, boolean, bigint, text),
  public.submit_claim(text),
  public.process_claim(bigint, text),
  public.doctor_decide(bigint, boolean, text),
  public.submit_correction(text, text, bigint, text),
  public.decide_correction(bigint, boolean),
  public.approve_costing(text, int, int),
  public.set_item_draft(text),
  public.add_reward(text, text, smallint, int, int, boolean),
  public.update_reward(text, text, text, smallint, int, int, boolean),
  public.set_reward_active(text, boolean),
  public.set_freeze(boolean),
  public.set_pilot(smallint, smallint),
  public.decide_area(text, text, text),
  public.kpi_series(int),
  public.patient_journey(date, date),
  public.daftar_pasien(text, text, text),
  public.reset_pin_pasien(text, text)
to authenticated;

-- Login pasien dengan nomor HP (boleh dipanggil sebelum login)
grant execute on function public.login_lookup(text) to anon, authenticated;
grant execute on function public.norm_phone(text) to anon, authenticated;

-- Fungsi yang dibuat nanti juga tertutup secara default
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

-- Realtime: layar staf ikut ter-update saat ada klaim/transaksi baru
do $$ declare t text; begin
  foreach t in array array['claims','transactions','corrections','catalogue','invoice_submissions'] loop
    begin execute format('alter publication supabase_realtime add table public.%I', t);
    exception when undefined_object then null; when duplicate_object then null; end;
  end loop;
end $$;

-- Storage: foto/PDF invoice (privat, maks 5 MB)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('invoices', 'invoices', false, 5242880,
        array['image/jpeg','image/png','image/webp','image/heic','image/heif','application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
                               allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists dc_invoice_upload on storage.objects;
create policy dc_invoice_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'invoices' and (
    (public.my_role() = 'pasien' and (storage.foldername(name))[1] = public.my_member())
    or public.my_role() in ('frontdesk','ceo')));

drop policy if exists dc_invoice_read on storage.objects;
create policy dc_invoice_read on storage.objects for select to authenticated
  using (bucket_id = 'invoices' and (
    (storage.foldername(name))[1] = public.my_member()
    or public.my_role() in ('frontdesk','ceo','finance')));

-- =====================================================================
-- Dermière Circle · 04 · Data awal (v2: GV dalam rupiah, 1 GV = Rp1)
-- Katalog usulan (Bab 6), tahap pilot (Bab 11), checklist CEO (Bab 12),
-- dan angka KPI CONTOH 12 bulan terakhir (hapus sebelum go-live, lihat bawah).
-- =====================================================================

insert into public.catalogue (id, tier, name, description, pts, quota, needs_doctor, status, actual_cost, sort) values
 ('E1',0,'Welcome Glow','Welcome drink / herbal tea saat kunjungan',15000,200,false,'Approved',6000,1),
 ('E2',0,'Comfort Add-on','Customized juice sederhana / comfort add-on',37500,100,false,'Approved',15000,2),
 ('P1',1,'Homecare Perk','Voucher potongan produk homecare dengan cap',75000,60,false,'Approved',30000,3),
 ('P2',1,'Visit Upgrade','Add-on non-medical experience saat kunjungan',112500,40,false,'Approved',45000,4),
 ('S1',2,'Signature Add-on','Booster ringan / add-on berbiaya terkontrol, dengan persetujuan dokter',150000,20,true,'Approved',70000,5),
 ('S2',2,'Homecare Bundle Perk','Voucher produk dengan SKU dan margin terpilih',187500,20,false,'Draft',null,6),
 ('D1',3,'Premium Care Perk','Voucher treatment dengan batas subsidi dan kuota',300000,10,true,'Draft',null,7),
 ('D2',3,'Birthday Privilege','Birthday add-on / homecare benefit',337500,15,false,'Draft',null,8),
 ('X1',4,'Personal Circle Perk','Personalized add-on atau voucher berdasarkan saldo aktual',450000,5,true,'Draft',null,9),
 ('X2',4,'Priority Experience','Priority booking / personal coordination, non-cash privilege',0,30,false,'Approved',0,10)
on conflict (id) do nothing;

insert into public.pilot_phases (id, label, activity, output, status) values
 (0,'Minggu 1–2','Finance costing per reward, cek margin, setujui daftar transaksi eligible.','Cost sheet per item + approval Finance',0),
 (1,'Minggu 3–4','Konfigurasi POS/app: earning, carry-over, expiry, redemption, refund, audit log.','UAT dan SOP front desk',0),
 (2,'Bulan 2','Soft launch terbatas untuk member terdaftar; training admin dan komunikasi pasien.','Data transaksi dan redemption awal',0),
 (3,'Bulan 3','Evaluasi cohort, repeat visit, redemption, member feedback, cost ratio.','Keputusan scale / revise / pause',0)
on conflict (id) do nothing;

insert into public.ceo_approvals (area, title, description) values
 ('earn','Earn mechanics','GV = 2% dari transaksi eligible (1 GV = Rp1, tanpa sisa); satu nomor invoice hanya dikonversi sekali; invoice pasien diverifikasi klinik.'),
 ('tier','Tier rules','Lima tier; eligible spend tahun kalender; perlakuan tier di tahun baru.'),
 ('cat','Catalogue','Jenis reward, Glowvers required, retail value, actual cost, kuota, expiry, stacking.'),
 ('guard','Financial guardrail','2% hard cap; split 1,5% redemption + 0,5% reserve.'),
 ('cost','Reward costing','Finance/Operations menyetujui actual cost tiap SKU/treatment.'),
 ('sys','System & audit','Ledger, expiry reminder, refund adjustment, approval log, dashboard bulanan.'),
 ('pilot','Pilot','90 hari; evaluasi dan keputusan scale / revise / pause.')
on conflict (area) do update set title = excluded.title, description = excluded.description;

-- KPI CONTOH: 11 bulan lalu s.d. bulan ini (relatif terhadap tanggal hari ini)
insert into public.kpi_baseline (month, revenue, issued, redeemed, cost, reserve, outstanding, active_members, repeat_rate, is_sample)
select (date_trunc('month', current_date) - make_interval(months => v.ago))::date,
       v.revenue, v.issued, v.redeemed, v.cost, v.reserve, v.outstanding, v.members, v.repeat_rate, true
from (values
 (11,172000000,3440000,915000,514000,260000,6150000,268,0.29),
 (10,180000000,3600000,1230000,684000,270000,8100000,284,0.30),
 ( 9,191000000,3820000,1515000,866000,280000,9900000,301,0.31),
 ( 8,198000000,3960000,1770000,987000,300000,11475000,318,0.32),
 ( 7,205000000,4100000,1935000,1125000,310000,12525000,333,0.33),
 ( 6,211000000,4220000,2070000,1284000,320000,13350000,345,0.33),
 ( 5,216000000,4320000,2250000,1506000,330000,13950000,360,0.34),
 ( 4,222000000,4440000,2430000,1769000,340000,14325000,372,0.35),
 ( 3,226000000,4520000,2580000,2000000,350000,14550000,385,0.36),
 ( 2,231000000,4620000,2715000,2297000,360000,14700000,396,0.37),
 ( 1,234000000,4680000,2790000,2391000,370000,14745000,405,0.37),
 ( 0,236400000,4728000,2856000,2240000,380000,14790000,412,0.38)
) as v(ago, revenue, issued, redeemed, cost, reserve, outstanding, members, repeat_rate)
on conflict (month) do nothing;

-- Sebelum go-live dengan data asli, hapus angka contoh:
--   delete from public.kpi_baseline where is_sample;


-- =====================================================================
-- BAGIAN 5 · Alat admin (dijalankan dari SQL Editor Supabase, bukan dari website) (v2)
-- =====================================================================
drop function if exists public.isi_data_demo();

-- Menghubungkan akun yang dibuat manual di Authentication → Users ke Dermière Circle.
create or replace function public.daftarkan_akun(p_email text, p_username text, p_nama text, p_role text,
                                                 p_hp text default null, p_member_id text default null)
returns text language plpgsql security definer set search_path = public, auth as $$
declare uid uuid; mid text := p_member_id; nxt int;
begin
  if p_role not in ('pasien','frontdesk','dokter','finance','marketing','ceo') then
    raise exception 'Role tidak dikenal: %. Pilih pasien/frontdesk/dokter/finance/marketing/ceo', p_role;
  end if;
  select id into uid from auth.users where lower(email) = lower(trim(p_email));
  if uid is null then
    raise exception 'Akun % belum ada. Buat dulu di Authentication → Users → Add user.', p_email;
  end if;
  if p_role = 'pasien' and mid is null then
    select id into mid from public.members where phone_norm = public.norm_phone(p_hp);
    if mid is null then
      select coalesce(max(nullif(regexp_replace(id, '\D', '', 'g'), '')::int), 0) + 1 into nxt from public.members;
      mid := 'DC-' || lpad(nxt::text, 4, '0');
      insert into public.members(id, full_name, phone, ref_code)
      values (mid, p_nama, p_hp, upper(left(split_part(p_username, '.', 1), 10)) || '-GLOW' || right(lpad(nxt::text, 4, '0'), 2));
    end if;
  end if;
  insert into public.profiles(id, username, full_name, role, member_id)
  values (uid, lower(p_username), p_nama, p_role, case when p_role = 'pasien' then mid end)
  on conflict (id) do update set username = excluded.username, full_name = excluded.full_name,
                                 role = excluded.role, member_id = excluded.member_id;
  return format('OK: %s terdaftar sebagai %s%s', p_username, p_role,
                case when mid is not null and p_role = 'pasien' then ' (member ' || mid || ')' else '' end);
end $$;

-- Membuat akun STAF langsung dari SQL Editor (tanpa langkah Add user).
-- Contoh: select buat_akun_staf('mkt.sari', 'PasswordKuat123', 'Sari Marketing', 'marketing');
-- Login: username "mkt.sari" (atau email asli bila diisi di parameter ke-5).
create or replace function public.buat_akun_staf(p_username text, p_password text, p_nama text, p_role text, p_email text default null)
returns text language plpgsql security definer set search_path = public, auth as $$
declare mail text := lower(coalesce(nullif(trim(p_email), ''), trim(p_username) || '@circle.dermiere.local')); uid uuid;
begin
  if p_role not in ('frontdesk','dokter','finance','marketing','ceo') then
    raise exception 'Role staf: frontdesk/dokter/finance/marketing/ceo';
  end if;
  if length(coalesce(p_password, '')) < 8 then raise exception 'Password minimal 8 karakter'; end if;
  select id into uid from auth.users where lower(email) = mail;
  if uid is null then uid := public._create_auth_user(mail, p_password); else perform public._set_password(uid, p_password); end if;
  insert into public.profiles(id, username, full_name, role) values (uid, lower(trim(p_username)), p_nama, p_role)
  on conflict (id) do update set username = excluded.username, full_name = excluded.full_name, role = excluded.role, member_id = null;
  return format('OK: %s (%s) siap login. Username: %s', p_nama, p_role, lower(trim(p_username)));
end $$;

-- Data DEMO (v2). Akun demo dibuat otomatis bila belum ada.
--   select isi_data_demo();        -- buat akun + data demo (data tidak ditimpa bila sudah ada)
--   select isi_data_demo(true);    -- hapus & buat ulang data transaksi demo dengan skema GV 2%
-- Pasien demo login dengan Nomor HP + PIN 123456. Staf demo: password staff12345.
create or replace function public.isi_data_demo(p_reset boolean default false) returns text
language plpgsql security definer set search_path = public, auth as $$
declare ys date := date_trunc('year', current_date)::date; fd uuid; r record; uid uuid; mem text[] :=
  array['DC-0127','DC-0208','DC-0033','DC-0311','DC-0402','DC-0415','DC-0420'];
begin
  -- staf demo
  for r in select * from (values ('fd.rina','Rina Kartika','frontdesk'), ('dr.maya','dr. Maya Lestari','dokter'),
                                 ('fin.dewi','Dewi Anggraini','finance'), ('mkt.sari','Sari Wulandari','marketing'),
                                 ('ceo','CEO Dermière Lite','ceo')) s(u, n, rl) loop
    if not exists (select 1 from public.profiles where username = r.u) then
      select id into uid from auth.users where lower(email) = r.u || '@circle.dermiere.local';
      if uid is null then
        uid := public._create_auth_user(r.u || '@circle.dermiere.local', case when r.rl = 'ceo' then 'admin12345' else 'staff12345' end);
      end if;
      insert into public.profiles(id, username, full_name, role) values (uid, r.u, r.n, r.rl)
      on conflict (id) do update set username = excluded.username, full_name = excluded.full_name, role = excluded.role;
    end if;
  end loop;
  select id into fd from public.profiles where username = 'fd.rina';

  -- member demo (4 dengan akun login, 3 tanpa akun untuk contoh patient journey)
  insert into public.members(id, full_name, phone, ref_code) values
    ('DC-0127','Anisa Rahma','0812-8800-1271','ANISA-GLOW27'), ('DC-0208','Budi Santoso','0813-2208-0412','BUDI-GLOW08'),
    ('DC-0033','Clara Wijaya','0811-3300-7788','CLARA-GLOW33'), ('DC-0311','Dimas Pratama','0857-3110-2290','DIMAS-GLOW11'),
    ('DC-0402','Eka Putri','0813-4020-1188','EKA-GLOW02'), ('DC-0415','Fajar Nugroho','0812-4150-7733','FAJAR-GLOW15'),
    ('DC-0420','Gita Lestari','0857-4200-5521','GITA-GLOW20')
  on conflict (id) do nothing;

  for r in select * from (values ('DC-0127','anisa','Anisa Rahma'), ('DC-0208','budi','Budi Santoso'),
                                 ('DC-0033','clara','Clara Wijaya'), ('DC-0311','dimas','Dimas Pratama')) s(mid, u, n) loop
    select id into uid from public.profiles where member_id = r.mid;
    if uid is null then
      select id into uid from auth.users where lower(email) in (r.u || '@circle.dermiere.local',
        (select phone_norm from public.members where id = r.mid) || '@pasien.dermiere.local') limit 1;
      if uid is null then
        uid := public._create_auth_user((select phone_norm from public.members where id = r.mid) || '@pasien.dermiere.local', '123456');
      end if;
      insert into public.profiles(id, username, full_name, role, member_id)
      values (uid, (select phone_norm from public.members where id = r.mid), r.n, 'pasien', r.mid)
      on conflict (id) do update set username = excluded.username, full_name = excluded.full_name, role = 'pasien', member_id = excluded.member_id;
    end if;
    perform public._set_password(uid, '123456');   -- PIN demo seragam
  end loop;

  if p_reset then
    delete from public.claims              where member_id = any(mem);
    delete from public.invoice_submissions where member_id = any(mem);
    delete from public.corrections         where member_id = any(mem);
    delete from public.ledger              where member_id = any(mem);
    delete from public.glowvers_lots       where member_id = any(mem);
    delete from public.transactions        where member_id = any(mem);
  elsif exists (select 1 from public.transactions where member_id = any(mem)) then
    return 'Akun demo siap. Data transaksi demo sudah ada (pakai isi_data_demo(true) untuk membuat ulang).';
  end if;

  -- transaksi demo: GV = 2% dari nilai transaksi
  with t(mid, amt, descr, cat, ago) as (values
    ('DC-0127',3200000,'Paket facial brightening','treatment',300), ('DC-0127',1275000,'Chemical peel','treatment',230),
    ('DC-0127',1000000,'Acne facial','treatment',160),             ('DC-0127',2000000,'Laser toning','treatment',95),
    ('DC-0127',1375000,'Facial maintenance','treatment',45),       ('DC-0127',1000000,'Serum homecare','produk',12),
    ('DC-0208',1500000,'Acne facial','treatment',300),             ('DC-0208',1650000,'Microneedling','treatment',70),
    ('DC-0208',1050000,'Sunscreen + toner','produk',18),
    ('DC-0033',8250000,'Paket rejuvenation','treatment',320),      ('DC-0033',3600000,'Skin booster','treatment',250),
    ('DC-0033',3600000,'Skin booster','treatment',210),            ('DC-0033',2000000,'Laser toning','treatment',140),
    ('DC-0033',2000000,'Laser toning','treatment',70),             ('DC-0033',2050000,'Facial premium','treatment',28),
    ('DC-0311',1200000,'Konsultasi + facial','treatment',40),
    ('DC-0402',1100000,'Facial brightening','treatment',280),      ('DC-0402',900000,'Acne facial','treatment',190),
    ('DC-0402',1300000,'Chemical peel','treatment',130),
    ('DC-0415',2400000,'Laser rejuvenation','treatment',340),      ('DC-0415',600000,'Serum homecare','produk',205)),
  g as (select 'DC-0420' as mid, 650000 as amt, 'Facial maintenance' as descr, 'treatment' as cat, x as ago
        from unnest(array[330,300,270,240,210,180,150,120,90,60,30,5]) x),
  tt as (select mid, amt, descr, cat, greatest(current_date - ago, ys) as tgl, floor(amt * 0.02)::int as gv,
                'INV-DEMO-' || substr(mid, 4) || '-' || lpad((row_number() over (partition by mid order by ago desc))::text, 2, '0') as inv
         from (select * from t union all select * from g) u),
  a as (insert into public.transactions(member_id, tx_date, amount, description, pts, created_by, invoice_no, category, source)
        select mid, tgl, amt, descr, gv, fd, inv, cat, 'staf' from tt returning 1),
  b as (insert into public.glowvers_lots(member_id, earned_on, description, pts, remaining)
        select mid, tgl, descr, gv, gv from tt returning 1)
  insert into public.ledger(member_id, entry_date, description, pts, kind)
  select mid, tgl, 'Transaksi: ' || descr, gv, 'earn' from tt;

  -- reward yang sudah dipakai
  for r in select * from (values ('DC-0127','E2',200), ('DC-0033','P2',120), ('DC-0033','E2',100)) s(mid, item, ago) loop
    perform public._consume(r.mid, (select pts from public.catalogue where id = r.item));
    insert into public.ledger(member_id, entry_date, description, pts, kind)
    select r.mid, greatest(current_date - r.ago, ys), 'Tukar: ' || name, -pts, 'redeem' from public.catalogue where id = r.item;
    insert into public.claims(member_id, item_id, claim_date, status, approved_on, cost, decided_by)
    select r.mid, r.item, greatest(current_date - r.ago, ys), 'Dipakai', greatest(current_date - r.ago, ys),
           coalesce(actual_cost, (pts * 0.5)::int), fd from public.catalogue where id = r.item;
  end loop;
  insert into public.claims(member_id, item_id, claim_date, status) values
    ('DC-0208','P1', current_date - 2, 'Diajukan'),
    ('DC-0033','S1', current_date - 1, 'Menunggu dokter');
  update public.members set carry = 0 where id = any(mem);

  return 'Data demo siap. Pasien login: Nomor HP + PIN 123456 (Anisa 0812-8800-1271, Budi 0813-2208-0412, Clara 0811-3300-7788, Dimas 0857-3110-2290). Staf: fd.rina / dr.maya / fin.dewi / mkt.sari, password staff12345.';
end $$;

revoke execute on function public.daftarkan_akun(text, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function public.buat_akun_staf(text, text, text, text, text) from public, anon, authenticated;
revoke execute on function public.isi_data_demo(boolean) from public, anon, authenticated;
revoke execute on function public._create_auth_user(text, text) from public, anon, authenticated;
revoke execute on function public._set_password(uuid, text) from public, anon, authenticated;
