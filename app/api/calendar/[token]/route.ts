import { createClient } from "@supabase/supabase-js";
import type { NextRequest } from "next/server";
import { cardById } from "@/lib/catalog";
import { buildIcs } from "@/lib/ics";
import { SUPABASE_KEY, SUPABASE_URL, supabaseEnabled } from "@/lib/supabase/config";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Row = { id: number; card_id: string; nickname: string | null; last4: string | null; statement_day: number | null; due_day: number | null };

/** Lịch ICS bí mật theo calendar_token của người dùng (để Google Calendar đăng ký). */
export async function GET(_req: NextRequest, ctx: RouteContext<"/api/calendar/[token]">) {
  const { token } = await ctx.params;
  const id = token.replace(/\.ics$/, "");
  if (!UUID.test(id)) return new Response("Not found", { status: 404 });
  if (!supabaseEnabled) return new Response("Calendar chưa được cấu hình", { status: 503 });

  const sb = createClient(SUPABASE_URL, SUPABASE_KEY, { auth: { persistSession: false } });
  const { data, error } = await sb.rpc("calendar_cards", { p_token: id });
  if (error) return new Response("Calendar lỗi", { status: 500 });

  const ics = buildIcs(((data as Row[] | null) ?? []).map((r) => ({
    id: String(r.id),
    title: `${r.nickname || cardById(r.card_id)?.name || r.card_id}${r.last4 ? ` ••${r.last4}` : ""}`,
    statementDay: r.statement_day ?? undefined,
    dueDay: r.due_day ?? undefined,
  })));

  return new Response(ics, {
    headers: {
      "Content-Type": "text/calendar; charset=utf-8",
      "Content-Disposition": 'inline; filename="lich-the-tin-dung.ics"',
      "Cache-Control": "private, max-age=900",
    },
  });
}
