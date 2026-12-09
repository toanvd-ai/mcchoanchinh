import { EWALLET_EXCLUDED_CARDS, EXCLUSIONS, RULES, SELECTABLE } from "./rules";
import type { CardProfile, Estimate, Mode, Rule, Txn } from "./types";

/** Bỏ dấu tiếng Việt, chữ thường, chỉ giữ chữ/số/khoảng trắng. */
export function normalize(s: string): string {
  return s
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/đ/g, "d")
    .replace(/Đ/g, "d")
    .toLowerCase()
    .replace(/[.'’]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

/** MCC có nằm trong danh sách (hỗ trợ dải "3000-3308") không. */
export function mccIn(mcc: string, list: string[]): boolean {
  const n = Number(mcc);
  return list.some((item) => {
    const [a, b] = item.split("-");
    if (b === undefined) return item === mcc;
    return n >= Number(a) && n <= Number(b);
  });
}

function brandMatches(brand: string | undefined, keys: string[]): boolean {
  if (!brand) return false;
  const hay = ` ${normalize(brand)} `;
  return keys.some((k) => hay.includes(` ${normalize(k)} `));
}

export function ruleMatches(rule: Rule, txn: Txn): boolean {
  const m = rule.match;
  if (m.any) return true;
  if (m.mcc && !mccIn(txn.mcc, m.mcc)) return false;
  if (m.brands && !brandMatches(txn.brand, m.brands)) return false;
  if (m.channel && m.channel !== txn.channel) return false;
  if (m.foreign !== undefined && Boolean(txn.foreign) !== m.foreign) return false;
  return Boolean(m.mcc || m.brands || m.channel || m.foreign !== undefined);
}

export function exclusionFor(cardId: string, txn: Txn): string | undefined {
  for (const ex of EXCLUSIONS) {
    const applies = ex.cards === "*" || ex.cards.includes(cardId);
    if (applies && mccIn(txn.mcc, ex.mcc)) return ex.label;
  }
  if (txn.via === "ewallet" && EWALLET_EXCLUDED_CARDS.includes(cardId)) {
    return "Thẻ này không hoàn giao dịch trả qua ví điện tử";
  }
  return undefined;
}

const fmt = (n: number) => n.toLocaleString("vi-VN");
const pct = (r: number) => `${(r * 100).toLocaleString("vi-VN", { maximumFractionDigits: 2 })}%`;

function selectLabel(cardId: string, key: string): string {
  const spec = SELECTABLE.find((s) => s.card === cardId);
  const opt = spec?.options.find((o) => o.key === key);
  return opt ? `${opt.label}${spec ? ` (${spec.howTo.toLowerCase()})` : ""}` : key;
}

function evaluate(rule: Rule, txn: Txn, profile: CardProfile, mode: Mode): Estimate | null {
  const assumptions: string[] = [];
  const notes: string[] = [...(rule.conditions ?? [])];
  if (rule.note) notes.push(rule.note);
  if (rule.validTo && txn.date && txn.date > rule.validTo) return null;
  if (rule.minTxn && txn.amount < rule.minTxn) return null;

  if (rule.select) {
    const chosen = profile.selected?.includes(rule.select);
    if (!chosen) {
      if (mode === "strict") return null;
      assumptions.push(`Đã chọn danh mục ${selectLabel(rule.card, rule.select)}`);
    }
  }

  let rate = rule.rate;
  let cap = rule.cap;
  let unknownTier = false;
  if (rule.tiers) {
    const { basis, levels } = rule.tiers;
    const value = basis === "month_spend" ? profile.monthSpend : profile.prevStatementSpend;
    const basisLabel = basis === "month_spend" ? "tổng chi trong tháng" : "tổng chi kỳ sao kê trước";
    let level = levels[0];
    if (value === undefined) {
      if (mode === "optimistic") {
        level = levels[levels.length - 1];
        if (level.min > 0) assumptions.push(`${basisLabel[0].toUpperCase()}${basisLabel.slice(1)} ≥ ${fmt(level.min)}đ`);
      } else {
        unknownTier = true;
        const top = levels[levels.length - 1];
        if (top.rate > level.rate) notes.push(`Lên ${pct(top.rate)} nếu ${basisLabel} ≥ ${fmt(top.min)}đ — hãy khai báo mức chi để tính đúng`);
      }
    } else {
      for (const l of levels) if (value >= l.min) level = l;
    }
    rate = level.rate;
    cap = level.cap ?? cap;
  }
  // Chưa khai báo mức chi: vẫn trả về (0đ) để người dùng thấy gợi ý "lên X% nếu…".
  if (rate <= 0 && !unknownTier) return null;

  const raw = txn.amount * rate;
  const cashback = Math.round(cap !== undefined ? Math.min(raw, cap) : raw);
  if (cap !== undefined && raw > cap) notes.push(`Chạm trần ${fmt(cap)}${rule.unit === "point" ? " điểm" : "đ"}`);
  if (!rule.verified) notes.push("Luật chưa xác minh đủ — kiểm tra thể lệ ngân hàng");

  return {
    cardId: rule.card,
    ruleId: rule.id,
    label: rule.label,
    rate,
    cashback,
    cap,
    capPeriod: rule.capPeriod,
    unit: rule.unit ?? "vnd",
    rankable: rule.rankable !== false,
    verified: rule.verified,
    assumptions,
    notes,
  };
}

/** Ước tính tiền hoàn tốt nhất của một thẻ cho một giao dịch. */
export function estimateCard(txn: Txn, profile: CardProfile, mode: Mode = "strict"): Estimate {
  const empty = (extra: Partial<Estimate>): Estimate => ({
    cardId: profile.cardId, ruleId: null, label: "Không có ưu đãi", rate: 0, cashback: 0,
    unit: "vnd", rankable: true, verified: true, assumptions: [], notes: [], ...extra,
  });

  const excluded = exclusionFor(profile.cardId, txn);
  if (excluded) return empty({ label: "Bị loại trừ", excluded });

  const candidates = RULES.filter((r) => r.card === profile.cardId && ruleMatches(r, txn))
    .map((r) => evaluate(r, txn, profile, mode))
    .filter((e): e is Estimate => e !== null)
    .sort(compareEstimates);

  const best = candidates[0];
  if (!best) return empty({});
  if (txn.via === "ewallet") best.notes.push("Trả qua ví: ngân hàng có thể ghi nhận MCC của ví thay vì cửa hàng");
  return best;
}

/** Xếp hạng: luật xếp hạng được trước, rồi tiền hoàn cao hơn, rồi luật đã xác minh. */
export function compareEstimates(a: Estimate, b: Estimate): number {
  if (a.rankable !== b.rankable) return a.rankable ? -1 : 1;
  if (b.cashback !== a.cashback) return b.cashback - a.cashback;
  if (a.verified !== b.verified) return a.verified ? -1 : 1;
  return a.assumptions.length - b.assumptions.length;
}

/** Xếp hạng các thẻ trong ví cho một giao dịch. */
export function rankCards(txn: Txn, wallet: CardProfile[], mode: Mode = "strict"): Estimate[] {
  return wallet.map((p) => estimateCard(txn, p, mode)).sort(compareEstimates);
}

/** Danh sách mã thẻ có luật hoàn tiền (để gợi ý mở thẻ mới). */
export function cardsWithRules(): string[] {
  return [...new Set(RULES.map((r) => r.card))];
}
