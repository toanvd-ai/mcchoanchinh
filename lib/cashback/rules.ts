import type { Exclusion, Rule, SelectableSpec } from "./types";

/*
 * Luật hoàn tiền, chuyển từ tab "Luật hoàn tiền" và "Loại trừ" của Sheet
 * "Kho MCC – 5 lĩnh vực" (bản 16, 12/2026). verified=false nghĩa là còn mục
 * "Cần xác minh" trong Sheet. Điểm thưởng (unit "point") quy đổi 1 điểm = 1đ.
 */

const M = (...codes: string[]) => codes;

// ---------- Techcombank ----------
const SPARK_CAP = 500_000;
const spark: Rule[] = [
  {
    id: "tcb-spark-du-lich", card: "tcb-spark", label: "Du lịch (nhóm tự chọn)", domain: "Du lịch",
    match: { mcc: M("3000-3308", "4511", "4722", "7011") }, rate: 0.08, cap: SPARK_CAP, capPeriod: "month",
    select: "du-lich", unit: "point", verified: true, note: "Lương+ tới 12%; trần chung 500.000 điểm/tháng", sources: "S30, S61",
  },
  {
    id: "tcb-spark-thoi-trang", card: "tcb-spark", label: "Thời trang (nhóm tự chọn)", domain: "Mua sắm",
    match: { mcc: M("5094", "5611", "5621", "5631", "5641", "5651", "5655", "5661", "5691", "5699", "5941", "5944", "5977", "7230", "7298", "7997") },
    rate: 0.08, cap: SPARK_CAP, capPeriod: "month", select: "thoi-trang", unit: "point", verified: true, sources: "S30, S61",
  },
  {
    id: "tcb-spark-sieu-thi", card: "tcb-spark", label: "Siêu thị (nhóm tự chọn)", domain: "Mua sắm",
    match: { brands: ["winmart", "aeon", "coopmart", "coopxtra", "bach hoa xanh", "lotte mart", "familymart", "big c", "go", "7 eleven", "circle k", "gs25", "fujimart"] },
    rate: 0.02, cap: SPARK_CAP, capPeriod: "month", select: "sieu-thi", unit: "point", verified: true,
    note: "Nhận diện theo tên chuỗi, không theo MCC", sources: "S30, S61",
  },
  {
    id: "tcb-spark-online", card: "tcb-spark", label: "Chi tiêu trực tuyến (nhóm tự chọn)", domain: "Mua sắm",
    match: { channel: "online" }, rate: 0.02, cap: SPARK_CAP, capPeriod: "month", select: "online", unit: "point", verified: true, sources: "S30, S61",
  },
  {
    id: "tcb-spark-nha-hang", card: "tcb-spark", label: "Nhà hàng (nhóm tự chọn)", domain: "Khác",
    match: { mcc: M("5811-5814", "5821") }, rate: 0.02, cap: SPARK_CAP, capPeriod: "month", select: "nha-hang", unit: "point", verified: true, sources: "S30, S61",
  },
  {
    id: "tcb-spark-khac", card: "tcb-spark", label: "Chi tiêu khác", domain: "Tất cả",
    match: { any: true }, rate: 0.001, cap: SPARK_CAP, capPeriod: "month", unit: "point", verified: true, sources: "S30",
  },
];

const everyday: Rule[] = [
  {
    id: "tcb-everyday-online-qt", card: "tcb-everyday", label: "Mua sắm online quốc tế", domain: "Mua sắm",
    match: { channel: "online", foreign: true }, rate: 0.08, minTxn: 200_000, cap: 500_000, capPeriod: "month", unit: "point",
    verified: false, note: "Trang nguồn ghi đã hết hạn", sources: "S31",
  },
  {
    id: "tcb-everyday-online-nd", card: "tcb-everyday", label: "Mua sắm online nội địa", domain: "Mua sắm",
    match: { channel: "online" }, rate: 0.05, minTxn: 200_000, cap: 500_000, capPeriod: "month", unit: "point",
    verified: false, note: "Trang nguồn ghi đã hết hạn", sources: "S31",
  },
];

