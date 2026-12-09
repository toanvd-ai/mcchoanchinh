-- DÁN TOÀN BỘ FILE NÀY VÀO SUPABASE → SQL EDITOR → RUN (chỉ chạy 1 lần trên project mới)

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

-- Link lịch ICS đọc thẻ qua calendar_token mà không cần khóa quản trị (service role).
-- Hàm chạy với quyền chủ sở hữu nhưng chỉ trả đúng các thẻ của người có token đó.
create or replace function public.calendar_cards(p_token uuid)
returns table (id bigint, card_id text, nickname text, last4 text, statement_day int, due_day int)
language sql stable security definer set search_path = public as
$$
  select uc.id, uc.card_id, uc.nickname, uc.last4, uc.statement_day, uc.due_day
  from user_cards uc
  join profiles p on p.id = uc.user_id
  where p.calendar_token = p_token
$$;

revoke all on function public.calendar_cards(uuid) from public;
grant execute on function public.calendar_cards(uuid) to anon, authenticated;

-- Sinh tự động bởi scripts/build-data.ts — không sửa tay.
begin;
truncate merchant_mcc, merchants, cashback_rules, exclusions, card_selectable, cards, banks, mcc_codes restart identity cascade;
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5411', 'Mua sắm', 'Siêu thị & tạp hóa', 'Siêu thị, cửa hàng tạp hóa', 'Grocery Stores, Supermarkets', null, 'S2, S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5499', 'Mua sắm', 'Siêu thị & tạp hóa', 'Cửa hàng tiện lợi, thực phẩm chuyên biệt', 'Misc Food Stores – Convenience Stores & Specialty Markets', 'Cửa hàng tiện lợi (GS25…) hay ra mã này', 'S3, S6');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5300', 'Mua sắm', 'Siêu thị & tạp hóa', 'Đại siêu thị bán sỉ', 'Wholesale Clubs', null, 'S23');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5462', 'Mua sắm', 'Siêu thị & tạp hóa', 'Tiệm bánh', 'Bakeries', 'Techcombank tính vào nhóm Siêu thị', 'S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5311', 'Mua sắm', 'Bách hóa tổng hợp', 'Trung tâm thương mại, bách hóa', 'Department Stores', null, 'S13, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5310', 'Mua sắm', 'Bách hóa tổng hợp', 'Cửa hàng giảm giá', 'Discount Stores', null, 'S22, S23');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5331', 'Mua sắm', 'Bách hóa tổng hợp', 'Cửa hàng tạp hóa tổng hợp', 'Variety Stores', 'Shopee Singapore dùng mã này (tham khảo)', 'S8, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5399', 'Mua sắm', 'Bách hóa tổng hợp', 'Hàng hóa tổng hợp khác', 'Misc General Merchandise', 'TikTok Shop có lúc ra mã này (cộng đồng)', 'S6, S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5611', 'Mua sắm', 'Thời trang', 'Quần áo, phụ kiện nam', 'Men''s & Boys'' Clothing & Accessories', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5621', 'Mua sắm', 'Thời trang', 'Thời trang nữ may sẵn', 'Women''s Ready-to-Wear Stores', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5631', 'Mua sắm', 'Thời trang', 'Phụ kiện nữ', 'Women''s Accessory & Specialty Shops', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5641', 'Mua sắm', 'Thời trang', 'Quần áo trẻ em', 'Children''s & Infants'' Wear', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5651', 'Mua sắm', 'Thời trang', 'Thời trang gia đình', 'Family Clothing Stores', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5655', 'Mua sắm', 'Thời trang', 'Quần áo thể thao', 'Sports & Riding Apparel', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5661', 'Mua sắm', 'Thời trang', 'Giày dép', 'Shoe Stores', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5691', 'Mua sắm', 'Thời trang', 'Quần áo nam nữ', 'Men''s & Women''s Clothing Stores', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5699', 'Mua sắm', 'Thời trang', 'May mặc, phụ kiện khác', 'Misc Apparel & Accessory Shops', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5977', 'Mua sắm', 'Mỹ phẩm & nhà thuốc', 'Mỹ phẩm', 'Cosmetic Stores', null, 'S2');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5912', 'Mua sắm', 'Mỹ phẩm & nhà thuốc', 'Nhà thuốc', 'Drug Stores & Pharmacies', 'Nhiều thẻ xếp vào nhóm Y tế, không phải Mua sắm', 'S6, S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5732', 'Mua sắm', 'Điện tử & gia dụng', 'Cửa hàng điện tử', 'Electronics Stores', null, 'S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5722', 'Mua sắm', 'Điện tử & gia dụng', 'Đồ gia dụng', 'Household Appliance Stores', null, 'S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5045', 'Mua sắm', 'Điện tử & gia dụng', 'Máy tính, thiết bị ngoại vi', 'Computers, Peripherals & Software', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5734', 'Mua sắm', 'Điện tử & gia dụng', 'Phần mềm máy tính', 'Computer Software Stores', 'Techcombank Visa Signature loại trừ', 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5712', 'Mua sắm', 'Nhà cửa', 'Nội thất', 'Furniture, Home Furnishings & Equipment', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5719', 'Mua sắm', 'Nhà cửa', 'Đồ trang trí nhà', 'Misc Home Furnishing Specialty Stores', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5200', 'Mua sắm', 'Nhà cửa', 'Kho vật liệu gia đình', 'Home Supply Warehouse Stores', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5251', 'Mua sắm', 'Nhà cửa', 'Đồ kim khí', 'Hardware Stores', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5944', 'Mua sắm', 'Trang sức', 'Trang sức, đồng hồ', 'Jewelry, Watch, Clock & Silverware Stores', 'VIB, Techcombank Spark tính Mua sắm/Thời trang; ACB, VietinBank loại trừ', 'S13, S22, S24, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5094', 'Mua sắm', 'Trang sức', 'Đá quý, kim loại quý, đồng hồ', 'Precious Stones & Metals, Watches & Jewelry', 'ACB loại trừ (nhóm trang sức)', 'S13');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7631', 'Mua sắm', 'Trang sức', 'Sửa đồng hồ, trang sức', 'Watch, Clock & Jewelry Repair', 'ACB loại trừ (nhóm trang sức)', 'S13');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5942', 'Mua sắm', 'Sách, thể thao & quà', 'Nhà sách', 'Book Stores', 'VietinBank tính vào Giáo dục', 'S12, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5943', 'Mua sắm', 'Sách, thể thao & quà', 'Văn phòng phẩm', 'Stationery, Office & School Supply Stores', 'VietinBank tính vào Giáo dục', 'S12, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5941', 'Mua sắm', 'Sách, thể thao & quà', 'Dụng cụ thể thao', 'Sporting Goods Stores', null, 'S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5945', 'Mua sắm', 'Sách, thể thao & quà', 'Đồ chơi, sở thích', 'Hobby, Toy & Game Shops', 'Techcombank loại trừ; VIB tính vào Mua sắm', 'S1, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5947', 'Mua sắm', 'Sách, thể thao & quà', 'Quà tặng, lưu niệm', 'Gift, Card, Novelty & Souvenir Shops', null, 'S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5262', 'Mua sắm', 'Mua sắm online', 'Sàn thương mại điện tử', 'Marketplaces', 'Mã mới; Home Credit tính là TMĐT', 'S6, S14, S23');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5964', 'Mua sắm', 'Mua sắm online', 'Bán hàng qua catalog', 'Direct Marketing – Catalog Merchant', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5969', 'Mua sắm', 'Mua sắm online', 'Tiếp thị trực tiếp khác', 'Direct Marketing – Other Direct Marketers', 'Techcombank Visa Signature loại trừ', 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5999', 'Mua sắm', 'Mua sắm online', 'Bán lẻ chuyên biệt khác', 'Misc & Specialty Retail Stores', 'Techcombank loại trừ; VIB tính vào Mua sắm', 'S1, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5309', 'Mua sắm', 'Miễn thuế', 'Cửa hàng miễn thuế', 'Duty Free Stores', 'Có thẻ tính vào Du lịch', 'S23');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4121', 'Di chuyển', 'Xe công nghệ & taxi', 'Taxi, xe công nghệ', 'Taxicabs & Limousines', 'Grab thường ra mã này; Techcombank Signature xếp vào Du lịch', 'S1, S3, S6');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4111', 'Di chuyển', 'Giao thông công cộng', 'Vận tải hành khách nội đô (metro, buýt, phà)', 'Local & Suburban Commuter Passenger Transportation incl. Ferries', null, 'S2, S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4131', 'Di chuyển', 'Giao thông công cộng', 'Xe khách, xe buýt', 'Bus Lines', null, 'S1, S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4112', 'Di chuyển', 'Giao thông công cộng', 'Đường sắt chở khách', 'Passenger Railways', null, 'S1, S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4789', 'Di chuyển', 'Giao thông công cộng', 'Dịch vụ vận chuyển khác', 'Transportation Services – Not Elsewhere Classified', null, 'S1, S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4784', 'Di chuyển', 'Phí đường', 'Phí cầu đường (ETC)', 'Tolls & Bridge Fees', 'Sacombank xếp vào nhóm MCC đặc biệt', 'S3');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5541', 'Di chuyển', 'Xăng dầu', 'Cây xăng', 'Service Stations', null, 'S10, S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5542', 'Di chuyển', 'Xăng dầu', 'Trụ bơm xăng tự động', 'Automated Fuel Dispensers', null, 'S3, S10, S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5172', 'Di chuyển', 'Xăng dầu', 'Xăng dầu (bán buôn)', 'Petroleum & Petroleum Products', 'Techcombank tính vào nhóm Xăng dầu', 'S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5983', 'Di chuyển', 'Xăng dầu', 'Đại lý nhiên liệu (gas, dầu)', 'Fuel Dealers – Fuel Oil, Wood, Coal & LPG', 'Techcombank tính vào nhóm Xăng dầu', 'S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5552', 'Di chuyển', 'Sạc xe điện', 'Trạm sạc xe điện', 'Electric Vehicle Charging', 'Mã mới; Techcombank tính vào nhóm Xăng dầu', 'S11');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7523', 'Di chuyển', 'Gửi xe', 'Bãi gửi xe', 'Parking Lots, Parking Meters & Garages', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7512', 'Di chuyển', 'Thuê xe', 'Thuê ô tô', 'Automobile Rental Agency', 'Techcombank Signature xếp vào Du lịch', 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7513', 'Di chuyển', 'Thuê xe', 'Thuê xe tải', 'Truck & Utility Trailer Rentals', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7538', 'Di chuyển', 'Bảo dưỡng xe', 'Sửa chữa, bảo dưỡng xe', 'Automotive Service Shops (Non-Dealer)', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7542', 'Di chuyển', 'Bảo dưỡng xe', 'Rửa xe', 'Car Washes', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5533', 'Di chuyển', 'Bảo dưỡng xe', 'Phụ tùng ô tô', 'Automotive Parts & Accessories Stores', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5532', 'Di chuyển', 'Bảo dưỡng xe', 'Lốp xe', 'Automotive Tire Stores', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5511', 'Di chuyển', 'Mua xe', 'Đại lý ô tô', 'Car & Truck Dealers (New & Used)', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5571', 'Di chuyển', 'Mua xe', 'Cửa hàng xe máy', 'Motorcycle Shops & Dealers', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8211', 'Giáo dục', 'Phổ thông', 'Trường tiểu học, THCS, THPT', 'Elementary & Secondary Schools', null, 'S3, S4, S5');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8220', 'Giáo dục', 'Đại học', 'Đại học, cao đẳng', 'Colleges, Universities, Professional Schools & Junior Colleges', null, 'S3, S4, S16');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8299', 'Giáo dục', 'Trung tâm đào tạo', 'Trung tâm đào tạo, ngoại ngữ, kỹ năng', 'Schools & Educational Services – Not Elsewhere Classified', 'Techcombank tính học phí ở 8211, 8220, 8299', 'S4, S16, S17');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8241', 'Giáo dục', 'Trung tâm đào tạo', 'Đào tạo từ xa', 'Correspondence Schools', null, 'S12, S24, S26');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8244', 'Giáo dục', 'Trung tâm đào tạo', 'Trường kinh doanh, thư ký', 'Business & Secretarial Schools', null, 'S5, S17');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8249', 'Giáo dục', 'Trung tâm đào tạo', 'Trường nghề', 'Vocational & Trade Schools', null, 'S5, S17');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('8351', 'Giáo dục', 'Mầm non', 'Nhà trẻ, mầm non', 'Child Care Services', 'MSB, Woori, VietinBank tính vào Giáo dục; thẻ khác cần kiểm tra thể lệ', 'S5, S12, S16, S26');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5111', 'Giáo dục', 'Sách & dụng cụ học tập', 'Văn phòng phẩm (bán buôn)', 'Stationery, Office Supplies & Printing/Writing Paper', 'VietinBank tính vào Giáo dục', 'S12');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5192', 'Giáo dục', 'Sách & dụng cụ học tập', 'Sách, báo, tạp chí', 'Books, Periodicals & Newspapers', 'VietinBank tính vào Giáo dục', 'S12');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4511', 'Du lịch', 'Hàng không', 'Hãng hàng không (chung)', 'Airlines & Air Carriers – Not Elsewhere Classified', 'Vietnam Airlines, Vietjet, Bamboo thường ra mã này', 'S1, S6, S22, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('3000-3302', 'Du lịch', 'Hàng không', 'Mã riêng từng hãng bay', 'Airlines (carrier-specific codes)', 'Danh sách đầy đủ trong tài liệu Techcombank', 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4582', 'Du lịch', 'Hàng không', 'Sân bay, nhà ga', 'Airports, Flying Fields & Airport Terminals', null, 'S23');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7011', 'Du lịch', 'Lưu trú', 'Khách sạn, resort', 'Lodging – Hotels, Motels, Resorts', null, 'S1, S2, S22, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('3501-3836', 'Du lịch', 'Lưu trú', 'Mã riêng chuỗi khách sạn', 'Lodging – hotel chain codes', 'VIB tính cả nhóm 3501–3998 vào Du lịch', 'S1, S22');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7012', 'Du lịch', 'Lưu trú', 'Nghỉ dưỡng chia sẻ thời gian', 'Timeshares', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7032', 'Du lịch', 'Lưu trú', 'Trại thể thao, giải trí', 'Sporting & Recreational Camps', 'Techcombank Spark tính vào Giải trí', 'S2, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7033', 'Du lịch', 'Lưu trú', 'Khu cắm trại', 'Trailer Parks & Campgrounds', 'Techcombank Spark tính vào Giải trí', 'S2, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4722', 'Du lịch', 'Đại lý & tour', 'Đại lý du lịch, OTA, tour', 'Travel Agencies & Tour Operators', 'Agoda, Traveloka, Airbnb (cộng đồng)', 'S1, S2, S6, S22, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5962', 'Du lịch', 'Đại lý & tour', 'Bán dịch vụ du lịch trực tiếp', 'Direct Marketing – Travel-Related Arrangement Services', null, 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4411', 'Du lịch', 'Tàu biển', 'Du thuyền, tàu biển', 'Steamship & Cruise Lines', null, 'S1');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7991', 'Du lịch', 'Tham quan', 'Điểm tham quan, triển lãm', 'Tourist Attractions & Exhibits', 'Techcombank Spark tính vào Giải trí', 'S2, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('7996', 'Du lịch', 'Tham quan', 'Công viên giải trí', 'Amusement Parks, Carnivals, Circuses', 'Vinpearl có lúc ra mã này (cộng đồng)', 'S2, S6, S25');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('3351-3500', 'Du lịch', 'Thuê xe', 'Mã riêng hãng thuê xe', 'Car Rental Agencies (company-specific codes)', null, 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('6300', 'Bảo hiểm', 'Bảo hiểm', 'Bán bảo hiểm, phí bảo hiểm', 'Insurance Sales, Underwriting & Premiums', 'MSB, LPBank, VPBank tính vào Bảo hiểm', 'S3, S16, S17, S18');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5960', 'Bảo hiểm', 'Bảo hiểm', 'Bảo hiểm bán trực tiếp / online', 'Direct Marketing – Insurance Services', 'VPBank tính vào Bảo hiểm; Techcombank loại trừ', 'S1, S3, S5, S18, S21');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('6381', 'Bảo hiểm', 'Bảo hiểm', 'Phí bảo hiểm (Mastercard)', 'Insurance Premiums', 'LPBank tính vào Bảo hiểm', 'S17');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('6399', 'Bảo hiểm', 'Bảo hiểm', 'Bảo hiểm khác (Mastercard)', 'Insurance – Not Elsewhere Classified', 'Cần xác minh', 'S7');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('4829', 'Loại trừ', 'Ví & chuyển tiền', 'Chuyển tiền, nạp ví điện tử', 'Money Orders / Wire Transfer', 'Hầu hết thẻ không hoàn', 'S1, S6');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('6012', 'Loại trừ', 'Ví & chuyển tiền', 'Tổ chức tài chính (trả nợ)', 'Financial Institutions – Merchandise, Services', 'HSBC loại trừ', 'S63');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5812', 'Khác', 'Ăn uống', 'Nhà hàng', 'Eating Places, Restaurants', null, 'S63');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5813', 'Khác', 'Ăn uống', 'Quán bar, pub', 'Drinking Places (Bars, Taverns)', null, 'S63');
insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values ('5814', 'Khác', 'Ăn uống', 'Đồ ăn nhanh, cà phê', 'Fast Food Restaurants', null, 'S63');
insert into banks (name) values ('Techcombank');
insert into banks (name) values ('VIB');
insert into banks (name) values ('Cake by VPBank');
insert into banks (name) values ('TPBank');
insert into banks (name) values ('HSBC');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-spark', 'Techcombank', 'Techcombank Spark', 'Mastercard Platinum', 'Hoàn điểm U-Point theo nhóm tự chọn', '699.000', 'Hoàn năm đầu nếu chi ≥1,5 triệu trong 30 ngày; từ năm 2 hoàn nếu năm trước chi ≥120 triệu', '2,59%', 'Đang phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung/techcombank-spark', 'S30');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-everyday', 'Techcombank', 'Techcombank Everyday', 'Visa', 'Hoàn điểm mua sắm online', '599.000', 'Hoàn năm đầu nếu chi ≥1,5 triệu trong 30 ngày', '2,95%', 'Đang phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung', 'S31, S33');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-style', 'Techcombank', 'Techcombank Style', 'Visa', 'Hoàn điểm TMĐT', '899.000', 'Thẻ hiện hữu', '2,59%', 'Ngưng phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung', 'S31, S33');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-visa-eco', 'Techcombank', 'Techcombank Visa Eco', 'Visa', 'Hoàn điểm bảo hiểm, giáo dục', '599.000', 'Miễn phí theo thể lệ', null, 'Đang phát hành', 'https://techcombank.com/thong-tin/blog/the-tin-dung-techcombank-visa-eco', 'S31, S33');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-visa-signature', 'Techcombank', 'Techcombank Visa Signature', 'Visa Signature', 'Hoàn tiền theo lĩnh vực', '1.499.000', 'Miễn cho Priority/Private; KH khác hoàn năm đầu nếu chi ≥5 triệu trong 30 ngày', '1,1%', 'Đang phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung/techcombank-visa-signature', 'S32');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-priority-signature', 'Techcombank', 'Techcombank Priority Visa Signature', 'Visa Signature', 'Hoàn tiền theo lĩnh vực', 'Miễn phí (hội viên Priority)', 'Chỉ cho hội viên Priority', '1,1%', 'Đang phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung/techcombank-priority-visa-signature', 'S31');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tcb-vna-platinum', 'Techcombank', 'Vietnam Airlines Techcombank Visa Platinum', 'Visa Platinum', 'Tích dặm Bông Sen Vàng (không hoàn tiền)', '990.000', 'Hoàn năm đầu nếu chi ≥3 triệu trong 30 ngày', '2,59%', 'Đang phát hành', 'https://techcombank.com/khach-hang-ca-nhan/chi-tieu/the/the-tin-dung', 'S33, S34');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-one-gold', 'VIB', 'VIB One Card – Gold', 'Hạng Gold', 'Hoàn tiền theo danh mục tự chọn (1/5)', '999.000', 'Miễn cho KH Premier; hoàn phí năm đầu theo CT mở thẻ', 'Theo biểu phí', 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung/vib-one-card', 'S35, S36');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-one-platinum', 'VIB', 'VIB One Card – Platinum', 'Hạng Platinum', 'Hoàn tiền theo danh mục tự chọn (2/5)', '1.999.000', 'Miễn cho KH Priority', '3%', 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung/vib-one-card', 'S35, S36, S41');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-one-signature', 'VIB', 'VIB One Card – Signature', 'Hạng Signature', 'Hoàn tiền theo danh mục tự chọn (3/5)', '2.999.000', 'Hoàn phí theo số dư & chi tiêu năm (tối đa 3 triệu)', '0% trong 3 kỳ đầu, sau đó 1%', 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung/vib-one-card', 'S35, S36');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-max-card', 'VIB', 'VIB Max Card', 'Gói hội viên', 'Hoàn tiền theo gói hội viên + danh mục', 'Miễn phí thường niên (thu phí hội viên)', 'Hoàn phí hội viên nếu chi bình quân 3 kỳ: Plus >30 triệu, Pro >50 triệu', null, 'Đang phát hành', 'https://www.vib.com.vn/vn/max-card', 'S37, S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-cash-back', 'VIB', 'VIB Cash Back', 'Mastercard', 'Hoàn tiền theo danh mục đăng ký', '899.000', 'Miễn năm đầu khi đạt điều kiện chi tiêu', null, 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung', 'S38, S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-family-link', 'VIB', 'VIB Family Link', 'Visa', 'Hoàn điểm Giáo dục / Y tế / Bảo hiểm (chọn 1)', '899.000', 'Giảm 50% phí trọn đời cho 2 thẻ chính mở cùng lúc', null, 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung/vib-family-link', 'S39, S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-ivy', 'VIB', 'VIB Ivy Card', null, 'Tích điểm 1% mọi giao dịch', 'Miễn phí trọn đời', null, null, 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung', 'S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-rewards-unlimited', 'VIB', 'VIB Rewards Unlimited', null, 'Tích điểm không giới hạn', null, null, null, 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung', 'S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-travel-elite', 'VIB', 'VIB Travel Élite', null, 'Tích điểm / dặm du lịch', null, null, '0%', 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung', 'S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-premier-boundless', 'VIB', 'VIB Premier Boundless', null, 'Tích điểm (x2 khi chi ≥10 triệu/kỳ)', null, null, null, 'Đang phát hành', 'https://www.vib.com.vn/vn/the-tin-dung/vib-premier-boundless/chuong-trinh-dam-thuong', 'S40');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('vib-priority-signature', 'VIB', 'VIB Priority Signature', 'Visa Signature', 'Hoàn tiền đến 10,8 triệu/năm', null, 'Dành cho KH ưu tiên', '1,1%', 'Đang phát hành', 'https://www.vib.com.vn/vn/khach-hang-uu-tien', 'S41');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('cake-standard', 'Cake by VPBank', 'Cake 2in1 – Standard (Freedom)', 'Visa', 'Hoàn tiền 20% nhiều ngành hàng', '399.000 + VAT (cần xác minh)', 'Hoàn phí khi chi tiêu đủ điều kiện', null, 'Đang phát hành', 'https://cake.vn/the/the-cake-2in1', 'S43, S44, S45, S47');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('cake-premium', 'Cake by VPBank', 'Cake 2in1 – Premium', 'Visa', 'Tự chọn nhóm ngành hoàn tiền', 'Cần xác minh', null, null, 'Đang phát hành (từ 08/2026)', 'https://cake.vn/the/the-cake-2in1', 'S46, S47');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('cake-be', 'Cake by VPBank', 'Be Cake 2in1', 'Đồng thương hiệu Be', 'Hoàn 20% chi tiêu tại app Be', 'Cần xác minh', null, null, 'Đang phát hành', 'https://cake.vn/the-tin-dung', 'S43');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('cake-vieon', 'Cake by VPBank', 'VieON Cake 2in1', 'Đồng thương hiệu VieON', 'Hoàn 20% chi tiêu tại app VieON', 'Cần xác minh', null, null, 'Đang phát hành', 'https://cake.vn/the-tin-dung', 'S43, S44');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('cake-tudo', 'Cake by VPBank', 'Thẻ Tự Do 2in1', 'Đồng thương hiệu Vietnam Post', 'Hoàn 20% chi tiêu tại app đối tác', 'Cần xác minh', null, null, 'Đang phát hành', 'https://cake.vn/the-tin-dung', 'S43, S48');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tpb-evo', 'TPBank', 'TPBank EVO', 'Visa', 'Hoàn tiền chi tiêu online', 'Cần xác minh', 'Miễn phí năm đầu nếu có 3 giao dịch trong 90 ngày', null, 'Đang phát hành', 'https://tpb.vn/the-tin-dung-evo', 'S52, S53, S54');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tpb-jcb-cashback', 'TPBank', 'TPBank JCB Cashback', 'JCB Platinum', 'Hoàn tiền ẩm thực', 'Cần xác minh', 'Hoàn phí năm đầu khi chi ≥1,5 triệu trong 45 ngày', null, 'Đang phát hành', null, 'S56, S57');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tpb-world-mc', 'TPBank', 'TPBank World Mastercard', 'Mastercard World', 'Hoàn tiền y tế, giáo dục', 'Cần xác minh', null, null, 'Đang phát hành', null, 'S58');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tpb-visa-signature', 'TPBank', 'TPBank Visa Signature', 'Visa Signature', 'Hoàn tiền khách sạn, nghỉ dưỡng', 'Cần xác minh', null, '0,95%', 'Đang phát hành', null, 'S59');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('tpb-visa-platinum', 'TPBank', 'TPBank Visa Platinum', 'Visa Platinum', 'Ưu đãi theo chương trình', 'Cần xác minh', null, null, 'Đang phát hành', null, 'S59');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('hsbc-live-plus', 'HSBC', 'HSBC Live+', 'Visa Platinum', 'Hoàn tiền ẩm thực, mua sắm', '800.000 (cần xác minh)', 'Miễn phí năm đầu theo CT mở thẻ', 'Cần xác minh', 'Đang phát hành', 'https://www.hsbc.com.vn/the-tin-dung/', 'S62, S63, S70');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('hsbc-cashback', 'HSBC', 'HSBC Visa Signature Cash Back', 'Visa Signature', 'Hoàn tiền siêu thị & tạp hóa', '800.000', 'Miễn phí năm đầu theo CT mở thẻ', '3,25–3,5%', 'Đang phát hành', 'https://hsbc.com.vn/en-vn/credit-cards/products/cashback/', 'S64, S65, S66, S70');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('hsbc-travelone', 'HSBC', 'HSBC TravelOne', 'Mastercard', 'Tích điểm đổi dặm bay / điểm khách sạn', '1.500.000', null, '1,99%', 'Đang phát hành', 'https://www.hsbc.com.vn/en-vn/credit-cards/products/travelone/', 'S65, S66, S67');
insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values ('hsbc-premier-world', 'HSBC', 'HSBC Premier World Mastercard', 'Mastercard World', 'Tích điểm thưởng', 'Miễn phí (KH Premier)', 'Chỉ cho KH Premier', null, 'Đang phát hành', null, 'S68');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (1, 'WinMart / WinMart+', array['winmart', 'winmart+', 'vinmart'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Techcombank loại WinMart/WinMart+ khỏi CT hoàn tiền siêu thị (loại theo tên cửa hàng)');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (1, '5411', true, 'Trung bình', 'S6, S11', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (2, 'Co.opmart / Co.opXtra', array['coopmart', 'co.op', 'coopxtra'], 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (2, '5411', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (3, 'Bách Hóa Xanh', array['bhx', 'bach hoa xanh'], 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (3, '5411', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (4, 'GO! (Big C cũ)', array['go', 'big c', 'bigc'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Big C đã đổi tên thành GO!');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (4, '5411', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (5, 'AEON (siêu thị)', array['aeon', 'aeon mall'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Gian hàng trong AEON Mall có MCC riêng');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (5, '5411', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (6, 'Circle K', array['circlek'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Cửa hàng tiện lợi thường là 5499 — cần xác minh');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (6, '5411', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (6, '5499', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (7, 'GS25', array['gs 25'], 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (7, '5499', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (7, '5411', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (8, 'Shopee', array['shopee food', 'shopeepay'], 'Mua sắm', 'Thấp', 'Online', 'Cộng đồng ghi 7278 hoặc 5262; Shopee Singapore là 5331');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (8, '7278', true, 'Thấp', 'S6, S8, S14', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (8, '5262', false, 'Có thể gặp', 'S6, S8, S14', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (9, 'Lazada', '{}', 'Mua sắm', 'Thấp', 'Online', 'Lazada Singapore là 5311; dữ liệu VN chưa chắc');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (9, '5411', true, 'Thấp', 'S6, S8, S14', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (9, '4814', false, 'Có thể gặp', 'S6, S8, S14', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (10, 'TikTok Shop', array['tiktok'], 'Mua sắm', 'Thấp', 'Online', '7311 (quảng cáo) bị nhiều thẻ loại trừ');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (10, '7311', true, 'Thấp', 'S6, S14', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (10, '5399', false, 'Có thể gặp', 'S6, S14', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (11, 'Thế Giới Di Động', array['tgdd', 'thegioididong', 'the gioi di dong'], 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (11, '5732', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (11, '4812', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (12, 'Điện Máy Xanh', array['dmx', 'dienmayxanh'], 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (12, '5732', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (12, '4812', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (13, 'FPT Shop', array['fptshop'], 'Mua sắm', 'Thấp', 'Tại quầy', 'Tùy chi nhánh');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (13, '5732', true, 'Thấp', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (13, '5411', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (14, 'Long Châu', array['long chau', 'fpt long chau'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Nhà thuốc — nhiều thẻ tính vào Y tế');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (14, '5912', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (15, 'An Khang', array['nha thuoc an khang'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Nhà thuốc');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (15, '5912', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (16, 'Guardian', '{}', 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (16, '5912', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (17, 'Watsons', '{}', 'Mua sắm', 'Trung bình', 'Tại quầy', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (17, '5977', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (18, 'Grab (GrabBike / GrabCar)', array['grab', 'grabbike', 'grabcar'], 'Di chuyển', 'Cao', 'App', 'Một số giao dịch ra 5499');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (18, '4121', true, 'Cao', 'S6, S9', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (18, '5499', false, 'Có thể gặp', 'S6, S9', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (19, 'Nạp ví MoMo / ZaloPay / VNPay', array['momo', 'zalopay', 'vnpay', 'nap vi'], 'Loại trừ', 'Trung bình', 'App', 'Thường không được hoàn');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (19, '4829', true, 'Trung bình', 'S1, S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (19, '6012', false, 'Có thể gặp', 'S1, S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (20, 'Vietnam Airlines', array['vna', 'vietnamairlines'], 'Du lịch', 'Trung bình', 'Online / phòng vé', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (20, '4511', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (21, 'Vietjet Air', array['vietjet'], 'Du lịch', 'Trung bình', 'Online / phòng vé', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (21, '4511', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (22, 'Bamboo Airways', array['bamboo'], 'Du lịch', 'Trung bình', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (22, '4511', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (23, 'Agoda', '{}', 'Du lịch', 'Trung bình', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (23, '4722', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (24, 'Traveloka', '{}', 'Du lịch', 'Trung bình', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (24, '4722', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (25, 'Booking.com', array['booking'], 'Du lịch', 'Thấp', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (25, '4722', true, 'Thấp', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (25, '4121', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (26, 'Airbnb', '{}', 'Du lịch', 'Trung bình', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (26, '4722', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (27, 'Vinpearl', '{}', 'Du lịch', 'Trung bình', 'Tại quầy / online', 'Vui chơi thường 7996, lưu trú 7011');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (27, '7996', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (27, '7011', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (28, 'Khách sạn (đặt trên web khách sạn)', array['khach san', 'hotel', 'resort'], 'Du lịch', 'Trung bình', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (28, '7011', true, 'Trung bình', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (29, 'Hilton', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (29, '3504', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (29, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (30, 'Marriott', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (30, '3509', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (30, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (31, 'Courtyard by Marriott', array['courtyard'], 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (31, '3690', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (31, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (32, 'Sheraton', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (32, '3503', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (32, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (33, 'InterContinental', array['intercon'], 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (33, '3512', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (33, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (34, 'Crowne Plaza', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (34, '3750', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (34, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (35, 'Sofitel', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (35, '3641', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (35, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (36, 'Novotel', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (36, '3642', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (36, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (37, 'Pullman', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (37, '3519', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (37, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (38, 'Hyatt', array['park hyatt', 'grand hyatt'], 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (38, '3640', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (38, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (39, 'Shangri-La', array['shangrila'], 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (39, '3545', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (39, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (40, 'Mövenpick', array['movenpick'], 'Du lịch', 'Cao (mã chuẩn)', 'Tại quầy', 'Khách sạn ở VN có thể ra 7011 tùy POS');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (40, '3612', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (40, '7011', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (41, 'Singapore Airlines', array['sia'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (41, '3075', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (41, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (42, 'Thai Airways', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (42, '3077', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (42, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (43, 'Korean Air', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (43, '3082', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (43, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (44, 'Asiana Airlines', array['asiana'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (44, '3098', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (44, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (45, 'Cathay Pacific', array['cathay'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (45, '3099', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (45, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (46, 'Malaysia Airlines', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (46, '3100', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (46, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (47, 'Japan Airlines', array['jal'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (47, '3006', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (47, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (48, 'All Nippon Airways (ANA)', array['ana'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (48, '3161', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (48, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (49, 'EVA Air', array['eva'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (49, '3084', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (49, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (50, 'China Airlines', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (50, '3078', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (50, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (51, 'Qatar Airways', array['qatar'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (51, '3136', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (51, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (52, 'Emirates', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (52, '3026', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (52, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (53, 'Turkish Airlines', array['turkish'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (53, '3047', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (53, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (54, 'Jetstar', '{}', 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (54, '3079', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (54, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (55, 'Cebu Pacific', array['cebu'], 'Du lịch', 'Cao (mã chuẩn)', 'Online', 'Đặt qua đại lý có thể ra 4722');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (55, '3072', true, 'Cao (mã chuẩn)', 'S1', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (55, '4511', false, 'Có thể gặp', 'S1', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (56, 'Đóng phí bảo hiểm qua ví (MoMo / ZaloPay / VNPay)', array['bao hiem qua vi'], 'Bảo hiểm', 'Thấp', 'App', 'Đi qua ví thì ra MCC của ví, không phải 6300 — thường mất hoàn tiền');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (56, '4829', true, 'Thấp', 'S6', '2026-12-01');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (56, '6012', false, 'Có thể gặp', 'S6', '2026-12-01');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (57, 'Be (xe công nghệ)', array['be', 'bebike', 'becar'], 'Di chuyển', 'Cao', 'App', 'beFood tùy mã đăng ký (5812/5814)');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (57, '4121', true, 'Cao', 'S9', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (58, 'Xanh SM', array['xanhsm', 'xanh sm', 'gsm'], 'Di chuyển', 'Cao', 'App', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (58, '4121', true, 'Cao', 'S9', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (59, 'Mai Linh Taxi', array['mai linh'], 'Di chuyển', 'Suy luận', 'Tại xe / app', 'Theo mã ngành taxi; chưa có giao dịch thực tế');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (59, '4121', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (60, 'Vinasun Taxi', array['vinasun'], 'Di chuyển', 'Suy luận', 'Tại xe / app', 'Theo mã ngành taxi; chưa có giao dịch thực tế');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (60, '4121', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (61, 'Petrolimex', array['xang petrolimex'], 'Di chuyển', 'Trung bình', 'Tại quầy', 'Trả qua MoMo/QR có thể không được tính');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (61, '5541', true, 'Trung bình', 'S10, S11', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (61, '5542', false, 'Có thể gặp', 'S10, S11', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (62, 'PV Oil', array['pvoil'], 'Di chuyển', 'Suy luận', 'Tại quầy', 'Như Petrolimex; chưa có giao dịch thực tế');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (62, '5541', true, 'Suy luận', 'S10, S11', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (62, '5542', false, 'Có thể gặp', 'S10, S11', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (63, 'Trạm sạc VinFast (V-Green)', array['vinfast', 'v-green', 'sac xe dien'], 'Di chuyển', 'Suy luận', 'App / tại trạm', 'Techcombank tính 5552 vào nhóm Xăng dầu');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (63, '5552', true, 'Suy luận', 'S11', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (64, 'VETC / ePass (thu phí không dừng)', array['vetc', 'epass', 'etc'], 'Di chuyển', 'Thấp', 'App', 'Nạp qua ví ra MCC của ví (thường bị loại trừ)');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (64, '4784', true, 'Thấp', 'S3, S6', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (64, '4829', false, 'Có thể gặp', 'S3, S6', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (65, 'Metro số 1 Bến Thành – Suối Tiên', array['metro', 'metro so 1'], 'Di chuyển', 'Suy luận', 'Chạm thẻ tại cổng', 'HSBC và Techcombank có ưu đãi riêng cho tuyến này');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (65, '4111', true, 'Suy luận', 'S12', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (66, 'Tiki', '{}', 'Mua sắm', 'Thấp', 'Online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (66, '5262', true, 'Thấp', 'S14', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (67, 'Lotte Mart', array['lotte'], 'Mua sắm', 'Trung bình', 'Tại quầy', 'Chỉ khu bách hóa tự chọn; gian hàng thuê lại có MCC riêng');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (67, '5411', true, 'Trung bình', 'S15', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (68, 'Emart', array['e-mart'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành siêu thị');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (68, '5411', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (69, 'MM Mega Market', array['mega market', 'metro cash'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Mô hình bán sỉ; có thể ra 5300 hoặc 5411');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (69, '5300', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (69, '5411', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (70, 'Uniqlo', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy / online', 'Theo mã ngành thời trang');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (70, '5651', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (70, '5691', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (71, 'Zara', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành thời trang');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (71, '5651', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (71, '5621', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (72, 'H&M', array['hm', 'h&m'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành thời trang');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (72, '5651', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (72, '5691', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (73, 'Yody', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy / online', 'Theo mã ngành thời trang');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (73, '5651', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (73, '5691', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (74, 'Canifa', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy / online', 'Theo mã ngành thời trang');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (74, '5651', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (74, '5641', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (75, 'Nike / Adidas', array['nike', 'adidas'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành đồ thể thao / giày');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (75, '5655', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (75, '5661', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (76, 'PNJ', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy', 'Nhóm trang sức hay bị loại trừ');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (76, '5944', true, 'Suy luận', 'S13', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (76, '5094', false, 'Có thể gặp', 'S13', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (77, 'Hasaki', '{}', 'Mua sắm', 'Suy luận', 'Tại quầy / online', 'Theo mã ngành mỹ phẩm');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (77, '5977', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (78, 'CellphoneS', array['cellphones'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành điện tử');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (78, '5732', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (78, '4812', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (79, 'Nguyễn Kim', array['nguyen kim'], 'Mua sắm', 'Suy luận', 'Tại quầy', 'Theo mã ngành điện máy');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (79, '5732', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (79, '5722', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (80, 'Vinschool', '{}', 'Giáo dục', 'Trung bình', 'POS tại trường', 'Techcombank nhận diện Vinschool theo mã đơn vị chấp nhận thẻ');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (80, '8211', true, 'Trung bình', 'S19', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (81, 'RMIT Việt Nam', array['rmit'], 'Giáo dục', 'Suy luận', 'Quầy thu ngân / online', 'Đóng qua quầy Vietcombank là chuyển khoản — không tính chi tiêu thẻ');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (81, '8220', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (82, 'BUV (British University Vietnam)', array['buv'], 'Giáo dục', 'Suy luận', 'Quầy / online', 'Theo mã ngành đại học');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (82, '8220', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (83, 'ILA', '{}', 'Giáo dục', 'Suy luận', 'Tại trung tâm', 'Trung tâm ngoại ngữ thường là 8299');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (83, '8299', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (84, 'VUS', '{}', 'Giáo dục', 'Suy luận', 'Tại trung tâm', 'Trung tâm ngoại ngữ thường là 8299');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (84, '8299', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (85, 'Apollo English', array['apollo'], 'Giáo dục', 'Suy luận', 'Tại trung tâm', 'Trung tâm ngoại ngữ thường là 8299');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (85, '8299', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (86, 'IDP / British Council (thi IELTS)', array['ielts', 'idp', 'british council'], 'Giáo dục', 'Suy luận', 'Online', 'Phí thi có thể ghi nhận ở nước ngoài');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (86, '8299', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (87, 'Coursera / Udemy', array['coursera', 'udemy'], 'Giáo dục', 'Thấp', 'Online (nước ngoài)', 'Có thể ra mã hàng số 5815–5818; giao dịch ngoại tệ');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (87, '8299', true, 'Thấp', 'S1', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (87, '5817', false, 'Có thể gặp', 'S1', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (88, 'Prudential', array['pru'], 'Bảo hiểm', 'Suy luận', 'Cổng PRU / MyVIB / POS', 'VIB chỉ tính khi chủ thẻ trùng tên bên mua bảo hiểm');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (88, '6300', true, 'Suy luận', 'S20', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (89, 'Manulife', '{}', 'Bảo hiểm', 'Suy luận', 'Cổng hãng', 'Đóng qua MoMo/ZaloPay ra MCC ví');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (89, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (90, 'AIA', '{}', 'Bảo hiểm', 'Suy luận', 'Cổng hãng / AIA+', 'Đóng qua ví ra MCC ví');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (90, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (91, 'Dai-ichi Life', array['daiichi'], 'Bảo hiểm', 'Suy luận', 'Cổng hãng', 'Đóng qua ví ra MCC ví');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (91, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (92, 'FWD', '{}', 'Bảo hiểm', 'Suy luận', 'Online', 'Bán online có thể ra 5960 (Techcombank loại trừ)');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (92, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (92, '5960', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (93, 'Generali', '{}', 'Bảo hiểm', 'Suy luận', 'Cổng hãng', 'Đóng qua ví ra MCC ví');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (93, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (94, 'Bảo Việt', array['bao viet', 'baoviet'], 'Bảo hiểm', 'Suy luận', 'Quầy / online', 'Đóng qua ví ra MCC ví');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (94, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (95, 'PVI', '{}', 'Bảo hiểm', 'Suy luận', 'Quầy / online', 'Bảo hiểm xe, du lịch mua online có thể ra 5960');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (95, '6300', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (95, '5960', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (96, 'Vietravel', '{}', 'Du lịch', 'Suy luận', 'Văn phòng / online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (96, '4722', true, 'Suy luận', 'S27', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (97, 'Saigontourist', '{}', 'Du lịch', 'Suy luận', 'Văn phòng / online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (97, '4722', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (98, 'VNA Holidays', '{}', 'Du lịch', 'Suy luận', 'Online', 'Combo vé + khách sạn của Vietnam Airlines');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (98, '4722', true, 'Suy luận', null, '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (98, '4511', false, 'Có thể gặp', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (99, 'Trip.com', array['trip'], 'Du lịch', 'Suy luận', 'Online', 'Có thể ghi nhận là giao dịch nước ngoài');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (99, '4722', true, 'Suy luận', 'S29', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (100, 'Klook', '{}', 'Du lịch', 'Suy luận', 'Online', 'Có thể ghi nhận là giao dịch nước ngoài');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (100, '4722', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (101, 'Expedia', '{}', 'Du lịch', 'Suy luận', 'Online', 'Có thể ghi nhận là giao dịch nước ngoài');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (101, '4722', true, 'Suy luận', null, '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (102, 'Vexere', '{}', 'Du lịch', 'Suy luận', 'Online', 'Đại lý vé xe/tàu');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (102, '4722', true, 'Suy luận', 'S28', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (102, '4131', false, 'Có thể gặp', 'S28', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (103, 'Đường sắt Việt Nam (dsvn.vn)', array['dsvn', 'duong sat', 'tau hoa'], 'Du lịch', 'Suy luận', 'Online / nhà ga', 'Techcombank Signature tính 4112 vào Du lịch');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (103, '4112', true, 'Suy luận', 'S1', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (104, 'FUTA / Phương Trang', array['futa', 'phuong trang'], 'Di chuyển', 'Suy luận', 'App / quầy', 'Mã xe khách');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (104, '4131', true, 'Suy luận', 'S1', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (105, 'Sun World', '{}', 'Du lịch', 'Suy luận', 'Tại cổng / online', 'Techcombank Spark tính 7996 vào Giải trí');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (105, '7996', true, 'Suy luận', 'S25', '2026-12-02');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (105, '7991', false, 'Có thể gặp', 'S25', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (106, 'VinWonders', '{}', 'Du lịch', 'Suy luận', 'Tại cổng / online', null);
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (106, '7996', true, 'Suy luận', 'S6, S25', '2026-12-02');
insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (107, 'Mường Thanh', array['muong thanh'], 'Du lịch', 'Suy luận', 'Tại quầy / online', 'Chuỗi nội địa, không có mã chuỗi riêng');
insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (107, '7011', true, 'Suy luận', null, '2026-12-02');
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-du-lich', 'tcb-spark', 'Du lịch (nhóm tự chọn)', 'Du lịch', '{"id":"tcb-spark-du-lich","card":"tcb-spark","label":"Du lịch (nhóm tự chọn)","domain":"Du lịch","match":{"mcc":["3000-3308","4511","4722","7011"]},"rate":0.08,"cap":500000,"capPeriod":"month","select":"du-lich","unit":"point","verified":true,"note":"Lương+ tới 12%; trần chung 500.000 điểm/tháng","sources":"S30, S61"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-thoi-trang', 'tcb-spark', 'Thời trang (nhóm tự chọn)', 'Mua sắm', '{"id":"tcb-spark-thoi-trang","card":"tcb-spark","label":"Thời trang (nhóm tự chọn)","domain":"Mua sắm","match":{"mcc":["5094","5611","5621","5631","5641","5651","5655","5661","5691","5699","5941","5944","5977","7230","7298","7997"]},"rate":0.08,"cap":500000,"capPeriod":"month","select":"thoi-trang","unit":"point","verified":true,"sources":"S30, S61"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-sieu-thi', 'tcb-spark', 'Siêu thị (nhóm tự chọn)', 'Mua sắm', '{"id":"tcb-spark-sieu-thi","card":"tcb-spark","label":"Siêu thị (nhóm tự chọn)","domain":"Mua sắm","match":{"brands":["winmart","aeon","coopmart","coopxtra","bach hoa xanh","lotte mart","familymart","big c","go","7 eleven","circle k","gs25","fujimart"]},"rate":0.02,"cap":500000,"capPeriod":"month","select":"sieu-thi","unit":"point","verified":true,"note":"Nhận diện theo tên chuỗi, không theo MCC","sources":"S30, S61"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-online', 'tcb-spark', 'Chi tiêu trực tuyến (nhóm tự chọn)', 'Mua sắm', '{"id":"tcb-spark-online","card":"tcb-spark","label":"Chi tiêu trực tuyến (nhóm tự chọn)","domain":"Mua sắm","match":{"channel":"online"},"rate":0.02,"cap":500000,"capPeriod":"month","select":"online","unit":"point","verified":true,"sources":"S30, S61"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-nha-hang', 'tcb-spark', 'Nhà hàng (nhóm tự chọn)', 'Khác', '{"id":"tcb-spark-nha-hang","card":"tcb-spark","label":"Nhà hàng (nhóm tự chọn)","domain":"Khác","match":{"mcc":["5811-5814","5821"]},"rate":0.02,"cap":500000,"capPeriod":"month","select":"nha-hang","unit":"point","verified":true,"sources":"S30, S61"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-spark-khac', 'tcb-spark', 'Chi tiêu khác', 'Tất cả', '{"id":"tcb-spark-khac","card":"tcb-spark","label":"Chi tiêu khác","domain":"Tất cả","match":{"any":true},"rate":0.001,"cap":500000,"capPeriod":"month","unit":"point","verified":true,"sources":"S30"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-everyday-online-qt', 'tcb-everyday', 'Mua sắm online quốc tế', 'Mua sắm', '{"id":"tcb-everyday-online-qt","card":"tcb-everyday","label":"Mua sắm online quốc tế","domain":"Mua sắm","match":{"channel":"online","foreign":true},"rate":0.08,"minTxn":200000,"cap":500000,"capPeriod":"month","unit":"point","verified":false,"note":"Trang nguồn ghi đã hết hạn","sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-everyday-online-nd', 'tcb-everyday', 'Mua sắm online nội địa', 'Mua sắm', '{"id":"tcb-everyday-online-nd","card":"tcb-everyday","label":"Mua sắm online nội địa","domain":"Mua sắm","match":{"channel":"online"},"rate":0.05,"minTxn":200000,"cap":500000,"capPeriod":"month","unit":"point","verified":false,"note":"Trang nguồn ghi đã hết hạn","sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-style-online-qt', 'tcb-style', 'TMĐT quốc tế', 'Mua sắm', '{"id":"tcb-style-online-qt","card":"tcb-style","label":"TMĐT quốc tế","domain":"Mua sắm","match":{"channel":"online","foreign":true},"rate":0.08,"cap":250000,"capPeriod":"month","unit":"point","verified":false,"sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-style-online-nd', 'tcb-style', 'TMĐT nội địa', 'Mua sắm', '{"id":"tcb-style-online-nd","card":"tcb-style","label":"TMĐT nội địa","domain":"Mua sắm","match":{"channel":"online"},"rate":0.03,"cap":250000,"capPeriod":"month","unit":"point","verified":false,"sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-style-nha-hang', 'tcb-style', 'Nhà hàng', 'Khác', '{"id":"tcb-style-nha-hang","card":"tcb-style","label":"Nhà hàng","domain":"Khác","match":{"mcc":["5811-5814"]},"rate":0.01,"cap":250000,"capPeriod":"month","unit":"point","verified":false,"sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-style-khac', 'tcb-style', 'Chi tiêu khác', 'Tất cả', '{"id":"tcb-style-khac","card":"tcb-style","label":"Chi tiêu khác","domain":"Tất cả","match":{"any":true},"rate":0.001,"cap":500000,"capPeriod":"month","unit":"point","verified":false,"sources":"S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-eco-bao-hiem', 'tcb-visa-eco', 'Bảo hiểm', 'Bảo hiểm', '{"id":"tcb-eco-bao-hiem","card":"tcb-visa-eco","label":"Bảo hiểm","domain":"Bảo hiểm","match":{"mcc":["6300"]},"rate":0.03,"minTxn":1000000,"cap":800000,"capPeriod":"month","unit":"point","verified":false,"note":"Trần 800.000 điểm/tháng, 7 triệu điểm/năm (chung với Giáo dục)","sources":"S21, S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-eco-giao-duc', 'tcb-visa-eco', 'Giáo dục', 'Giáo dục', '{"id":"tcb-eco-giao-duc","card":"tcb-visa-eco","label":"Giáo dục","domain":"Giáo dục","match":{"mcc":["8211","8220","8299"]},"rate":0.03,"minTxn":1000000,"cap":800000,"capPeriod":"month","unit":"point","verified":false,"sources":"S19, S31"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-visa-signature-nha-hang', 'tcb-visa-signature', 'Nhà hàng', 'Khác', '{"id":"tcb-visa-signature-nha-hang","card":"tcb-visa-signature","label":"Nhà hàng","domain":"Khác","match":{"mcc":["5811-5814"]},"rate":0.05,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"note":"Nhà hàng đối tác 10%; trần chung 5 triệu điểm/tháng (có nguồn ghi 3 triệu)","sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-visa-signature-du-lich', 'tcb-visa-signature', 'Du lịch & khách sạn', 'Du lịch', '{"id":"tcb-visa-signature-du-lich","card":"tcb-visa-signature","label":"Du lịch & khách sạn","domain":"Du lịch","match":{"mcc":["3000-3308","3501-3836","4112","4121","4131","4411","4511","4722","7011","7512"]},"rate":0.03,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"note":"Gồm cả taxi/xe công nghệ (4121) và đường sắt (4112)","sources":"S1, S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-visa-signature-giao-duc', 'tcb-visa-signature', 'Giáo dục (thưởng thêm)', 'Giáo dục', '{"id":"tcb-visa-signature-giao-duc","card":"tcb-visa-signature","label":"Giáo dục (thưởng thêm)","domain":"Giáo dục","match":{"mcc":["8211","8220","8299"]},"rate":0,"tiers":{"basis":"month_spend","levels":[{"min":0,"rate":0},{"min":100000000,"rate":0.02}]},"minTxn":30000000,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"conditions":["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"],"sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-visa-signature-bao-hiem', 'tcb-visa-signature', 'Bảo hiểm (thưởng thêm)', 'Bảo hiểm', '{"id":"tcb-visa-signature-bao-hiem","card":"tcb-visa-signature","label":"Bảo hiểm (thưởng thêm)","domain":"Bảo hiểm","match":{"mcc":["6300"]},"rate":0,"tiers":{"basis":"month_spend","levels":[{"min":0,"rate":0},{"min":100000000,"rate":0.02}]},"minTxn":30000000,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"conditions":["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"],"sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-priority-signature-nha-hang', 'tcb-priority-signature', 'Nhà hàng', 'Khác', '{"id":"tcb-priority-signature-nha-hang","card":"tcb-priority-signature","label":"Nhà hàng","domain":"Khác","match":{"mcc":["5811-5814"]},"rate":0.05,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"note":"Nhà hàng đối tác 10%; trần chung 5 triệu điểm/tháng (có nguồn ghi 3 triệu)","sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-priority-signature-du-lich', 'tcb-priority-signature', 'Du lịch & khách sạn', 'Du lịch', '{"id":"tcb-priority-signature-du-lich","card":"tcb-priority-signature","label":"Du lịch & khách sạn","domain":"Du lịch","match":{"mcc":["3000-3308","3501-3836","4112","4121","4131","4411","4511","4722","7011","7512"]},"rate":0.03,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"note":"Gồm cả taxi/xe công nghệ (4121) và đường sắt (4112)","sources":"S1, S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-priority-signature-giao-duc', 'tcb-priority-signature', 'Giáo dục (thưởng thêm)', 'Giáo dục', '{"id":"tcb-priority-signature-giao-duc","card":"tcb-priority-signature","label":"Giáo dục (thưởng thêm)","domain":"Giáo dục","match":{"mcc":["8211","8220","8299"]},"rate":0,"tiers":{"basis":"month_spend","levels":[{"min":0,"rate":0},{"min":100000000,"rate":0.02}]},"minTxn":30000000,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"conditions":["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"],"sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tcb-priority-signature-bao-hiem', 'tcb-priority-signature', 'Bảo hiểm (thưởng thêm)', 'Bảo hiểm', '{"id":"tcb-priority-signature-bao-hiem","card":"tcb-priority-signature","label":"Bảo hiểm (thưởng thêm)","domain":"Bảo hiểm","match":{"mcc":["6300"]},"rate":0,"tiers":{"basis":"month_spend","levels":[{"min":0,"rate":0},{"min":100000000,"rate":0.02}]},"minTxn":30000000,"cap":5000000,"capPeriod":"month","unit":"point","verified":true,"conditions":["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"],"sources":"S32"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-mua-sam', 'vib-one-gold', 'Mua sắm (danh mục đăng ký)', 'Mua sắm', '{"id":"vib-one-gold-mua-sam","card":"vib-one-gold","label":"Mua sắm (danh mục đăng ký)","domain":"Mua sắm","match":{"mcc":["5310","5311","5331","5611","5621","5631","5641","5651","5655","5661","5681","5691","5697","5698","5699","5933","5935","5937","5940-5950","5977","5992-5999","7251","7296"]},"rate":0.03,"cap":500000,"capPeriod":"statement","select":"mua-sam","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-du-lich', 'vib-one-gold', 'Du lịch (danh mục đăng ký)', 'Du lịch', '{"id":"vib-one-gold-du-lich","card":"vib-one-gold","label":"Du lịch (danh mục đăng ký)","domain":"Du lịch","match":{"mcc":["4511","3000-3302","4722","7011","3501-3998"]},"rate":0.03,"cap":500000,"capPeriod":"statement","select":"du-lich","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-giao-duc', 'vib-one-gold', 'Giáo dục (danh mục đăng ký)', 'Giáo dục', '{"id":"vib-one-gold-giao-duc","card":"vib-one-gold","label":"Giáo dục (danh mục đăng ký)","domain":"Giáo dục","match":{"mcc":["8211","8220","8241","8244","8249","8299"]},"rate":0.03,"cap":500000,"capPeriod":"statement","select":"giao-duc","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-bao-hiem', 'vib-one-gold', 'Bảo hiểm (danh mục đăng ký)', 'Bảo hiểm', '{"id":"vib-one-gold-bao-hiem","card":"vib-one-gold","label":"Bảo hiểm (danh mục đăng ký)","domain":"Bảo hiểm","match":{"mcc":["6300","5960"]},"rate":0.03,"cap":500000,"capPeriod":"statement","select":"bao-hiem","conditions":["Chủ thẻ phải là bên mua bảo hiểm"],"verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-nuoc-ngoai', 'vib-one-gold', 'Chi tiêu nước ngoài (danh mục đăng ký)', 'Tất cả', '{"id":"vib-one-gold-nuoc-ngoai","card":"vib-one-gold","label":"Chi tiêu nước ngoài (danh mục đăng ký)","domain":"Tất cả","match":{"foreign":true},"rate":0.03,"cap":500000,"capPeriod":"statement","select":"nuoc-ngoai","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-gold-khac', 'vib-one-gold', 'Ngoài danh mục', 'Tất cả', '{"id":"vib-one-gold-khac","card":"vib-one-gold","label":"Ngoài danh mục","domain":"Tất cả","match":{"any":true},"rate":0.001,"verified":true,"sources":"S35"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-mua-sam', 'vib-one-platinum', 'Mua sắm (danh mục đăng ký)', 'Mua sắm', '{"id":"vib-one-platinum-mua-sam","card":"vib-one-platinum","label":"Mua sắm (danh mục đăng ký)","domain":"Mua sắm","match":{"mcc":["5310","5311","5331","5611","5621","5631","5641","5651","5655","5661","5681","5691","5697","5698","5699","5933","5935","5937","5940-5950","5977","5992-5999","7251","7296"]},"rate":0.06,"cap":1000000,"capPeriod":"statement","select":"mua-sam","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-du-lich', 'vib-one-platinum', 'Du lịch (danh mục đăng ký)', 'Du lịch', '{"id":"vib-one-platinum-du-lich","card":"vib-one-platinum","label":"Du lịch (danh mục đăng ký)","domain":"Du lịch","match":{"mcc":["4511","3000-3302","4722","7011","3501-3998"]},"rate":0.06,"cap":1000000,"capPeriod":"statement","select":"du-lich","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-giao-duc', 'vib-one-platinum', 'Giáo dục (danh mục đăng ký)', 'Giáo dục', '{"id":"vib-one-platinum-giao-duc","card":"vib-one-platinum","label":"Giáo dục (danh mục đăng ký)","domain":"Giáo dục","match":{"mcc":["8211","8220","8241","8244","8249","8299"]},"rate":0.06,"cap":1000000,"capPeriod":"statement","select":"giao-duc","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-bao-hiem', 'vib-one-platinum', 'Bảo hiểm (danh mục đăng ký)', 'Bảo hiểm', '{"id":"vib-one-platinum-bao-hiem","card":"vib-one-platinum","label":"Bảo hiểm (danh mục đăng ký)","domain":"Bảo hiểm","match":{"mcc":["6300","5960"]},"rate":0.06,"cap":1000000,"capPeriod":"statement","select":"bao-hiem","conditions":["Chủ thẻ phải là bên mua bảo hiểm"],"verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-nuoc-ngoai', 'vib-one-platinum', 'Chi tiêu nước ngoài (danh mục đăng ký)', 'Tất cả', '{"id":"vib-one-platinum-nuoc-ngoai","card":"vib-one-platinum","label":"Chi tiêu nước ngoài (danh mục đăng ký)","domain":"Tất cả","match":{"foreign":true},"rate":0.06,"cap":1000000,"capPeriod":"statement","select":"nuoc-ngoai","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-platinum-khac', 'vib-one-platinum', 'Ngoài danh mục', 'Tất cả', '{"id":"vib-one-platinum-khac","card":"vib-one-platinum","label":"Ngoài danh mục","domain":"Tất cả","match":{"any":true},"rate":0.001,"verified":true,"sources":"S35"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-mua-sam', 'vib-one-signature', 'Mua sắm (danh mục đăng ký)', 'Mua sắm', '{"id":"vib-one-signature-mua-sam","card":"vib-one-signature","label":"Mua sắm (danh mục đăng ký)","domain":"Mua sắm","match":{"mcc":["5310","5311","5331","5611","5621","5631","5641","5651","5655","5661","5681","5691","5697","5698","5699","5933","5935","5937","5940-5950","5977","5992-5999","7251","7296"]},"rate":0.09,"cap":1500000,"capPeriod":"statement","select":"mua-sam","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-du-lich', 'vib-one-signature', 'Du lịch (danh mục đăng ký)', 'Du lịch', '{"id":"vib-one-signature-du-lich","card":"vib-one-signature","label":"Du lịch (danh mục đăng ký)","domain":"Du lịch","match":{"mcc":["4511","3000-3302","4722","7011","3501-3998"]},"rate":0.09,"cap":1500000,"capPeriod":"statement","select":"du-lich","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-giao-duc', 'vib-one-signature', 'Giáo dục (danh mục đăng ký)', 'Giáo dục', '{"id":"vib-one-signature-giao-duc","card":"vib-one-signature","label":"Giáo dục (danh mục đăng ký)","domain":"Giáo dục","match":{"mcc":["8211","8220","8241","8244","8249","8299"]},"rate":0.09,"cap":1500000,"capPeriod":"statement","select":"giao-duc","verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-bao-hiem', 'vib-one-signature', 'Bảo hiểm (danh mục đăng ký)', 'Bảo hiểm', '{"id":"vib-one-signature-bao-hiem","card":"vib-one-signature","label":"Bảo hiểm (danh mục đăng ký)","domain":"Bảo hiểm","match":{"mcc":["6300","5960"]},"rate":0.09,"cap":1500000,"capPeriod":"statement","select":"bao-hiem","conditions":["Chủ thẻ phải là bên mua bảo hiểm"],"verified":false,"sources":"S22, S35, S37"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-nuoc-ngoai', 'vib-one-signature', 'Chi tiêu nước ngoài (danh mục đăng ký)', 'Tất cả', '{"id":"vib-one-signature-nuoc-ngoai","card":"vib-one-signature","label":"Chi tiêu nước ngoài (danh mục đăng ký)","domain":"Tất cả","match":{"foreign":true},"rate":0.09,"cap":1500000,"capPeriod":"statement","select":"nuoc-ngoai","verified":true,"sources":"S22, S35, S37"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-one-signature-khac', 'vib-one-signature', 'Ngoài danh mục', 'Tất cả', '{"id":"vib-one-signature-khac","card":"vib-one-signature","label":"Ngoài danh mục","domain":"Tất cả","match":{"any":true},"rate":0.001,"verified":true,"sources":"S35"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-cb-am-thuc', 'vib-cash-back', 'Ẩm thực (danh mục đăng ký)', 'Khác', '{"id":"vib-cb-am-thuc","card":"vib-cash-back","label":"Ẩm thực (danh mục đăng ký)","domain":"Khác","match":{"mcc":["5811-5814"]},"rate":0.05,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0.05,"cap":800000},{"min":50000000,"rate":0.08,"cap":1000000},{"min":100000001,"rate":0.1,"cap":2000000}]},"capPeriod":"statement","select":"am-thuc","verified":false,"sources":"S38"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-cb-bao-hiem', 'vib-cash-back', 'Bảo hiểm (danh mục đăng ký)', 'Bảo hiểm', '{"id":"vib-cb-bao-hiem","card":"vib-cash-back","label":"Bảo hiểm (danh mục đăng ký)","domain":"Bảo hiểm","match":{"mcc":["6300","5960"]},"rate":0.05,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0.05,"cap":800000},{"min":50000000,"rate":0.08,"cap":1000000},{"min":100000001,"rate":0.1,"cap":2000000}]},"capPeriod":"statement","select":"bao-hiem","verified":false,"conditions":["Chủ thẻ phải là bên mua bảo hiểm"],"sources":"S38"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-cb-giai-tri', 'vib-cash-back', 'Giải trí (danh mục đăng ký)', 'Khác', '{"id":"vib-cb-giai-tri","card":"vib-cash-back","label":"Giải trí (danh mục đăng ký)","domain":"Khác","match":{"mcc":["7832","7841","7922","7991","7996"]},"rate":0.05,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0.05,"cap":800000},{"min":50000000,"rate":0.08,"cap":1000000},{"min":100000001,"rate":0.1,"cap":2000000}]},"capPeriod":"statement","select":"giai-tri","verified":false,"note":"Danh sách MCC Giải trí là suy luận","sources":"S38"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-cb-quang-cao', 'vib-cash-back', 'Quảng cáo (danh mục đăng ký)', 'Khác', '{"id":"vib-cb-quang-cao","card":"vib-cash-back","label":"Quảng cáo (danh mục đăng ký)","domain":"Khác","match":{"mcc":["7311"]},"rate":0.05,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0.05,"cap":800000},{"min":50000000,"rate":0.08,"cap":1000000},{"min":100000001,"rate":0.1,"cap":2000000}]},"capPeriod":"statement","select":"quang-cao","verified":false,"sources":"S38"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-cb-khac', 'vib-cash-back', 'Chi tiêu khác', 'Tất cả', '{"id":"vib-cb-khac","card":"vib-cash-back","label":"Chi tiêu khác","domain":"Tất cả","match":{"any":true},"rate":0.001,"verified":false,"sources":"S38"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-family-giao-duc', 'vib-family-link', 'Giáo dục (chọn 1)', 'Giáo dục', '{"id":"vib-family-giao-duc","card":"vib-family-link","label":"Giáo dục (chọn 1)","domain":"Giáo dục","match":{"mcc":["8211","8220","8241","8244","8249","8299"]},"rate":0.1,"select":"giao-duc","unit":"point","rankable":false,"verified":false,"note":"Nguồn chỉ ghi \"đến 10%\"","sources":"S39"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-family-bao-hiem', 'vib-family-link', 'Bảo hiểm (chọn 1)', 'Bảo hiểm', '{"id":"vib-family-bao-hiem","card":"vib-family-link","label":"Bảo hiểm (chọn 1)","domain":"Bảo hiểm","match":{"mcc":["6300","5960"]},"rate":0.1,"select":"bao-hiem","unit":"point","rankable":false,"verified":false,"note":"Nguồn chỉ ghi \"đến 10%\"","sources":"S39"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('vib-ivy-all', 'vib-ivy', 'Mọi giao dịch', 'Tất cả', '{"id":"vib-ivy-all","card":"vib-ivy","label":"Mọi giao dịch","domain":"Tất cả","match":{"any":true},"rate":0.01,"unit":"point","verified":true,"note":"Trần chưa rõ","sources":"S40"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-be-app', 'cake-be', 'Chi tiêu trong app Be', 'Khác', '{"id":"cake-be-app","card":"cake-be","label":"Chi tiêu trong app Be","domain":"Khác","match":{"brands":["be","bebike","becar","befood"]},"rate":0.2,"verified":false,"note":"Trần chưa rõ","sources":"S43"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-vieon-app', 'cake-vieon', 'Chi tiêu trên VieON', 'Khác', '{"id":"cake-vieon-app","card":"cake-vieon","label":"Chi tiêu trên VieON","domain":"Khác","match":{"brands":["vieon"]},"rate":0.2,"verified":false,"sources":"S43"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-tudo-app', 'cake-tudo', 'Chi tiêu tại đối tác Vietnam Post', 'Khác', '{"id":"cake-tudo-app","card":"cake-tudo","label":"Chi tiêu tại đối tác Vietnam Post","domain":"Khác","match":{"brands":["vietnam post","vnpost"]},"rate":0.2,"verified":false,"sources":"S43, S48"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-standard-cticket', 'cake-standard', 'Khuyến mại vé CTicket', 'Khác', '{"id":"cake-standard-cticket","card":"cake-standard","label":"Khuyến mại vé CTicket","domain":"Khác","match":{"brands":["cticket"]},"rate":0.1,"minTxn":2000000,"cap":200000,"capPeriod":"txn","validTo":"2026-12-31","verified":true,"sources":"S50"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-premium-cticket', 'cake-premium', 'Khuyến mại vé CTicket', 'Khác', '{"id":"cake-premium-cticket","card":"cake-premium","label":"Khuyến mại vé CTicket","domain":"Khác","match":{"brands":["cticket"]},"rate":0.1,"minTxn":2000000,"cap":200000,"capPeriod":"txn","validTo":"2026-12-31","verified":true,"sources":"S50"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-be-cticket', 'cake-be', 'Khuyến mại vé CTicket', 'Khác', '{"id":"cake-be-cticket","card":"cake-be","label":"Khuyến mại vé CTicket","domain":"Khác","match":{"brands":["cticket"]},"rate":0.1,"minTxn":2000000,"cap":200000,"capPeriod":"txn","validTo":"2026-12-31","verified":true,"sources":"S50"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-vieon-cticket', 'cake-vieon', 'Khuyến mại vé CTicket', 'Khác', '{"id":"cake-vieon-cticket","card":"cake-vieon","label":"Khuyến mại vé CTicket","domain":"Khác","match":{"brands":["cticket"]},"rate":0.1,"minTxn":2000000,"cap":200000,"capPeriod":"txn","validTo":"2026-12-31","verified":true,"sources":"S50"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('cake-tudo-cticket', 'cake-tudo', 'Khuyến mại vé CTicket', 'Khác', '{"id":"cake-tudo-cticket","card":"cake-tudo","label":"Khuyến mại vé CTicket","domain":"Khác","match":{"brands":["cticket"]},"rate":0.1,"minTxn":2000000,"cap":200000,"capPeriod":"txn","validTo":"2026-12-31","verified":true,"sources":"S50"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-evo-online', 'tpb-evo', 'Chi tiêu online', 'Mua sắm', '{"id":"tpb-evo-online","card":"tpb-evo","label":"Chi tiêu online","domain":"Mua sắm","match":{"channel":"online"},"rate":0.01,"tiers":{"basis":"month_spend","levels":[{"min":0,"rate":0.01},{"min":10000000,"rate":0.05},{"min":30000000,"rate":0.1}]},"cap":500000,"capPeriod":"month","verified":false,"note":"Nguồn là trang đối tác bán lẻ, chưa có thể lệ TPBank","sources":"S52, S53, S55"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-evo-tgdd', 'tpb-evo', 'Thế Giới Di Động / Điện Máy Xanh', 'Mua sắm', '{"id":"tpb-evo-tgdd","card":"tpb-evo","label":"Thế Giới Di Động / Điện Máy Xanh","domain":"Mua sắm","match":{"brands":["the gioi di dong","tgdd","dien may xanh","dmx"]},"rate":0,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0},{"min":10000000,"rate":0.1}]},"cap":200000,"capPeriod":"statement","verified":false,"note":"Bài 10/2025 — có thể đã hết hạn","sources":"S60"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-evo-sieu-thi', 'tpb-evo', 'Siêu thị', 'Mua sắm', '{"id":"tpb-evo-sieu-thi","card":"tpb-evo","label":"Siêu thị","domain":"Mua sắm","match":{"mcc":["5411"]},"rate":0,"tiers":{"basis":"prev_statement_spend","levels":[{"min":0,"rate":0},{"min":10000000,"rate":0.1}]},"cap":300000,"capPeriod":"statement","verified":false,"note":"Bài 10/2025 — có thể đã hết hạn","sources":"S60"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-jcb-am-thuc', 'tpb-jcb-cashback', 'Ẩm thực', 'Khác', '{"id":"tpb-jcb-am-thuc","card":"tpb-jcb-cashback","label":"Ẩm thực","domain":"Khác","match":{"mcc":["5811-5814"]},"rate":0.1,"cap":12000000,"capPeriod":"year","rankable":false,"verified":false,"note":"Nguồn ghi \"đến 10%\"","sources":"S56"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-wmc-giao-duc', 'tpb-world-mc', 'Giáo dục', 'Giáo dục', '{"id":"tpb-wmc-giao-duc","card":"tpb-world-mc","label":"Giáo dục","domain":"Giáo dục","match":{"mcc":["8211","8220","8241","8244","8249","8299"]},"rate":0.08,"cap":36000000,"capPeriod":"year","verified":false,"sources":"S58"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-wmc-y-te', 'tpb-world-mc', 'Y tế', 'Khác', '{"id":"tpb-wmc-y-te","card":"tpb-world-mc","label":"Y tế","domain":"Khác","match":{"mcc":["8011","8021","8031","8041-8043","8049","8050","8062","8071","8099"]},"rate":0.08,"cap":36000000,"capPeriod":"year","verified":false,"note":"Danh sách MCC Y tế là suy luận (chưa gồm nhà thuốc 5912)","sources":"S58"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('tpb-vs-khach-san', 'tpb-visa-signature', 'Khách sạn, nghỉ dưỡng', 'Du lịch', '{"id":"tpb-vs-khach-san","card":"tpb-visa-signature","label":"Khách sạn, nghỉ dưỡng","domain":"Du lịch","match":{"mcc":["7011","3501-3999"]},"rate":0.08,"rankable":false,"verified":false,"note":"Nguồn ghi \"đến 8%\"","sources":"S59"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-live-am-thuc', 'hsbc-live-plus', 'Ẩm thực', 'Khác', '{"id":"hsbc-live-am-thuc","card":"hsbc-live-plus","label":"Ẩm thực","domain":"Khác","match":{"mcc":["5812","5813","5814"]},"rate":0.06,"cap":200000,"capPeriod":"month","verified":true,"conditions":["8% nếu có lương về tài khoản HSBC"],"note":"Trần theo tháng dương lịch","sources":"S63"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-live-mua-sam', 'hsbc-live-plus', 'Mua sắm', 'Mua sắm', '{"id":"hsbc-live-mua-sam","card":"hsbc-live-plus","label":"Mua sắm","domain":"Mua sắm","match":{"mcc":["5137","5262","5311","5399","5611","5621","5651","5655","5661","5691","5948","5977"]},"rate":0.06,"cap":200000,"capPeriod":"month","verified":true,"conditions":["8% nếu có lương về tài khoản HSBC"],"sources":"S63"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-live-giai-tri', 'hsbc-live-plus', 'Giải trí', 'Khác', '{"id":"hsbc-live-giai-tri","card":"hsbc-live-plus","label":"Giải trí","domain":"Khác","match":{"mcc":["4899","5735","5815","5817","5818","7829","7832","7841"]},"rate":0.01,"verified":true,"sources":"S63"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-live-khac', 'hsbc-live-plus', 'Chi tiêu khác', 'Tất cả', '{"id":"hsbc-live-khac","card":"hsbc-live-plus","label":"Chi tiêu khác","domain":"Tất cả","match":{"any":true},"rate":0.003,"verified":true,"sources":"S63"}'::jsonb, true);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-cb-sieu-thi', 'hsbc-cashback', 'Siêu thị & tạp hóa', 'Mua sắm', '{"id":"hsbc-cb-sieu-thi","card":"hsbc-cashback","label":"Siêu thị & tạp hóa","domain":"Mua sắm","match":{"mcc":["5411"]},"rate":0.08,"verified":false,"note":"Danh sách MCC và trần chưa lấy được","sources":"S64"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-cb-bh-gd', 'hsbc-cashback', 'Bảo hiểm & Giáo dục', 'Bảo hiểm', '{"id":"hsbc-cb-bh-gd","card":"hsbc-cashback","label":"Bảo hiểm & Giáo dục","domain":"Bảo hiểm","match":{"mcc":["6300","8211","8220","8299"]},"rate":0.01,"verified":false,"sources":"S64"}'::jsonb, false);
insert into cashback_rules (id, card_id, label, domain, rule, verified) values ('hsbc-cb-khac', 'hsbc-cashback', 'Chi tiêu khác', 'Tất cả', '{"id":"hsbc-cb-khac","card":"hsbc-cashback","label":"Chi tiêu khác","domain":"Tất cả","match":{"any":true},"rate":0.003,"verified":false,"sources":"S64"}'::jsonb, false);
insert into card_selectable (card_id, max_select, options, how_to) values ('tcb-spark', 1, '[{"key":"du-lich","label":"Du lịch"},{"key":"thoi-trang","label":"Thời trang"},{"key":"sieu-thi","label":"Siêu thị"},{"key":"online","label":"Chi tiêu trực tuyến"},{"key":"nha-hang","label":"Nhà hàng"}]'::jsonb, 'Chọn trong Techcombank Mobile, đổi tối đa 1 lần/ngày');
insert into card_selectable (card_id, max_select, options, how_to) values ('vib-one-gold', 1, '[{"key":"mua-sam","label":"Mua sắm"},{"key":"du-lich","label":"Du lịch"},{"key":"giao-duc","label":"Giáo dục"},{"key":"bao-hiem","label":"Bảo hiểm"},{"key":"nuoc-ngoai","label":"Chi tiêu nước ngoài"}]'::jsonb, 'Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê');
insert into card_selectable (card_id, max_select, options, how_to) values ('vib-one-platinum', 2, '[{"key":"mua-sam","label":"Mua sắm"},{"key":"du-lich","label":"Du lịch"},{"key":"giao-duc","label":"Giáo dục"},{"key":"bao-hiem","label":"Bảo hiểm"},{"key":"nuoc-ngoai","label":"Chi tiêu nước ngoài"}]'::jsonb, 'Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê');
insert into card_selectable (card_id, max_select, options, how_to) values ('vib-one-signature', 3, '[{"key":"mua-sam","label":"Mua sắm"},{"key":"du-lich","label":"Du lịch"},{"key":"giao-duc","label":"Giáo dục"},{"key":"bao-hiem","label":"Bảo hiểm"},{"key":"nuoc-ngoai","label":"Chi tiêu nước ngoài"}]'::jsonb, 'Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê');
insert into card_selectable (card_id, max_select, options, how_to) values ('vib-cash-back', 4, '[{"key":"am-thuc","label":"Ẩm thực"},{"key":"bao-hiem","label":"Bảo hiểm"},{"key":"giai-tri","label":"Giải trí"},{"key":"quang-cao","label":"Quảng cáo"}]'::jsonb, 'Đăng ký danh mục trên MyVIB');
insert into card_selectable (card_id, max_select, options, how_to) values ('vib-family-link', 1, '[{"key":"giao-duc","label":"Giáo dục"},{"key":"bao-hiem","label":"Bảo hiểm"}]'::jsonb, 'Chọn 1 danh mục, đổi được trong vòng đời thẻ');
insert into exclusions (cards, mcc, label, sources) values ('"*"'::jsonb, '["4829","6010","6011","6012","6051","6211","6540","7995"]'::jsonb, 'Nạp ví, chuyển tiền, rút tiền mặt, chứng khoán, cá cược — hầu như thẻ nào cũng loại trừ', null);
insert into exclusions (cards, mcc, label, sources) values ('["tcb-spark"]'::jsonb, '["4829","7631","6050","6051","6010","6011","6530","6211","6538","6540","7801","7802","7995","9754","5960","6513","7311","7999","7399","5734","5966","5967","5968","5969","4900","4814","4816","8999","4899"]'::jsonb, 'Danh sách loại trừ Techcombank Spark (từ 21/11/2026)', 'S25, S61');
insert into exclusions (cards, mcc, label, sources) values ('["tcb-visa-signature","tcb-priority-signature"]'::jsonb, '["4829","5734","5945","5960","5969","5999"]'::jsonb, 'Loại trừ Techcombank Visa Signature (danh sách S1, chưa đủ)', 'S1');
insert into exclusions (cards, mcc, label, sources) values ('["tcb-visa-eco","tcb-everyday","tcb-style"]'::jsonb, '["5960","5966","5967","5968","5969","7311","4829","6051","6011"]'::jsonb, 'Loại trừ theo thể lệ CT Techcombank', 'S19, S21');
insert into exclusions (cards, mcc, label, sources) values ('["vib-one-gold","vib-one-platinum","vib-one-signature","vib-cash-back","vib-family-link","vib-ivy"]'::jsonb, '["4900","4814"]'::jsonb, 'VIB không hoàn điện, nước, gas, viễn thông', 'S42');
insert into exclusions (cards, mcc, label, sources) values ('["cake-standard","cake-premium","cake-be","cake-vieon","cake-tudo"]'::jsonb, '["6211","6051","5944","6011"]'::jsonb, 'Cake loại trừ chứng khoán, chuyển tiền, trang sức, rút tiền', 'S51');
insert into exclusions (cards, mcc, label, sources) values ('["hsbc-live-plus","hsbc-cashback"]'::jsonb, '["7801","9211","5998","6012"]'::jsonb, 'HSBC loại trừ casino online, án phí, lều bạt, trả nợ', 'S63');
select setval('merchants_id_seq', (select max(id) from merchants));
commit;
