import type { NextRequest } from "next/server";
import { cardById } from "@/lib/catalog";
import { buildIcs } from "@/lib/ics";
import { getAdminSupabase } from "@/lib/supabase/server";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Lịch ICS bí mật theo calendar_token của người dùng (để Google Calendar đăng ký). */
export async function GET(_req: NextRequest, ctx: RouteContext<"/api/calendar/[token]">) {
  const { token } = await ctx.params;
  const id = token.replace(/\.ics$/, "");
  if (!UUID.test(id)) return new Response("Not found", { status: 404 });

  const sb = getAdminSupabase();
  if (!sb) return new Response("Calendar chưa được cấu hình", { status: 503 });

  const { data: profile } = await sb.from("profiles").select("id").eq("calendar_token", id).maybeSingle();
  if (!profile) return new Response("Not found", { status: 404 });

  const { data: rows } = await sb
    .from("user_cards")
    .select("id, card_id, nickname, last4, statement_day, due_day")
    .eq("user_id", profile.id);

  const ics = buildIcs((rows ?? []).map((r) => ({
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