const style: Rule[] = [
  { id: "tcb-style-online-qt", card: "tcb-style", label: "TMĐT quốc tế", domain: "Mua sắm", match: { channel: "online", foreign: true }, rate: 0.08, cap: 250_000, capPeriod: "month", unit: "point", verified: false, sources: "S31" },
  { id: "tcb-style-online-nd", card: "tcb-style", label: "TMĐT nội địa", domain: "Mua sắm", match: { channel: "online" }, rate: 0.03, cap: 250_000, capPeriod: "month", unit: "point", verified: false, sources: "S31" },
  { id: "tcb-style-nha-hang", card: "tcb-style", label: "Nhà hàng", domain: "Khác", match: { mcc: M("5811-5814") }, rate: 0.01, cap: 250_000, capPeriod: "month", unit: "point", verified: false, sources: "S31" },
  { id: "tcb-style-khac", card: "tcb-style", label: "Chi tiêu khác", domain: "Tất cả", match: { any: true }, rate: 0.001, cap: 500_000, capPeriod: "month", unit: "point", verified: false, sources: "S31" },
];

const eco: Rule[] = [
  { id: "tcb-eco-bao-hiem", card: "tcb-visa-eco", label: "Bảo hiểm", domain: "Bảo hiểm", match: { mcc: M("6300") }, rate: 0.03, minTxn: 1_000_000, cap: 800_000, capPeriod: "month", unit: "point", verified: false, note: "Trần 800.000 điểm/tháng, 7 triệu điểm/năm (chung với Giáo dục)", sources: "S21, S31" },
  { id: "tcb-eco-giao-duc", card: "tcb-visa-eco", label: "Giáo dục", domain: "Giáo dục", match: { mcc: M("8211", "8220", "8299") }, rate: 0.03, minTxn: 1_000_000, cap: 800_000, capPeriod: "month", unit: "point", verified: false, sources: "S19, S31" },
];

function tcbSignature(card: string): Rule[] {
  const CAP = 5_000_000;
  const big = { basis: "month_spend" as const, levels: [{ min: 0, rate: 0 }, { min: 100_000_000, rate: 0.02 }] };
  return [
    { id: `${card}-nha-hang`, card, label: "Nhà hàng", domain: "Khác", match: { mcc: M("5811-5814") }, rate: 0.05, cap: CAP, capPeriod: "month", unit: "point", verified: true, note: "Nhà hàng đối tác 10%; trần chung 5 triệu điểm/tháng (có nguồn ghi 3 triệu)", sources: "S32" },
    { id: `${card}-du-lich`, card, label: "Du lịch & khách sạn", domain: "Du lịch", match: { mcc: M("3000-3308", "3501-3836", "4112", "4121", "4131", "4411", "4511", "4722", "7011", "7512") }, rate: 0.03, cap: CAP, capPeriod: "month", unit: "point", verified: true, note: "Gồm cả taxi/xe công nghệ (4121) và đường sắt (4112)", sources: "S1, S32" },
    { id: `${card}-giao-duc`, card, label: "Giáo dục (thưởng thêm)", domain: "Giáo dục", match: { mcc: M("8211", "8220", "8299") }, rate: 0, tiers: big, minTxn: 30_000_000, cap: CAP, capPeriod: "month", unit: "point", verified: true, conditions: ["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"], sources: "S32" },
    { id: `${card}-bao-hiem`, card, label: "Bảo hiểm (thưởng thêm)", domain: "Bảo hiểm", match: { mcc: M("6300") }, rate: 0, tiers: big, minTxn: 30_000_000, cap: CAP, capPeriod: "month", unit: "point", verified: true, conditions: ["Tổng chi tháng ≥100 triệu và giao dịch ≥30 triệu"], sources: "S32" },
  ];
}

