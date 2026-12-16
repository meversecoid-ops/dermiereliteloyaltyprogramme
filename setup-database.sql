-- =====================================================================
--  DERMIÈRE CIRCLE · SETUP DATABASE (Supabase)
--  Cara pakai: Supabase → SQL Editor → New query → tempel SELURUH isi file ini → Run.
--  Aman dijalankan ulang. Isi: tabel, aturan bisnis, keamanan (RLS), data awal, alat admin.
-- =====================================================================

-- =====================================================================
-- Dermière Circle · 01 · Struktur tabel
-- Jalankan berurutan di Supabase: SQL Editor → New query → Run
--   01_schema.sql → 02_functions.sql → 03_policies.sql → 04_seed.sql
-- =====================================================================

-- Profil setiap akun login (pasien atau staf). Terhubung ke Supabase Auth.
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  username    text unique not null,
  full_name   text not null,
  role        text not null check (role in ('pasien','frontdesk','dokter','finance','ceo')),
  member_id   text unique,
  created_at  timestamptz not null default now()
);

-- Data member Dermière Circle
create table if not exists public.members (
  id          text primary key,                       -- contoh: DC-0127
  full_name   text not null,
  phone       text,
  ref_code    text unique,
  carry       integer not null default 0 check (carry >= 0 and carry < 75000), -- sisa transaksi dibawa
  created_at  timestamptz not null default now()
);

do $$ begin
  alter table public.profiles add constraint profiles_member_fk
    foreign key (member_id) references public.members(id) on delete set null;
exception when duplicate_object then null; end $$;

-- Katalog reward (Bab 6 PDF)
create table if not exists public.catalogue (
  id            text primary key,
  tier          smallint not null check (tier between 0 and 4),  -- 0 Entry … 4 Privé
  name          text not null,
  description   text,
  pts           integer not null check (pts >= 0),               -- Glowvers required
  quota         integer not null default 0 check (quota >= 0),   -- kuota per bulan
  needs_doctor  boolean not null default false,
  status        text not null default 'Draft' check (status in ('Draft','Approved')),
  actual_cost   integer check (actual_cost >= 0),                -- diisi Finance; tidak terlihat pasien
  frozen        boolean not null default false,
  sort          smallint not null default 0
);

-- Transaksi eligible (refund dicatat sebagai nilai negatif)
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
create index if not exists transactions_member_date on public.transactions(member_id, tx_date);

-- Glowvers per transaksi (expiry 12 bulan sejak diperoleh)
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

-- Mutasi Glowvers (yang dilihat pasien)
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

-- Klaim reward
create table if not exists public.claims (
  id           bigserial primary key,
  member_id    text not null references public.members(id) on delete cascade,
  item_id      text not null references public.catalogue(id),
  claim_date   date not null default current_date,
  status       text not null default 'Diajukan'
               check (status in ('Diajukan','Menunggu dokter','Disetujui','Dipakai','Ditolak')),
  cost         integer,           -- actual cost saat disetujui
  approved_on  date,
  decided_by   uuid references public.profiles(id),
  doctor_id    uuid references public.profiles(id),
  note         text,
  created_at   timestamptz not null default now()
);
create index if not exists claims_member on public.claims(member_id);
create index if not exists claims_item_date on public.claims(item_id, claim_date);

-- Refund & koreksi poin (perlu approval CEO)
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

-- Audit log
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

-- Pilot 90 hari (Bab 11)
create table if not exists public.pilot_phases (
  id        smallint primary key,
  label     text not null,
  activity  text not null,
  output    text not null,
  status    smallint not null default 0 check (status between 0 and 2)  -- 0 belum, 1 berjalan, 2 selesai
);

-- CEO approval checklist (Bab 12)
create table if not exists public.ceo_approvals (
  area        text primary key,
  title       text not null,
  description text not null,
  status      text check (status in ('ok','rev')),
  note        text,
  decided_by  text,
  decided_at  timestamptz
);

-- Angka dasar KPI per bulan (untuk data historis / data contoh).
-- Angka dari transaksi & klaim di sistem ditambahkan otomatis di atasnya.
create table if not exists public.kpi_baseline (
  month           date primary key,          -- tanggal 1 setiap bulan
  revenue         bigint  not null default 0,
  issued          integer not null default 0,
  redeemed        integer not null default 0,
  cost            bigint  not null default 0,
  reserve         bigint  not null default 0, -- referral, service recovery, dll.
  outstanding     integer not null default 0,
  active_members  integer not null default 0,
  repeat_rate     numeric not null default 0,
  is_sample       boolean not null default true
);

