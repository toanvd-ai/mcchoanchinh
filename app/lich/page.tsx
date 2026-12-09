"use client";
import { useEffect, useState } from "react";
import { cardById } from "@/lib/catalog";
import { buildIcs } from "@/lib/ics";
import { getBrowserSupabase } from "@/lib/supabase/client";
import { useWallet } from "@/lib/wallet";

export default function CalendarPage() {
  const { cards, userId } = useWallet();
  const [feedUrl, setFeedUrl] = useState<string | null>(null);
  const withDates = cards.filter((c) => c.statementDay || c.dueDay);

  useEffect(() => {
    const sb = getBrowserSupabase();
    if (!sb || !userId) return;
    sb.from("profiles").select("calendar_token").eq("id", userId).single().then(({ data }) => {
      if (data?.calendar_token) setFeedUrl(`${window.location.origin}/api/calendar/${data.calendar_token}`);
    });
  }, [userId]);

  function download() {
    const ics = buildIcs(withDates.map((c, i) => ({
      id: `${c.cardId}-${i}`,
      title: `${c.nickname || cardById(c.cardId)?.name || c.cardId}${c.last4 ? ` ••${c.last4}` : ""}`,
      statementDay: c.statementDay, dueDay: c.dueDay,
    })));
    const url = URL.createObjectURL(new Blob([ics], { type: "text/calendar;charset=utf-8" }));
    const a = Object.assign(document.createElement("a"), { href: url, download: "lich-the-tin-dung.ics" });
    a.click();
    URL.revokeObjectURL(url);
  }

  return (
    <div className="space-y-5">
      <div>
        <h1 className="text-2xl font-bold tracking-tight">Lịch sao kê & thanh toán</h1>
        <p className="text-sm text-muted">Nhắc trước 1 ngày khi chốt sao kê, trước 3 và 1 ngày khi đến hạn thanh toán.</p>
      </div>

      {withDates.length === 0 ? (
        <p className="rounded-xl border border-dashed border-line p-6 text-center text-sm text-muted">
          Chưa có thẻ nào có ngày sao kê / hạn thanh toán. Thêm ở mục Ví thẻ.
        </p>
      ) : (
        <ul className="space-y-2">
          {withDates.map((c, i) => (
            <li key={i} className="flex gap-3 rounded-xl border border-line p-3 text-sm">
              <span className="font-medium">{c.nickname || cardById(c.cardId)?.name}</span>
              <span className="ml-auto text-muted tabular">
                {c.statementDay ? `Sao kê: ngày ${c.statementDay}` : ""}{c.statementDay && c.dueDay ? " · " : ""}{c.dueDay ? `Hạn TT: ngày ${c.dueDay}` : ""}
              </span>
            </li>
          ))}
        </ul>
      )}

      <section className="space-y-3 rounded-2xl border border-line p-4">
        <h2 className="font-semibold">Đưa vào Google Calendar / lịch điện thoại</h2>
        {feedUrl ? (
          <>
            <p className="text-sm text-muted">Đăng ký link này một lần — lịch tự cập nhật khi bạn sửa ví thẻ. Giữ link bí mật.</p>
            <input readOnly value={feedUrl} onFocus={(e) => e.target.select()} className="w-full rounded-lg border border-line bg-soft px-3 py-2 text-sm" />
            <p className="text-xs text-muted">Google Calendar: Cài đặt → Thêm lịch → Từ URL. iPhone: Cài đặt → Lịch → Tài khoản → Thêm lịch đã đăng ký.</p>
          </>
        ) : (
          <p className="text-sm text-muted">Đăng nhập để có link lịch tự cập nhật. Hoặc tải file .ics và mở bằng ứng dụng lịch.</p>
        )}
        <button onClick={download} disabled={withDates.length === 0}
          className="rounded-lg border border-line px-4 py-2 text-sm font-medium hover:bg-soft disabled:opacity-50">Tải file .ics</button>
      </section>
    </div>
  );
}