// ---------- VIB ----------
const VIB_ONE_MCC: Record<string, { label: string; domain: string; mcc?: string[]; foreign?: boolean; verified: boolean; conditions?: string[] }> = {
  "mua-sam": { label: "Mua sắm", domain: "Mua sắm", mcc: M("5310", "5311", "5331", "5611", "5621", "5631", "5641", "5651", "5655", "5661", "5681", "5691", "5697", "5698", "5699", "5933", "5935", "5937", "5940-5950", "5977", "5992-5999", "7251", "7296"), verified: false },
  "du-lich": { label: "Du lịch", domain: "Du lịch", mcc: M("4511", "3000-3302", "4722", "7011", "3501-3998"), verified: true },
  "giao-duc": { label: "Giáo dục", domain: "Giáo dục", mcc: M("8211", "8220", "8241", "8244", "8249", "8299"), verified: false },
  "bao-hiem": { label: "Bảo hiểm", domain: "Bảo hiểm", mcc: M("6300", "5960"), verified: false, conditions: ["Chủ thẻ phải là bên mua bảo hiểm"] },
  "nuoc-ngoai": { label: "Chi tiêu nước ngoài", domain: "Tất cả", foreign: true, verified: true },
};

function vibOne(card: string, rate: number, cap: number): Rule[] {
  const rules: Rule[] = Object.entries(VIB_ONE_MCC).map(([key, c]) => ({
    id: `${card}-${key}`, card, label: `${c.label} (danh mục đăng ký)`, domain: c.domain,
    match: c.mcc ? { mcc: c.mcc } : { foreign: true }, rate, cap, capPeriod: "statement",
    select: key, conditions: c.conditions, verified: c.verified, sources: "S22, S35, S37",
  }));
  rules.push({ id: `${card}-khac`, card, label: "Ngoài danh mục", domain: "Tất cả", match: { any: true }, rate: 0.001, verified: true, sources: "S35" });
  return rules;
}

const vibCashBackTiers = { basis: "prev_statement_spend" as const, levels: [{ min: 0, rate: 0.05, cap: 800_000 }, { min: 50_000_000, rate: 0.08, cap: 1_000_000 }, { min: 100_000_001, rate: 0.1, cap: 2_000_000 }] };
const vibCashBack: Rule[] = [
  { id: "vib-cb-am-thuc", card: "vib-cash-back", label: "Ẩm thực (danh mục đăng ký)", domain: "Khác", match: { mcc: M("5811-5814") }, rate: 0.05, tiers: vibCashBackTiers, capPeriod: "statement", select: "am-thuc", verified: false, sources: "S38" },
  { id: "vib-cb-bao-hiem", card: "vib-cash-back", label: "Bảo hiểm (danh mục đăng ký)", domain: "Bảo hiểm", match: { mcc: M("6300", "5960") }, rate: 0.05, tiers: vibCashBackTiers, capPeriod: "statement", select: "bao-hiem", verified: false, conditions: ["Chủ thẻ phải là bên mua bảo hiểm"], sources: "S38" },
  { id: "vib-cb-giai-tri", card: "vib-cash-back", label: "Giải trí (danh mục đăng ký)", domain: "Khác", match: { mcc: M("7832", "7841", "7922", "7991", "7996") }, rate: 0.05, tiers: vibCashBackTiers, capPeriod: "statement", select: "giai-tri", verified: false, note: "Danh sách MCC Giải trí là suy luận", sources: "S38" },
  { id: "vib-cb-quang-cao", card: "vib-cash-back", label: "Quảng cáo (danh mục đăng ký)", domain: "Khác", match: { mcc: M("7311") }, rate: 0.05, tiers: vibCashBackTiers, capPeriod: "statement", select: "quang-cao", verified: false, sources: "S38" },
  { id: "vib-cb-khac", card: "vib-cash-back", label: "Chi tiêu khác", domain: "Tất cả", match: { any: true }, rate: 0.001, verified: false, sources: "S38" },
];

