export const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
export const SUPABASE_KEY =
  process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? "";

/** App vẫn chạy (ví thẻ lưu trên máy) khi chưa cấu hình Supabase. */
export const supabaseEnabled = Boolean(SUPABASE_URL && SUPABASE_KEY);
