"use client";
import { useEffect, useState } from "react";
import { getBrowserSupabase } from "@/lib/supabase/client";

export default function LoginPage() {
  const sb = getBrowserSupabase();
  const [email, setEmail] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    sb?.auth.getUser().then(({ data }) => setEmail(data.user?.email ?? null));
    const p = new URLSearchParams(window.location.search).get("error");
    if (p) setError("Đăng nhập không thành công, thử lại nhé.");
  }, [sb]);

  if (!sb) {
    return (
      <div className="space-y-2">
        <h1 className="text-2xl font-bold tracking-tight">Đăng nhập</h1>
        <p className="text-sm text-muted">Chưa cấu hình Supabase. Ví thẻ vẫn dùng được và được lưu trên máy này.</p>
      </div>
    );
  }

  async function signIn() {
    const { error } = await sb!.auth.signInWithOAuth({
      provider: "google",
      options: { redirectTo: `${window.location.origin}/auth/callback?next=/vi-the` },
    });
    if (error) setError(error.message);
  }

  async function signOut() {
    await sb!.auth.signOut();
    setEmail(null);
  }

  return (
    <div className="mx-auto max-w-sm space-y-4 pt-6">
      <h1 className="text-2xl font-bold tracking-tight">Đăng nhập</h1>
      {email ? (
        <>
          <p className="text-sm">Đang đăng nhập: <span className="font-medium">{email}</span></p>
          <button onClick={signOut} className="w-full rounded-lg border border-line px-4 py-2.5 font-medium hover:bg-soft">Đăng xuất</button>
        </>
      ) : (
        <>
          <p className="text-sm text-muted">Đồng bộ ví thẻ giữa các thiết bị và nhận link lịch sao kê tự cập nhật.</p>
          <button onClick={signIn} className="w-full rounded-lg bg-accent px-4 py-2.5 font-semibold text-surface">Tiếp tục với Google</button>
          <p className="text-xs text-muted">Facebook và số điện thoại sẽ được thêm ở bản sau.</p>
        </>
      )}
      {error && <p className="rounded-lg bg-warn-soft px-3 py-2 text-sm text-warn">{error}</p>}
    </div>
  );
}