const vibOther: Rule[] = [
  { id: "vib-family-giao-duc", card: "vib-family-link", label: "Giáo dục (chọn 1)", domain: "Giáo dục", match: { mcc: M("8211", "8220", "8241", "8244", "8249", "8299") }, rate: 0.1, select: "giao-duc", unit: "point", rankable: false, verified: false, note: "Nguồn chỉ ghi \"đến 10%\"", sources: "S39" },
  { id: "vib-family-bao-hiem", card: "vib-family-link", label: "Bảo hiểm (chọn 1)", domain: "Bảo hiểm", match: { mcc: M("6300", "5960") }, rate: 0.1, select: "bao-hiem", unit: "point", rankable: false, verified: false, note: "Nguồn chỉ ghi \"đến 10%\"", sources: "S39" },
  { id: "vib-ivy-all", card: "vib-ivy", label: "Mọi giao dịch", domain: "Tất cả", match: { any: true }, rate: 0.01, unit: "point", verified: true, note: "Trần chưa rõ", sources: "S40" },
];

// ---------- Cake by VPBank ----------
const CAKE_CARDS = ["cake-standard", "cake-premium", "cake-be", "cake-vieon", "cake-tudo"];
const cake: Rule[] = [
  { id: "cake-be-app", card: "cake-be", label: "Chi tiêu trong app Be", domain: "Khác", match: { brands: ["be", "bebike", "becar", "befood"] }, rate: 0.2, verified: false, note: "Trần chưa rõ", sources: "S43" },
  { id: "cake-vieon-app", card: "cake-vieon", label: "Chi tiêu trên VieON", domain: "Khác", match: { brands: ["vieon"] }, rate: 0.2, verified: false, sources: "S43" },
  { id: "cake-tudo-app", card: "cake-tudo", label: "Chi tiêu tại đối tác Vietnam Post", domain: "Khác", match: { brands: ["vietnam post", "vnpost"] }, rate: 0.2, verified: false, sources: "S43, S48" },
  ...CAKE_CARDS.map<Rule>((card) => ({
    id: `${card}-cticket`, card, label: "Khuyến mại vé CTicket", domain: "Khác", match: { brands: ["cticket"] }, rate: 0.1, minTxn: 2_000_000, cap: 200_000, capPeriod: "txn",
    validTo: "2026-12-31", verified: true, sources: "S50",
  })),
];

// ---------- TPBank ----------
const tpbank: Rule[] = [
  {
    id: "tpb-evo-online", card: "tpb-evo", label: "Chi tiêu online", domain: "Mua sắm", match: { channel: "online" }, rate: 0.01,
    tiers: { basis: "month_spend", levels: [{ min: 0, rate: 0.01 }, { min: 10_000_000, rate: 0.05 }, { min: 30_000_000, rate: 0.1 }] },
    cap: 500_000, capPeriod: "month", verified: false, note: "Nguồn là trang đối tác bán lẻ, chưa có thể lệ TPBank", sources: "S52, S53, S55",
  },
  {
    id: "tpb-evo-tgdd", card: "tpb-evo", label: "Thế Giới Di Động / Điện Máy Xanh", domain: "Mua sắm", match: { brands: ["the gioi di dong", "tgdd", "dien may xanh", "dmx"] }, rate: 0,
    tiers: { basis: "prev_statement_spend", levels: [{ min: 0, rate: 0 }, { min: 10_000_000, rate: 0.1 }] }, cap: 200_000, capPeriod: "statement",
    verified: false, note: "Bài 10/2025 — có thể đã hết hạn", sources: "S60",
  },
  {
    id: "tpb-evo-sieu-thi", card: "tpb-evo", label: "Siêu thị", domain: "Mua sắm", match: { mcc: M("5411") }, rate: 0,
    tiers: { basis: "prev_statement_spend", levels: [{ min: 0, rate: 0 }, { min: 10_000_000, rate: 0.1 }] }, cap: 300_000, capPeriod: "statement",
    verified: false, note: "Bài 10/2025 — có thể đã hết hạn", sources: "S60",
  },
  { id: "tpb-jcb-am-thuc", card: "tpb-jcb-cashback", label: "Ẩm thực", domain: "Khác", match: { mcc: M("5811-5814") }, rate: 0.1, cap: 12_000_000, capPeriod: "year", rankable: false, verified: false, note: "Nguồn ghi \"đến 10%\"", sources: "S56" },
  { id: "tpb-wmc-giao-duc", card: "tpb-world-mc", label: "Giáo dục", domain: "Giáo dục", match: { mcc: M("8211", "8220", "8241", "8244", "8249", "8299") }, rate: 0.08, cap: 36_000_000, capPeriod: "year", verified: false, sources: "S58" },
  { id: "tpb-wmc-y-te", card: "tpb-world-mc", label: "Y tế", domain: "Khác", match: { mcc: M("8011", "8021", "8031", "8041-8043", "8049", "8050", "8062", "8071", "8099") }, rate: 0.08, cap: 36_000_000, capPeriod: "year", verified: false, note: "Danh sách MCC Y tế là suy luận (chưa gồm nhà thuốc 5912)", sources: "S58" },
  { id: "tpb-vs-khach-san", card: "tpb-visa-signature", label: "Khách sạn, nghỉ dưỡng", domain: "Du lịch", match: { mcc: M("7011", "3501-3999") }, rate: 0.08, rankable: false, verified: false, note: "Nguồn ghi \"đến 8%\"", sources: "S59" },
];

