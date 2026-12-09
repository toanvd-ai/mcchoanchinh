-- Kho MCC & hoàn tiền — schema khởi tạo
-- Dữ liệu tham chiếu (MCC, thương hiệu, thẻ, luật) ai cũng đọc được.
-- Dữ liệu người dùng (ví thẻ, đóng góp) chỉ chủ sở hữu đọc/ghi (RLS).

-- Supabase đặt extension trong schema "extensions"
create schema if not exists extensions;
create extension if not exists pg_trgm with schema extensions;
create extension if not exists unaccent with schema extensions;

-- Hàm bỏ dấu dùng được trong index (unaccent mặc định không IMMUTABLE)
create or replace function public.f_unaccent(text) returns text
  language sql immutable parallel safe as
$$ select lower(extensions.unaccent('extensions.unaccent'::regdictionary, replace($1, 'đ', 'd'))) $$;

-- ---------- Dữ liệu tham chiếu ----------
create table mcc_codes (
  mcc text primary key,               -- '5411' hoặc dải '3000-3302'
  domain text not null,               -- Mua sắm | Di chuyển | Giáo dục | Du lịch | Bảo hiểm | ...
  grp text,
  name_vi text not null,
  name_en text,
  note text,
  sources text
);

create table banks (
  name text primary key
);

create table cards (
  id text primary key,                -- 'tpb-evo'
  bank text not null references banks(name),
  name text not null,
  network text,
  benefit text,
  annual_fee text,
  fee_waiver text,
  fx_fee text,
  status text,
  url text,
  sources text
);

create table merchants (
  id bigserial primary key,
  brand text not null,
  aliases text[] not null default '{}',
  domain text,
  confidence text,
  channel text,
  note text,
  created_at timestamptz not null default now()
);
create index merchants_brand_trgm on merchants using gin (f_unaccent(brand) extensions.gin_trgm_ops);

create table merchant_mcc (
  id bigserial primary key,
  merchant_id bigint not null references merchants(id) on delete cascade,
  mcc text not null,
  is_primary boolean not null default false,
  channel text,                        -- MCC có thể khác giữa tại quầy / online
  confidence text,                     -- Cao | Trung bình | Thấp | Suy luận | Cao (mã chuẩn)
  confirmations int not null default 0,
  sources text,
  recorded_at date
);
create index merchant_mcc_merchant on merchant_mcc (merchant_id);

create table cashback_rules (
  id text primary key,
  card_id text not null references cards(id) on delete cascade,
  label text not null,
  domain text,
  rule jsonb not null,                 -- toàn bộ luật theo kiểu Rule trong lib/cashback/types.ts
  verified boolean not null default false,
  effective_from date,
  effective_to date,
  pdf_url text
);

create table card_selectable (
  card_id text primary key references cards(id) on delete cascade,
  max_select int not null,
  options jsonb not null,
  how_to text
);

create table exclusions (
  id bigserial primary key,
  cards jsonb not null,                -- "*" hoặc mảng mã thẻ
  mcc jsonb not null,
  label text not null,
  sources text
);

-- ---------- Dữ liệu người dùng ----------
create table profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  calendar_token uuid not null default gen_random_uuid() unique,  -- link lịch ICS bí mật
  created_at timestamptz not null default now()
);

create table user_cards (
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  card_id text not null references cards(id),
  nickname text,
  last4 text check (last4 ~ '^[0-9]{4}$'),    -- chỉ 4 số cuối, KHÔNG lưu số thẻ đầy đủ
  statement_day int check (statement_day between 1 and 31),
  due_day int check (due_day between 1 and 31),
  selected text[] not null default '{}',
  month_spend bigint,
  prev_statement_spend bigint,
  created_at timestamptz not null default now()
);
create index user_cards_user on user_cards (user_id);

create table contributions (                  -- người dùng báo MCC thực tế từ hóa đơn / sao kê
  id bigserial primary key,
  user_id uuid references auth.users(id) on delete set null,
  merchant_name text not null,
  mcc text not null,
  channel text,
  bank text,
  evidence text,
  status text not null default 'pending',      -- pending | approved | rejected
  created_at timestamptz not null default now()
);

-- ---------- RLS ----------
alter table mcc_codes enable row level security;
alter table banks enable row level security;
alter table cards enable row level security;
alter table merchants enable row level security;
alter table merchant_mcc enable row level security;
alter table cashback_rules enable row level security;
alter table card_selectable enable row level security;
alter table exclusions enable row level security;
alter table profiles enable row level security;
alter table user_cards enable row level security;
alter table contributions enable row level security;

create policy "public read" on mcc_codes for select using (true);
create policy "public read" on banks for select using (true);
create policy "public read" on cards for select using (true);
create policy "public read" on merchants for select using (true);
create policy "public read" on merchant_mcc for select using (true);
create policy "public read" on cashback_rules for select using (true);
create policy "public read" on card_selectable for select using (true);
create policy "public read" on exclusions for select using (true);

create policy "own profile" on profiles for all using (auth.uid() = id) with check (auth.uid() = id);
create policy "own cards" on user_cards for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "insert own contribution" on contributions for insert with check (auth.uid() = user_id);
create policy "read own contribution" on contributions for select using (auth.uid() = user_id);

-- Tạo profile khi có người dùng mới
create or replace function public.handle_new_user() returns trigger
  language plpgsql security definer set search_path = public as
$$ begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', new.email));
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Tìm thương hiệu theo tên không dấu (dùng cho app khi chuyển sang đọc từ DB)
create or replace function public.search_merchants(q text, max_rows int default 20)
returns setof merchants language sql stable set search_path = public, extensions as
$$
  select * from merchants
  where f_unaccent(brand) % f_unaccent(q)
     or f_unaccent(brand) like '%' || f_unaccent(q) || '%'
     or exists (select 1 from unnest(aliases) a where f_unaccent(a) like '%' || f_unaccent(q) || '%')
  order by similarity(f_unaccent(brand), f_unaccent(q)) desc
  limit max_rows
$$;
