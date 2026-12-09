# Hoàn Chính — tra MCC, chọn thẻ hoàn tiền

Gõ tên cửa hàng / app / mã MCC → xem MCC dự kiến → biết thẻ nào trong ví hoàn tiền nhiều nhất.
Kèm ví thẻ (loại thẻ, 4 số cuối tuỳ chọn, danh mục đã đăng ký, mức chi) và lịch sao kê / hạn thanh toán (ICS).

Next.js 16 (App Router, TypeScript, Tailwind 4) · Supabase (Postgres, Auth Google, RLS) · deploy Vercel.

## Cấu trúc

| Đường dẫn | Nội dung |
|---|---|
| `data/*.csv` | Nguồn sự thật: MCC (92 mã), thương hiệu → MCC (107), dòng thẻ (32). Xuất từ Sheet "Kho MCC – 5 lĩnh vực" bản 16. |
| `lib/cashback/rules.ts` | 70 luật hoàn tiền + danh mục tự chọn + loại trừ, chuyển từ tab "Luật hoàn tiền" / "Loại trừ". |
| `lib/cashback/engine.ts` | Bộ tính: khớp MCC/thương hiệu/kênh, bậc theo mức chi, trần, loại trừ, danh mục tự chọn. |
| `lib/data/catalog.json` | Sinh tự động từ CSV — app đọc trực tiếp (chạy được cả khi chưa có Supabase). |
| `supabase/migrations/0001_init.sql` | Schema + RLS. `supabase/seed.sql` sinh tự động. |
| `app/` | `/` tra cứu · `/vi-the` ví thẻ · `/lich` lịch ICS · `/dang-nhap` Google · `/api/calendar/[token]` lịch đăng ký. |
| `tests/engine.test.ts` | 20 tình huống tab "Kiểm tra" + các ca biên. |

## Lệnh

```bash
npm install
npm run dev        # http://localhost:3000
npm test           # 29 test bộ tính
npm run data       # sửa CSV / rules.ts xong thì chạy lại để sinh catalog.json + seed.sql
npm run build
```

## Cài Supabase (1 lần)

1. supabase.com → New project, region **Southeast Asia (Singapore)**.
2. SQL Editor → New query → dán toàn bộ `supabase/setup.sql` (schema + dữ liệu) → Run.
3. Authentication → Providers → **Google**: bật, dán Client ID/Secret tạo ở Google Cloud Console
   (OAuth client "Web", Authorized redirect URI = `https://<project>.supabase.co/auth/v1/callback`).
4. Authentication → URL Configuration: Site URL = domain Vercel; Redirect URLs thêm `https://<domain>/auth/callback` và `http://localhost:3000/auth/callback`.
5. Project Settings → API: lấy URL, publishable key, service role key → điền vào Vercel (xem `.env.example`).

## Deploy Vercel

vercel.com → Add New Project → Import `toanvd-ai/mcchoanchinh` → thêm 3 biến môi trường → Deploy.
Mỗi lần đẩy code lên `main`, Vercel tự build lại.

## Ghi chú dữ liệu

- Luật `verified: false` = còn "Cần xác minh" trong Sheet; app hiện cảnh báo.
- Chế độ **optimistic** (gợi ý thẻ nên mở) giả định đạt điều kiện tốt nhất; ví của người dùng dùng chế độ **strict**
  (chỉ tính danh mục đã đăng ký và mức chi đã khai). 7/20 ca trong tab "Kiểm tra" ra kết quả khác Sheet vì Sheet giả định
  chưa nhất quán (vd. dùng bậc 10% của TPBank EVO cho Shopee nhưng không dùng cho Agoda).
- Trần chung giữa nhiều danh mục (vd. Spark 500.000 điểm/tháng) và phần trần đã dùng trong kỳ chưa được trừ.
