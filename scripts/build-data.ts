/**
 * Đọc data/*.csv + lib/cashback/rules.ts, sinh ra:
 *   - lib/data/catalog.json   (app đọc trực tiếp, chạy được cả khi chưa có Supabase)
 *   - supabase/seed.sql       (nạp dữ liệu tham chiếu vào Supabase)
 * Chạy: npm run data
 */
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { EXCLUSIONS, RULES, SELECTABLE } from "../lib/cashback/rules";

const root = join(__dirname, "..");

export function parseCsv(text: string): Record<string, string>[] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++; }
      else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ",") { row.push(cell); cell = ""; }
    else if (ch === "\n" || ch === "\r") {
      if (ch === "\r" && text[i + 1] === "\n") i++;
      row.push(cell); cell = "";
      if (row.some((c) => c !== "")) rows.push(row);
      row = [];
    } else cell += ch;
  }
  if (cell !== "" || row.length) { row.push(cell); rows.push(row); }
  const [header, ...body] = rows;
  return body.map((r) => Object.fromEntries(header.map((h, i) => [h, (r[i] ?? "").trim()])));
}

const read = (f: string) => parseCsv(readFileSync(join(root, "data", f), "utf8"));
const mcc = read("mcc_codes.csv");
const merchants = read("merchants.csv");
const cards = read("cards.csv");

const catalog = {
  generatedAt: new Date().toISOString(),
  mcc: mcc.map((m) => ({ mcc: m.mcc, domain: m.domain, group: m.group, nameVi: m.name_vi, nameEn: m.name_en, note: m.note || undefined })),
  merchants: merchants.map((m, i) => ({
    id: i + 1,
    brand: m.brand,
    aliases: m.aliases ? m.aliases.split("|") : [],
    domain: m.domain,
    mcc: m.mcc,
    altMcc: m.alt_mcc || undefined,
    confidence: m.confidence,
    channel: m.channel,
    note: m.note || undefined,
    sources: m.sources || undefined,
    recordedAt: m.recorded_at,
  })),
  cards: cards.map((c) => ({
    id: c.id, bank: c.bank, name: c.name, network: c.network, benefit: c.benefit, annualFee: c.annual_fee,
    feeWaiver: c.fee_waiver || undefined, fxFee: c.fx_fee || undefined, status: c.status, url: c.url || undefined,
  })),
};

mkdirSync(join(root, "lib/data"), { recursive: true });
writeFileSync(join(root, "lib/data/catalog.json"), JSON.stringify(catalog, null, 1));

// ---------- seed.sql ----------
const q = (v: unknown) => (v === undefined || v === null || v === "" ? "null" : `'${String(v).replace(/'/g, "''")}'`);
const j = (v: unknown) => (v === undefined ? "null" : `${q(JSON.stringify(v))}::jsonb`);
const lines: string[] = ["-- Sinh tự động bởi scripts/build-data.ts — không sửa tay.", "begin;",
  "truncate merchant_mcc, merchants, cashback_rules, exclusions, card_selectable, cards, banks, mcc_codes restart identity cascade;"];

for (const m of mcc) lines.push(`insert into mcc_codes (mcc, domain, grp, name_vi, name_en, note, sources) values (${[m.mcc, m.domain, m.group, m.name_vi, m.name_en, m.note, m.sources].map(q).join(", ")});`);
for (const b of [...new Set(cards.map((c) => c.bank))]) lines.push(`insert into banks (name) values (${q(b)});`);
for (const c of cards) lines.push(`insert into cards (id, bank, name, network, benefit, annual_fee, fee_waiver, fx_fee, status, url, sources) values (${[c.id, c.bank, c.name, c.network, c.benefit, c.annual_fee, c.fee_waiver, c.fx_fee, c.status, c.url, c.sources].map(q).join(", ")});`);
catalog.merchants.forEach((m, i) => {
  const src = merchants[i];
  lines.push(`insert into merchants (id, brand, aliases, domain, confidence, channel, note) values (${m.id}, ${q(m.brand)}, ${m.aliases.length ? `array[${m.aliases.map(q).join(", ")}]` : "'{}'"}, ${q(m.domain)}, ${q(m.confidence)}, ${q(m.channel)}, ${q(m.note)});`);
  lines.push(`insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (${m.id}, ${q(m.mcc)}, true, ${q(m.confidence)}, ${q(src.sources)}, ${q(m.recordedAt)});`);
  if (m.altMcc) lines.push(`insert into merchant_mcc (merchant_id, mcc, is_primary, confidence, sources, recorded_at) values (${m.id}, ${q(m.altMcc)}, false, 'Có thể gặp', ${q(src.sources)}, ${q(m.recordedAt)});`);
});
for (const r of RULES) lines.push(`insert into cashback_rules (id, card_id, label, domain, rule, verified) values (${q(r.id)}, ${q(r.card)}, ${q(r.label)}, ${q(r.domain)}, ${j(r)}, ${r.verified});`);
for (const s of SELECTABLE) lines.push(`insert into card_selectable (card_id, max_select, options, how_to) values (${q(s.card)}, ${s.max}, ${j(s.options)}, ${q(s.howTo)});`);
for (const e of EXCLUSIONS) lines.push(`insert into exclusions (cards, mcc, label, sources) values (${j(e.cards)}, ${j(e.mcc)}, ${q(e.label)}, ${q(e.sources)});`);
lines.push("select setval('merchants_id_seq', (select max(id) from merchants));", "commit;");

writeFileSync(join(root, "supabase/seed.sql"), lines.join("\n") + "\n");
// Gộp schema + dữ liệu thành 1 file để dán một lần vào SQL Editor của Supabase
const migration = ["0001_init.sql", "0002_calendar_rpc.sql"].map((f) => readFileSync(join(root, "supabase/migrations", f), "utf8")).join("\n");
writeFileSync(join(root, "supabase/setup.sql"), `-- DÁN TOÀN BỘ FILE NÀY VÀO SUPABASE → SQL EDITOR → RUN (chỉ chạy 1 lần trên project mới)\n\n${migration}\n${lines.join("\n")}\n`);
console.log(`catalog: ${catalog.mcc.length} MCC, ${catalog.merchants.length} thương hiệu, ${catalog.cards.length} thẻ, ${RULES.length} luật`);