-- =====================================================================
-- Dermière Circle · 02 · Fungsi & aturan bisnis
-- Semua perubahan data dilakukan lewat fungsi ini (bukan langsung ke tabel),
-- sehingga aturan tier, saldo, kuota, dan approval tidak bisa diakali dari browser.
-- =====================================================================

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

-- Katalog: actual cost hanya untuk Finance & CEO
create or replace function public.get_catalogue()
returns table(id text, tier smallint, name text, description text, pts int, quota int,
              needs_doctor boolean, status text, frozen boolean, actual_cost int, used int, sort smallint)
language sql stable security definer set search_path = public as $$
  select c.id, c.tier, c.name, c.description, c.pts, c.quota, c.needs_doctor, c.status, c.frozen,
         case when public.my_role() in ('finance','ceo') then c.actual_cost end,
         public.used_this_month(c.id), c.sort
  from public.catalogue c
  where auth.uid() is not null
  order by c.sort, c.tier, c.pts
$$;

-- ---------- Transaksi ----------
create or replace function public.record_transaction(p_member text, p_amount bigint, p_desc text)
returns json language plpgsql security definer set search_path = public as $$
declare m public.members; tot bigint; earned int; t0 smallint; t1 smallint;
begin
  perform public._require(array['frontdesk','ceo']);
  if p_amount is null or p_amount < 1000 then raise exception 'Nilai transaksi tidak valid'; end if;
  if coalesce(trim(p_desc), '') = '' then raise exception 'Keterangan wajib diisi'; end if;
  select * into m from public.members where id = p_member for update;
  if not found then raise exception 'Member tidak ditemukan'; end if;
  t0 := public.tier_of(public.spend_ytd(m.id));
  tot := m.carry + p_amount;
  earned := (tot / 75000)::int;
  update public.members set carry = (tot % 75000)::int where id = m.id;
  insert into public.transactions(member_id, amount, description, pts, created_by)
    values (m.id, p_amount, left(p_desc, 80), earned, auth.uid());
  if earned > 0 then
    insert into public.glowvers_lots(member_id, description, pts, remaining) values (m.id, left(p_desc, 80), earned, earned);
  end if;
  insert into public.ledger(member_id, description, pts, kind) values (m.id, 'Transaksi: ' || left(p_desc, 80), earned, 'earn');
  t1 := public.tier_of(public.spend_ytd(m.id));
  perform public._audit('Input transaksi', format('%s · Rp%s · +%s GV', m.full_name, p_amount, earned));
  return json_build_object('pts', earned, 'tier_before', public.tier_name(t0), 'tier_after', public.tier_name(t1));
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
  if not found or c.status <> 'Approved' then raise exception 'Reward belum tersedia'; end if;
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
         cost = coalesce(c.actual_cost, c.pts * 750) where id = p_id;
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
    taken := public._consume(k.member_id, (k.value / 75000)::int);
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
  if c.pts > 0 and p_actual > c.pts * 750 then
    raise exception 'Actual cost melebihi 50%% nominal (maks Rp%)', c.pts * 750;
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
  if p_on then update public.catalogue set frozen = true where pts >= 100;
  else update public.catalogue set frozen = false where frozen; end if;
  perform public._audit(case when p_on then 'Freeze reward' else 'Buka freeze' end,
                        case when p_on then 'Reward >= 100 Glowvers ditutup sementara' else 'Reward dibuka kembali' end);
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
returns table(month date, revenue bigint, issued int, redeemed int, cost bigint, reserve bigint,
              outstanding int, active_members int, repeat_rate numeric)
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
    (coalesce(b.issued, 0) + l.iss)::int,
    (coalesce(b.redeemed, 0) + l.red)::int,
    (coalesce(b.cost, 0) + l.cst)::bigint,
    coalesce(b.reserve, 0)::bigint,
    (coalesce(b.outstanding, 0) + case when l.mo = cur then n.outst else 0 end)::int,
    (coalesce(b.active_members, 0) + case when l.mo = cur then n.act else 0 end)::int,
    case when coalesce(b.repeat_rate, 0) > 0 then b.repeat_rate
         when l.mo = cur and n.act > 0 then round(n.rep::numeric / n.act, 4)
         else 0 end
  from live l
  left join public.kpi_baseline b on b.month = l.mo
  cross join now_stats n
  order by l.mo;
end $$;

