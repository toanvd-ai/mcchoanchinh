import data from "./data/catalog.json";
import { normalize } from "./cashback/engine";
import type { Channel } from "./cashback/types";

export interface Merchant {
  id: number;
  brand: string;
  aliases: string[];
  domain: string;
  mcc: string;
  altMcc?: string;
  confidence: string;
  channel: string;
  note?: string;
  sources?: string;
  recordedAt: string;
}
export interface MccCode { mcc: string; domain: string; group: string; nameVi: string; nameEn: string; note?: string }
export interface Card {
  id: string; bank: string; name: string; network: string; benefit: string; annualFee: string;
  feeWaiver?: string; fxFee?: string; status: string; url?: string;
}

export const MERCHANTS = data.merchants as Merchant[];
export const MCC = data.mcc as MccCode[];
export const CARDS = data.cards as Card[];
export const BANKS = [...new Set(CARDS.map((c) => c.bank))];

export const cardById = (id: string) => CARDS.find((c) => c.id === id);
export const mccInfo = (code: string) =>
  MCC.find((m) => m.mcc === code) ??
  MCC.find((m) => m.mcc.includes("-") && (() => { const [a, b] = m.mcc.split("-").map(Number); return +code >= a && +code <= b; })());

/** Kênh mặc định từ cột "Kênh" của thương hiệu. */
export function defaultChannel(m: Merchant): Channel {
  const c = normalize(m.channel);
  return c.startsWith("online") || c.startsWith("app") ? "online" : "offline";
}

export type SearchHit =
  | { kind: "merchant"; merchant: Merchant; score: number }
  | { kind: "mcc"; mcc: MccCode; score: number };

/** Tìm theo tên thương hiệu / bí danh (không dấu), mã MCC hoặc tên ngành. */
export function search(query: string, limit = 12): SearchHit[] {
  const q = normalize(query);
  if (!q) return [];
  const hits: SearchHit[] = [];
  for (const m of MERCHANTS) {
    const names = [m.brand, ...m.aliases].map(normalize);
    let score = 0;
    for (const n of names) {
      if (n === q) score = Math.max(score, 100);
      else if (n.startsWith(q)) score = Math.max(score, 80);
      else if (` ${n} `.includes(` ${q}`)) score = Math.max(score, 60);
      else if (n.includes(q)) score = Math.max(score, 40);
    }
    if (score) hits.push({ kind: "merchant", merchant: m, score });
  }
  for (const c of MCC) {
    let score = 0;
    if (c.mcc === q) score = 90;
    else if (/^\d+$/.test(q) && c.mcc.startsWith(q)) score = 50;
    else if (q.length >= 3 && (normalize(c.nameVi).includes(q) || normalize(c.group).includes(q) || normalize(c.nameEn).includes(q))) score = 30;
    if (score) hits.push({ kind: "mcc", mcc: c, score });
  }
  return hits.sort((a, b) => b.score - a.score).slice(0, limit);
}
