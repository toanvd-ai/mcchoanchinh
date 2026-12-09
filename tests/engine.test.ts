import { test } from "node:test";
import assert from "node:assert/strict";
import { estimateCard, mccIn, normalize, rankCards } from "../lib/cashback/engine";
import { cardsWithRules } from "../lib/cashback/engine";
import type { Channel, Txn } from "../lib/cashback/types";

const ALL = cardsWithRules().map((cardId) => ({ cardId }));

/*
 * 20 tình huống của tab "Kiểm tra" trong Sheet, chạy ở chế độ optimistic
 * (giả định đạt điều kiện tốt nhất, giống cách Sheet giả định).
 * `sheet` là kết quả Sheet ghi tay; `cashback` là kết quả bộ tính.
 * 7 ca khác Sheet vì Sheet giả định không nhất quán (xem README).
 */
const CASES: { name: string; txn: Txn; cashback: number; card?: string; sheet: number }[] = [
  { name: "Grab", txn: t(200_000, "4121", "online", "Grab"), cashback: 20_000, card: "tpb-evo", sheet: 20_000 },
  { name: "Be", txn: t(200_000, "4121", "online", "Be (xe công nghệ)"), cashback: 40_000, card: "cake-be", sheet: 40_000 },
  { name: "Co.opmart", txn: t(1_500_000, "5411", "offline", "Co.opmart / Co.opXtra"), cashback: 150_000, card: "tpb-evo", sheet: 120_000 },
  { name: "WinMart", txn: t(800_000, "5411", "offline", "WinMart / WinMart+"), cashback: 80_000, card: "tpb-evo", sheet: 64_000 },
  { name: "Uniqlo", txn: t(2_000_000, "5651", "offline", "Uniqlo"), cashback: 180_000, card: "vib-one-signature", sheet: 180_000 },
  { name: "Shopee", txn: t(1_000_000, "5262", "online", "Shopee"), cashback: 100_000, card: "tpb-evo", sheet: 100_000 },
  { name: "TikTok Shop", txn: t(500_000, "7311", "online", "TikTok Shop"), cashback: 50_000, sheet: 50_000 },
  { name: "Thế Giới Di Động", txn: t(10_000_000, "5732", "offline", "Thế Giới Di Động"), cashback: 200_000, card: "tpb-evo", sheet: 200_000 },
  { name: "Long Châu", txn: t(500_000, "5912", "offline", "Long Châu"), cashback: 5_000, card: "vib-ivy", sheet: 5_000 },
  { name: "Petrolimex", txn: t(500_000, "5541", "offline", "Petrolimex"), cashback: 5_000, card: "vib-ivy", sheet: 5_000 },
  { name: "RMIT", txn: t(50_000_000, "8220", "offline", "RMIT Việt Nam"), cashback: 4_000_000, card: "tpb-world-mc", sheet: 4_000_000 },
  { name: "Vinschool", txn: t(30_000_000, "8211", "offline", "Vinschool"), cashback: 2_400_000, card: "tpb-world-mc", sheet: 2_400_000 },
  { name: "ILA", txn: t(15_000_000, "8299", "offline", "ILA"), cashback: 1_350_000, card: "vib-one-signature", sheet: 1_350_000 },
  { name: "Prudential", txn: t(20_000_000, "6300", "offline", "Prudential"), cashback: 2_000_000, card: "vib-cash-back", sheet: 1_500_000 },
  { name: "PVI online", txn: t(500_000, "5960", "online", "PVI"), cashback: 50_000, sheet: 45_000 },
  { name: "Agoda", txn: t(5_000_000, "4722", "online", "Agoda"), cashback: 500_000, card: "tpb-evo", sheet: 450_000 },
  { name: "Vietnam Airlines", txn: t(4_000_000, "4511", "online", "Vietnam Airlines"), cashback: 400_000, card: "tpb-evo", sheet: 360_000 },
  { name: "Marriott", txn: t(6_000_000, "3509", "offline", "Marriott"), cashback: 540_000, card: "vib-one-signature", sheet: 540_000 },
  { name: "Vexere", txn: t(400_000, "4722", "online", "Vexere"), cashback: 40_000, card: "tpb-evo", sheet: 36_000 },
  { name: "Nạp ví MoMo", txn: t(1_000_000, "4829", "online", "Nạp ví MoMo"), cashback: 0, sheet: 0 },
];

function t(amount: number, mcc: string, channel: Channel, brand: string): Txn {
  return { amount, mcc, channel, brand, date: "2026-12-09" };
}

for (const c of CASES) {
  test(`Kiểm tra: ${c.name}`, () => {
    const [best] = rankCards(c.txn, ALL, "optimistic");
    assert.equal(best.cashback, c.cashback, `${c.name}: ${JSON.stringify(best)}`);
    if (c.card) assert.equal(best.cardId, c.card);
  });
}

test("normalize bỏ dấu và ký tự đặc biệt", () => {
  assert.equal(normalize("Co.opmart / Bách Hóa Xanh"), "coopmart bach hoa xanh");
});

test("mccIn hỗ trợ dải mã", () => {
  assert.ok(mccIn("3509", ["3501-3836"]));
  assert.ok(!mccIn("3999", ["3501-3836"]));
});

test("strict: thiếu danh mục đã chọn thì không tính 9%", () => {
  const txn = t(2_000_000, "5651", "offline", "Uniqlo");
  const none = estimateCard(txn, { cardId: "vib-one-signature" }, "strict");
  assert.equal(none.cashback, 2_000);
  const chosen = estimateCard(txn, { cardId: "vib-one-signature", selected: ["mua-sam"] }, "strict");
  assert.equal(chosen.cashback, 180_000);
});

test("strict: EVO dùng mức chi thực tế", () => {
  const txn = t(1_000_000, "5262", "online", "Shopee");
  assert.equal(estimateCard(txn, { cardId: "tpb-evo", monthSpend: 5_000_000 }, "strict").cashback, 10_000);
  assert.equal(estimateCard(txn, { cardId: "tpb-evo", monthSpend: 12_000_000 }, "strict").cashback, 50_000);
  assert.equal(estimateCard(txn, { cardId: "tpb-evo", monthSpend: 40_000_000 }, "strict").cashback, 100_000);
});

test("optimistic ghi lại giả định", () => {
  const e = estimateCard(t(1_000_000, "5262", "online", "Shopee"), { cardId: "tpb-evo" }, "optimistic");
  assert.ok(e.assumptions.some((a) => a.includes("30.000.000")));
});

test("HSBC loại trừ giao dịch qua ví", () => {
  const txn: Txn = { ...t(500_000, "5812", "offline", "Nhà hàng"), via: "ewallet" };
  assert.equal(estimateCard(txn, { cardId: "hsbc-live-plus" }).cashback, 0);
});

test("Spark loại trừ 7311 dù đã chọn nhóm online", () => {
  const e = estimateCard(t(500_000, "7311", "online", "TikTok Shop"), { cardId: "tcb-spark", selected: ["online"] });
  assert.equal(e.cashback, 0);
  assert.ok(e.excluded);
});

test("Spark Siêu thị nhận theo tên chuỗi", () => {
  const e = estimateCard(t(1_000_000, "5411", "offline", "Co.opmart / Co.opXtra"), { cardId: "tcb-spark", selected: ["sieu-thi"] });
  assert.equal(e.cashback, 20_000);
});

test("Khuyến mại hết hạn bị bỏ qua", () => {
  const txn = { ...t(3_000_000, "7922", "online", "CTicket"), date: "2027-01-05" };
  assert.equal(estimateCard(txn, { cardId: "cake-standard" }).cashback, 0);
});