-- =====================================================================
-- Dermière Circle · 03 · Keamanan (Row Level Security & hak eksekusi)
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
  public.record_transaction(text, bigint, text),
  public.submit_claim(text),
  public.process_claim(bigint, text),
  public.doctor_decide(bigint, boolean, text),
  public.submit_correction(text, text, bigint, text),
  public.decide_correction(bigint, boolean),
  public.approve_costing(text, int, int),
  public.set_item_draft(text),
  public.set_freeze(boolean),
  public.set_pilot(smallint, smallint),
  public.decide_area(text, text, text),
  public.kpi_series(int)
to authenticated;

-- Fungsi yang dibuat nanti juga tertutup secara default
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

-- Realtime: layar staf ikut ter-update saat ada klaim/transaksi baru
do $$ begin
  alter publication supabase_realtime add table public.claims, public.transactions, public.corrections, public.catalogue;
exception when undefined_object then null; when duplicate_object then null; end $$;

-- =====================================================================
-- Dermière Circle · 04 · Data awal
-- Katalog usulan (Bab 6), tahap pilot (Bab 11), checklist CEO (Bab 12),
-- dan angka KPI CONTOH 12 bulan terakhir (hapus sebelum go-live, lihat bawah).
-- =====================================================================

insert into public.catalogue (id, tier, name, description, pts, quota, needs_doctor, status, actual_cost, sort) values
 ('E1',0,'Welcome Glow','Welcome drink / herbal tea saat kunjungan',10,200,false,'Approved',6000,1),
 ('E2',0,'Comfort Add-on','Customized juice sederhana / comfort add-on',25,100,false,'Approved',15000,2),
 ('P1',1,'Homecare Perk','Voucher potongan produk homecare dengan cap',50,60,false,'Approved',30000,3),
 ('P2',1,'Visit Upgrade','Add-on non-medical experience saat kunjungan',75,40,false,'Approved',45000,4),
 ('S1',2,'Signature Add-on','Booster ringan / add-on berbiaya terkontrol, dengan persetujuan dokter',100,20,true,'Approved',70000,5),
 ('S2',2,'Homecare Bundle Perk','Voucher produk dengan SKU dan margin terpilih',125,20,false,'Draft',null,6),
 ('D1',3,'Premium Care Perk','Voucher treatment dengan batas subsidi dan kuota',200,10,true,'Draft',null,7),
 ('D2',3,'Birthday Privilege','Birthday add-on / homecare benefit',225,15,false,'Draft',null,8),
 ('X1',4,'Personal Circle Perk','Personalized add-on atau voucher berdasarkan saldo aktual',300,5,true,'Draft',null,9),
 ('X2',4,'Priority Experience','Priority booking / personal coordination, non-cash privilege',0,30,false,'Approved',0,10)
on conflict (id) do nothing;

insert into public.pilot_phases (id, label, activity, output, status) values
 (0,'Minggu 1–2','Finance costing per reward, cek margin, setujui daftar transaksi eligible.','Cost sheet per item + approval Finance',0),
 (1,'Minggu 3–4','Konfigurasi POS/app: earning, carry-over, expiry, redemption, refund, audit log.','UAT dan SOP front desk',0),
 (2,'Bulan 2','Soft launch terbatas untuk member terdaftar; training admin dan komunikasi pasien.','Data transaksi dan redemption awal',0),
 (3,'Bulan 3','Evaluasi cohort, repeat visit, redemption, member feedback, cost ratio.','Keputusan scale / revise / pause',0)
on conflict (id) do nothing;

insert into public.ceo_approvals (area, title, description) values
 ('earn','Earn mechanics','1 Glowver/Rp75.000; nominal Rp1.500; carry-over sisa transaksi.'),
 ('tier','Tier rules','Lima tier; eligible spend tahun kalender; perlakuan tier di tahun baru.'),
 ('cat','Catalogue','Jenis reward, Glowvers required, retail value, actual cost, kuota, expiry, stacking.'),
 ('guard','Financial guardrail','2% hard cap; split 1,5% redemption + 0,5% reserve.'),
 ('cost','Reward costing','Finance/Operations menyetujui actual cost tiap SKU/treatment.'),
 ('sys','System & audit','Ledger, expiry reminder, refund adjustment, approval log, dashboard bulanan.'),
 ('pilot','Pilot','90 hari; evaluasi dan keputusan scale / revise / pause.')
on conflict (area) do nothing;

-- KPI CONTOH: 11 bulan lalu s.d. bulan ini (relatif terhadap tanggal hari ini)
insert into public.kpi_baseline (month, revenue, issued, redeemed, cost, reserve, outstanding, active_members, repeat_rate, is_sample)
select (date_trunc('month', current_date) - make_interval(months => v.ago))::date,
       v.revenue, v.issued, v.redeemed, v.cost, v.reserve, v.outstanding, v.members, v.repeat_rate, true
