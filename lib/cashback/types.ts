export type Channel = "online" | "offline";
export type CapPeriod = "txn" | "statement" | "month" | "year";
export type TierBasis = "month_spend" | "prev_statement_spend";

/** Một mức trong bậc thang hoàn tiền: áp dụng khi chi tiêu (theo `basis`) >= min. */
export interface TierLevel {
  min: number;
  rate: number;
  cap?: number;
}

export interface RuleMatch {
  /** Danh sách MCC; hỗ trợ dải dạng "3000-3308". */
  mcc?: string[];
  /** Từ khóa thương hiệu (không dấu, chữ thường), so khớp theo cả từ. */
  brands?: string[];
  channel?: Channel;
  foreign?: boolean;
  /** Mọi giao dịch không bị loại trừ (hạng mục "chi tiêu khác"). */
  any?: boolean;
}

export interface Rule {
  id: string;
  card: string;
  label: string;
  domain: string;
  match: RuleMatch;
  rate: number;
  tiers?: { basis: TierBasis; levels: TierLevel[] };
  cap?: number;
  capPeriod?: CapPeriod;
  minTxn?: number;
  /** Khóa danh mục mà chủ thẻ phải chọn trong app ngân hàng (vd. "mua-sam"). */
  select?: string;
  /** Điều kiện khác cần hiển thị cho người dùng. */
  conditions?: string[];
  unit?: "vnd" | "point";
  /** false = tỷ lệ "đến X%" chưa rõ điều kiện: chỉ hiển thị, không xếp hạng. */
  rankable?: boolean;
  validTo?: string;
  verified: boolean;
  note?: string;
  sources?: string;
}

export interface SelectableSpec {
  card: string;
  max: number;
  options: { key: string; label: string }[];
  howTo: string;
}

export interface Exclusion {
  cards: string[] | "*";
  mcc: string[];
  label: string;
  sources?: string;
}

/** Thẻ người dùng đang có + thông tin họ khai báo. */
export interface CardProfile {
  cardId: string;
  selected?: string[];
  monthSpend?: number;
  prevStatementSpend?: number;
  statementDay?: number;
  dueDay?: number;
  last4?: string;
  nickname?: string;
}

export interface Txn {
  amount: number;
  mcc: string;
  brand?: string;
  channel: Channel;
  foreign?: boolean;
  via?: "card" | "ewallet";
  /** Ngày giao dịch dạng YYYY-MM-DD, dùng để lọc khuyến mại hết hạn. */
  date?: string;
}

/**
 * strict: chỉ tính khi người dùng đã khai báo đủ (danh mục đã chọn, mức chi tiêu).
 * optimistic: giả định đạt điều kiện tốt nhất và liệt kê giả định đó.
 */
export type Mode = "strict" | "optimistic";

export interface Estimate {
  cardId: string;
  ruleId: string | null;
  label: string;
  rate: number;
  cashback: number;
  cap?: number;
  capPeriod?: CapPeriod;
  unit: "vnd" | "point";
  rankable: boolean;
  verified: boolean;
  /** Giả định đã dùng (chỉ có ở chế độ optimistic). */
  assumptions: string[];
  /** Cảnh báo / điều kiện cần biết. */
  notes: string[];
  excluded?: string;
}
