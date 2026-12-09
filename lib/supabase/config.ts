/*
 * URL và publishable key của Supabase là thông tin CÔNG KHAI (trình duyệt nào cũng nhận được),
 * nên được ghi thẳng vào code để deploy Vercel không cần nhập biến môi trường.
 * Biến môi trường (nếu có) sẽ được ưu tiên. KHÔNG bao giờ ghi secret / service_role key vào đây.
 */
const PUBLIC_URL = "https://unroecazezfqmhnhvgsm.supabase.co";
const PUBLIC_KEY = "sb_publishable_TqzSqIZBXNR2d2C5wc-teg_zWMyD5Y8";

export const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL || PUBLIC_URL;
export const SUPABASE_KEY =
  process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || PUBLIC_KEY;

/** App vẫn chạy (ví thẻ lưu trên máy) khi chưa cấu hình Supabase. */
export const supabaseEnabled = Boolean(SUPABASE_URL && SUPABASE_KEY);