from (values
 (11,172000000,2290, 610, 514000,260000,4100,268,0.29),
 (10,180000000,2400, 820, 684000,270000,5400,284,0.30),
 ( 9,191000000,2546,1010, 866000,280000,6600,301,0.31),
 ( 8,198000000,2640,1180, 987000,300000,7650,318,0.32),
 ( 7,205000000,2733,1290,1125000,310000,8350,333,0.33),
 ( 6,211000000,2813,1380,1284000,320000,8900,345,0.33),
 ( 5,216000000,2880,1500,1506000,330000,9300,360,0.34),
 ( 4,222000000,2960,1620,1769000,340000,9550,372,0.35),
 ( 3,226000000,3013,1720,2000000,350000,9700,385,0.36),
 ( 2,231000000,3080,1810,2297000,360000,9800,396,0.37),
 ( 1,234000000,3120,1860,2391000,370000,9830,405,0.37),
 ( 0,236400000,3152,1904,2240000,380000,9860,412,0.38)
) as v(ago, revenue, issued, redeemed, cost, reserve, outstanding, members, repeat_rate)
on conflict (month) do nothing;

-- Sebelum go-live dengan data asli, hapus angka contoh:
--   delete from public.kpi_baseline where is_sample;


-- =====================================================================
-- BAGIAN 5 · Alat admin (dijalankan dari SQL Editor Supabase, bukan dari website)
-- =====================================================================

-- Menghubungkan akun yang sudah dibuat di Authentication → Users ke Dermière Circle.
-- Contoh staf  : select daftarkan_akun('fd.rina@circle.dermiere.local', 'fd.rina', 'Rina Kartika', 'frontdesk');
-- Contoh pasien: select daftarkan_akun('dewi.k@circle.dermiere.local', 'dewi.k', 'Dewi Kartika', 'pasien', '0812xxxx');
-- Role: pasien | frontdesk | dokter | finance | ceo
create or replace function public.daftarkan_akun(p_email text, p_username text, p_nama text, p_role text,
                                                 p_hp text default null, p_member_id text default null)
returns text language plpgsql security definer set search_path = public, auth as $$
declare uid uuid; mid text := p_member_id; nxt int;
begin
  if p_role not in ('pasien','frontdesk','dokter','finance','ceo') then
    raise exception 'Role tidak dikenal: %. Pilih pasien/frontdesk/dokter/finance/ceo', p_role;
  end if;
  select id into uid from auth.users where lower(email) = lower(trim(p_email));
  if uid is null then
    raise exception 'Akun % belum ada. Buat dulu di Authentication → Users → Add user.', p_email;
  end if;
  if p_role = 'pasien' and mid is null then
    select id into mid from public.members where full_name = p_nama and coalesce(phone,'') = coalesce(p_hp,'') limit 1;
    if mid is null then
      select coalesce(max(nullif(regexp_replace(id, '\D', '', 'g'), '')::int), 0) + 1 into nxt from public.members;
      mid := 'DC-' || lpad(nxt::text, 4, '0');
      insert into public.members(id, full_name, phone, ref_code)
      values (mid, p_nama, p_hp, upper(left(split_part(p_username, '.', 1), 10)) || '-GLOW' || lpad((nxt % 100)::text, 2, '0'));
    end if;
  end if;
  insert into public.profiles(id, username, full_name, role, member_id)
  values (uid, lower(p_username), p_nama, p_role, case when p_role = 'pasien' then mid end)
  on conflict (id) do update set username = excluded.username, full_name = excluded.full_name,
                                 role = excluded.role, member_id = excluded.member_id;
  return format('OK: %s terdaftar sebagai %s%s', p_username, p_role, case when mid is not null and p_role = 'pasien' then ' (member ' || mid || ')' else '' end);
end $$;

