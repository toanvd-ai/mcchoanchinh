"use client";
import { useCallback, useEffect, useState } from "react";
import type { CardProfile } from "./cashback/types";
import { getBrowserSupabase } from "./supabase/client";

export interface WalletCard extends CardProfile {
  /** id dòng trong Supabase (khi đã đăng nhập). */
  rowId?: number;
}

const KEY = "mcc-app:wallet:v1";

function readLocal(): WalletCard[] {
  try {
    const raw = window.localStorage.getItem(KEY);
    return raw ? (JSON.parse(raw) as WalletCard[]) : [];
  } catch {
    return [];
  }
}
function writeLocal(cards: WalletCard[]) {
  try {
    window.localStorage.setItem(KEY, JSON.stringify(cards));
  } catch {
    // Trình duyệt chặn lưu trữ: ví chỉ sống trong phiên này.
  }
}

type Row = {
  id: number; card_id: string; nickname: string | null; last4: string | null; statement_day: number | null; due_day: number | null;
  selected: string[]; month_spend: number | null; prev_statement_spend: number | null;
};
const fromRow = (r: Row): WalletCard => ({
  rowId: r.id, cardId: r.card_id, nickname: r.nickname ?? undefined, last4: r.last4 ?? undefined,
  statementDay: r.statement_day ?? undefined, dueDay: r.due_day ?? undefined, selected: r.selected ?? [],
  monthSpend: r.month_spend ?? undefined, prevStatementSpend: r.prev_statement_spend ?? undefined,
});
const toRow = (c: WalletCard, userId: string) => ({
  user_id: userId, card_id: c.cardId, nickname: c.nickname ?? null, last4: c.last4 || null,
  statement_day: c.statementDay ?? null, due_day: c.dueDay ?? null, selected: c.selected ?? [],
  month_spend: c.monthSpend ?? null, prev_statement_spend: c.prevStatementSpend ?? null,
});

/**
 * Ví thẻ: lưu trên máy (localStorage); khi đã đăng nhập Supabase thì đồng bộ lên
 * bảng user_cards. Lần đăng nhập đầu, thẻ trên máy được đẩy lên tài khoản.
 */
export function useWallet() {
  const [cards, setCards] = useState<WalletCard[]>([]);
  const [userId, setUserId] = useState<string | null>(null);
  const [ready, setReady] = useState(false);

  useEffect(() => {
    let cancelled = false;
    const local = readLocal();
    setCards(local);
    const sb = getBrowserSupabase();
    if (!sb) { setReady(true); return; }
    (async () => {
      const { data: auth } = await sb.auth.getUser();
      const uid = auth.user?.id ?? null;
      if (cancelled) return;
      setUserId(uid);
      if (uid) {
        const { data } = await sb.from("user_cards").select("*").order("id");
        let rows = (data as Row[] | null) ?? [];
        if (rows.length === 0 && local.length > 0) {
          const ins = await sb.from("user_cards").insert(local.map((c) => toRow(c, uid))).select("*");
          rows = (ins.data as Row[] | null) ?? [];
        }
        if (!cancelled) {
          const synced = rows.map(fromRow);
          setCards(synced);
          writeLocal(synced);
        }
      }
      if (!cancelled) setReady(true);
    })();
    return () => { cancelled = true; };
  }, []);

  const save = useCallback(async (card: WalletCard, index?: number) => {
    const sb = getBrowserSupabase();
    let saved = card;
    if (sb && userId) {
      const row = toRow(card, userId);
      const res = card.rowId
        ? await sb.from("user_cards").update(row).eq("id", card.rowId).select("*").single()
        : await sb.from("user_cards").insert(row).select("*").single();
      if (res.data) saved = fromRow(res.data as Row);
    }
    setCards((prev) => {
      const next = [...prev];
      if (index === undefined) next.push(saved); else next[index] = saved;
      writeLocal(next);
      return next;
    });
  }, [userId]);

  const remove = useCallback(async (index: number) => {
    const sb = getBrowserSupabase();
    const target = cards[index];
    if (sb && userId && target?.rowId) await sb.from("user_cards").delete().eq("id", target.rowId);
    setCards((prev) => {
      const next = prev.filter((_, i) => i !== index);
      writeLocal(next);
      return next;
    });
  }, [cards, userId]);

  return { cards, ready, userId, save, remove };
}