// ---------- HSBC ----------
const hsbc: Rule[] = [
  { id: "hsbc-live-am-thuc", card: "hsbc-live-plus", label: "Ẩm thực", domain: "Khác", match: { mcc: M("5812", "5813", "5814") }, rate: 0.06, cap: 200_000, capPeriod: "month", verified: true, conditions: ["8% nếu có lương về tài khoản HSBC"], note: "Trần theo tháng dương lịch", sources: "S63" },
  { id: "hsbc-live-mua-sam", card: "hsbc-live-plus", label: "Mua sắm", domain: "Mua sắm", match: { mcc: M("5137", "5262", "5311", "5399", "5611", "5621", "5651", "5655", "5661", "5691", "5948", "5977") }, rate: 0.06, cap: 200_000, capPeriod: "month", verified: true, conditions: ["8% nếu có lương về tài khoản HSBC"], sources: "S63" },
  { id: "hsbc-live-giai-tri", card: "hsbc-live-plus", label: "Giải trí", domain: "Khác", match: { mcc: M("4899", "5735", "5815", "5817", "5818", "7829", "7832", "7841") }, rate: 0.01, verified: true, sources: "S63" },
  { id: "hsbc-live-khac", card: "hsbc-live-plus", label: "Chi tiêu khác", domain: "Tất cả", match: { any: true }, rate: 0.003, verified: true, sources: "S63" },
  { id: "hsbc-cb-sieu-thi", card: "hsbc-cashback", label: "Siêu thị & tạp hóa", domain: "Mua sắm", match: { mcc: M("5411") }, rate: 0.08, verified: false, note: "Danh sách MCC và trần chưa lấy được", sources: "S64" },
  { id: "hsbc-cb-bh-gd", card: "hsbc-cashback", label: "Bảo hiểm & Giáo dục", domain: "Bảo hiểm", match: { mcc: M("6300", "8211", "8220", "8299") }, rate: 0.01, verified: false, sources: "S64" },
  { id: "hsbc-cb-khac", card: "hsbc-cashback", label: "Chi tiêu khác", domain: "Tất cả", match: { any: true }, rate: 0.003, verified: false, sources: "S64" },
];

export const RULES: Rule[] = [
  ...spark, ...everyday, ...style, ...eco,
  ...tcbSignature("tcb-visa-signature"), ...tcbSignature("tcb-priority-signature"),
  ...vibOne("vib-one-gold", 0.03, 500_000), ...vibOne("vib-one-platinum", 0.06, 1_000_000), ...vibOne("vib-one-signature", 0.09, 1_500_000),
  ...vibCashBack, ...vibOther, ...cake, ...tpbank, ...hsbc,
];