-- Mengisi data DEMO (sama seperti prototype). Buat dulu 8 akun demo di Authentication → Users:
--   anisa, budi, clara, dimas, fd.rina, dr.maya, fin.dewi, ceo   (email: <nama>@circle.dermiere.local)
-- lalu jalankan:  select isi_data_demo();
create or replace function public.isi_data_demo() returns text
language plpgsql security definer set search_path = public, auth as $$
declare d text := '@circle.dermiere.local'; ys date := date_trunc('year', current_date)::date; fd uuid; hasil text := '';
begin
  -- akun staf
  perform public.daftarkan_akun(u || d, u, n, r)
  from (values ('fd.rina','Rina Kartika','frontdesk'), ('dr.maya','dr. Maya Lestari','dokter'),
               ('fin.dewi','Dewi Anggraini','finance'), ('ceo','CEO Dermière Lite','ceo')) s(u, n, r)
  where exists (select 1 from auth.users where lower(email) = s.u || d);
  select id into fd from public.profiles where username = 'fd.rina';

  -- member demo
  insert into public.members(id, full_name, phone, ref_code) values
    ('DC-0127','Anisa Rahma','0812-8800-1271','ANISA-GLOW27'), ('DC-0208','Budi Santoso','0813-2208-0412','BUDI-GLOW08'),
    ('DC-0033','Clara Wijaya','0811-3300-7788','CLARA-GLOW33'), ('DC-0311','Dimas Pratama','0857-3110-2290','DIMAS-GLOW11')
  on conflict (id) do nothing;
  perform public.daftarkan_akun(u || d, u, n, 'pasien', null, m)
  from (values ('anisa','Anisa Rahma','DC-0127'), ('budi','Budi Santoso','DC-0208'),
               ('clara','Clara Wijaya','DC-0033'), ('dimas','Dimas Pratama','DC-0311')) s(u, n, m)
  where exists (select 1 from auth.users where lower(email) = s.u || d);

  if exists (select 1 from public.transactions where member_id in ('DC-0127','DC-0208','DC-0033','DC-0311')) then
    return 'Akun demo diperbarui. Data transaksi demo sudah ada, tidak dibuat ulang.';
  end if;

  -- transaksi, Glowvers, mutasi (tanggal relatif hari ini, tidak sebelum 1 Januari tahun berjalan)
  with t(mid, amt, descr, pts, ago, sisa) as (values
    ('DC-0127',3200000,'Paket facial brightening',42,300,17), ('DC-0127',2275000,'Chemical peel',31,270,31),
    ('DC-0127',3375000,'Laser toning',45,190,45),            ('DC-0127',1000000,'Serum homecare',13,80,13),
    ('DC-0208',1500000,'Acne facial',20,300,20),             ('DC-0208',1650000,'Microneedling',22,160,22),
    ('DC-0208',1050000,'Sunscreen + toner',14,18,14),
    ('DC-0033',8250000,'Paket rejuvenation',110,320,10),     ('DC-0033',7200000,'Skin booster',96,210,96),
    ('DC-0033',6050000,'Paket laser 3x',80,70,80),
    ('DC-0311',1200000,'Konsultasi + facial',16,40,16)),
  tt as (select *, greatest(current_date - ago, ys) as tgl from t),
  a as (insert into public.transactions(member_id, tx_date, amount, description, pts, created_by)
        select mid, tgl, amt, descr, pts, fd from tt returning 1),
  b as (insert into public.glowvers_lots(member_id, earned_on, description, pts, remaining)
        select mid, tgl, descr, pts, sisa from tt returning 1)
  insert into public.ledger(member_id, entry_date, description, pts, kind)
  select mid, tgl, 'Transaksi: ' || descr, pts, 'earn' from tt;

  -- reward yang sudah dipakai & klaim berjalan
  insert into public.ledger(member_id, entry_date, description, pts, kind) values
    ('DC-0127', greatest(current_date - 250, ys), 'Tukar: Comfort Add-on', -25, 'redeem'),
    ('DC-0033', greatest(current_date - 120, ys), 'Tukar: Visit Upgrade', -75, 'redeem'),
    ('DC-0033', greatest(current_date - 100, ys), 'Tukar: Comfort Add-on', -25, 'redeem');
  insert into public.claims(member_id, item_id, claim_date, status, approved_on, cost, decided_by) values
    ('DC-0127','E2', greatest(current_date - 250, ys), 'Dipakai', greatest(current_date - 250, ys), 15000, fd),
    ('DC-0033','P2', greatest(current_date - 120, ys), 'Dipakai', greatest(current_date - 120, ys), 45000, fd),
    ('DC-0033','E2', greatest(current_date - 100, ys), 'Dipakai', greatest(current_date - 100, ys), 15000, fd);
  insert into public.claims(member_id, item_id, claim_date, status) values
    ('DC-0208','P1', current_date - 2, 'Diajukan'),
    ('DC-0033','S1', current_date - 1, 'Menunggu dokter');
  update public.members set carry = case id when 'DC-0127' then 25000 when 'DC-0033' then 50000 else 0 end
  where id in ('DC-0127','DC-0208','DC-0033','DC-0311');

  select string_agg(username, ', ' order by username) into hasil from public.profiles;
  return 'Data demo siap. Akun terdaftar: ' || coalesce(hasil, '-');
end $$;

revoke execute on function public.daftarkan_akun(text, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function public.isi_data_demo() from public, anon, authenticated;