const VIB_ONE_OPTIONS = Object.entries(VIB_ONE_MCC).map(([key, c]) => ({ key, label: c.label }));
export const SELECTABLE: SelectableSpec[] = [
  { card: "tcb-spark", max: 1, howTo: "Chọn trong Techcombank Mobile, đổi tối đa 1 lần/ngày", options: [
    { key: "du-lich", label: "Du lịch" }, { key: "thoi-trang", label: "Thời trang" }, { key: "sieu-thi", label: "Siêu thị" },
    { key: "online", label: "Chi tiêu trực tuyến" }, { key: "nha-hang", label: "Nhà hàng" }] },
  { card: "vib-one-gold", max: 1, howTo: "Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê", options: VIB_ONE_OPTIONS },
  { card: "vib-one-platinum", max: 2, howTo: "Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê", options: VIB_ONE_OPTIONS },
  { card: "vib-one-signature", max: 3, howTo: "Đăng ký trên MyVIB, đổi 1 lần/kỳ sao kê", options: VIB_ONE_OPTIONS },
  { card: "vib-cash-back", max: 4, howTo: "Đăng ký danh mục trên MyVIB", options: [
    { key: "am-thuc", label: "Ẩm thực" }, { key: "bao-hiem", label: "Bảo hiểm" }, { key: "giai-tri", label: "Giải trí" }, { key: "quang-cao", label: "Quảng cáo" }] },
  { card: "vib-family-link", max: 1, howTo: "Chọn 1 danh mục, đổi được trong vòng đời thẻ", options: [
    { key: "giao-duc", label: "Giáo dục" }, { key: "bao-hiem", label: "Bảo hiểm" }] },
];

const TCB_SPARK_EXCL = M("4829", "7631", "6050", "6051", "6010", "6011", "6530", "6211", "6538", "6540", "7801", "7802", "7995", "9754", "5960", "6513", "7311", "7999", "7399", "5734", "5966", "5967", "5968", "5969", "4900", "4814", "4816", "8999", "4899");
const VIB_CARDS = RULES.filter((r) => r.card.startsWith("vib-")).map((r) => r.card);

export const EXCLUSIONS: Exclusion[] = [
  { cards: "*", mcc: M("4829", "6010", "6011", "6012", "6051", "6211", "6540", "7995"), label: "Nạp ví, chuyển tiền, rút tiền mặt, chứng khoán, cá cược — hầu như thẻ nào cũng loại trừ" },
  { cards: ["tcb-spark"], mcc: TCB_SPARK_EXCL, label: "Danh sách loại trừ Techcombank Spark (từ 21/11/2026)", sources: "S25, S61" },
  { cards: ["tcb-visa-signature", "tcb-priority-signature"], mcc: M("4829", "5734", "5945", "5960", "5969", "5999"), label: "Loại trừ Techcombank Visa Signature (danh sách S1, chưa đủ)", sources: "S1" },
  { cards: ["tcb-visa-eco", "tcb-everyday", "tcb-style"], mcc: M("5960", "5966", "5967", "5968", "5969", "7311", "4829", "6051", "6011"), label: "Loại trừ theo thể lệ CT Techcombank", sources: "S19, S21" },
  { cards: [...new Set(VIB_CARDS)], mcc: M("4900", "4814"), label: "VIB không hoàn điện, nước, gas, viễn thông", sources: "S42" },
  { cards: CAKE_CARDS, mcc: M("6211", "6051", "5944", "6011"), label: "Cake loại trừ chứng khoán, chuyển tiền, trang sức, rút tiền", sources: "S51" },
  { cards: ["hsbc-live-plus", "hsbc-cashback"], mcc: M("7801", "9211", "5998", "6012"), label: "HSBC loại trừ casino online, án phí, lều bạt, trả nợ", sources: "S63" },
];

/** Thẻ loại trừ hoàn toàn giao dịch trả qua ví điện tử (MoMo, ZaloPay, VNPay…). */
export const EWALLET_EXCLUDED_CARDS = ["hsbc-live-plus", "hsbc-cashback"];
