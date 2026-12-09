"use client";
import { useState } from "react";
import { SELECTABLE } from "@/lib/cashback/rules";
import { BANKS, CARDS, cardById } from "@/lib/catalog";
import { useWallet, type WalletCard } from "@/lib/wallet";

const vnd = (n?: number) => (n === undefined ? "" : n.toLocaleString("vi-VN"));
const num = (s: string) => { const n = Number(s.replace(/\D/g, "")); return s.trim() === "" ? undefined : n; };

export default function WalletPage() {
  const { cards, ready, userId, save, remove } = useWallet();
  const [editing, setEditing] = useState<{ card: WalletCard; index?: number } | null>(null);

  return (
    <div className="space-y-5">
      <div className="flex items-end gap-3">
        <div>
          <h1 className="text-2xl font-bold tracking-tight">Ví thẻ</h1>
          <p className="text-sm text-muted">
            {userId ? "Đã đồng bộ với tài khoản." : "Đang lưu trên máy này. Đăng nhập để đồng bộ giữa các thiết bị."}
          </p>
        </div>
        <button onClick={() => setEditing({ card: { cardId: CARDS[0].id } })}
          className="ml-auto shrink-0 whitespace-nowrap rounded-lg bg-accent px-4 py-2 text-sm font-semibold text-surface">+ Thêm thẻ</button>
      </div>

      {ready && cards.length === 0 && !editing && (
        <p className="rounded-xl border border-dashed border-line p-6 text-center text-sm text-muted">
          Chưa có thẻ nào. Thêm thẻ bạn đang dùng — chỉ cần loại thẻ, không cần số thẻ.
        </p>
      )}

      <ul className="space-y-2">
        {cards.map((c, i) => {
          const card = cardById(c.cardId);
          return (
            <li key={`${c.cardId}-${i}`} className="flex items-center gap-3 rounded-xl border border-line p-3">
              <div className="min-w-0">
                <p className="font-medium">{c.nickname || card?.name}{c.last4 && <span className="text-muted"> ••{c.last4}</span>}</p>
                <p className="text-sm text-muted">
                  {card?.bank}
                  {c.statementDay ? ` · sao kê ngày ${c.statementDay}` : ""}
                  {c.dueDay ? ` · hạn TT ngày ${c.dueDay}` : ""}
                  {c.selected?.length ? ` · đã chọn: ${c.selected.map((k) => SELECTABLE.find((x) => x.card === c.cardId)?.options.find((o) => o.key === k)?.label ?? k).join(", ")}` : ""}
                </p>
              </div>
              <button onClick={() => setEditing({ card: c, index: i })} className="ml-auto rounded-lg px-3 py-1.5 text-sm hover:bg-soft">Sửa</button>
              <button onClick={() => remove(i)} className="rounded-lg px-3 py-1.5 text-sm text-warn hover:bg-warn-soft">Xóa</button>
            </li>
          );
        })}
      </ul>

      {editing && (
        <CardForm initial={editing.card} onCancel={() => setEditing(null)}
          onSave={async (c) => { await save(c, editing.index); setEditing(null); }} />
      )}
    </div>
  );
}

function CardForm({ initial, onSave, onCancel }: { initial: WalletCard; onSave: (c: WalletCard) => void; onCancel: () => void }) {
  const [c, setC] = useState<WalletCard>(initial);
  const [bank, setBank] = useState(cardById(initial.cardId)?.bank ?? BANKS[0]);
  const spec = SELECTABLE.find((s) => s.card === c.cardId);
  const set = (patch: Partial<WalletCard>) => setC((prev) => ({ ...prev, ...patch }));

  function toggle(key: string) {
    const cur = c.selected ?? [];
    if (cur.includes(key)) set({ selected: cur.filter((k) => k !== key) });
    else if (spec && cur.length < spec.max) set({ selected: [...cur, key] });
  }

  const field = "w-full rounded-lg border border-line bg-surface px-3 py-2";
  return (
    <form onSubmit={(e) => { e.preventDefault(); onSave(c); }} className="space-y-4 rounded-2xl border border-line p-4">
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="text-sm"><span className="mb-1 block text-muted">Ngân hàng</span>
          <select value={bank} className={field} onChange={(e) => {
            setBank(e.target.value);
            const first = CARDS.find((x) => x.bank === e.target.value);
            if (first) set({ cardId: first.id, selected: [] });
          }}>
            {BANKS.map((b) => <option key={b}>{b}</option>)}
          </select>
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Dòng thẻ</span>
          <select value={c.cardId} className={field} onChange={(e) => set({ cardId: e.target.value, selected: [] })}>
            {CARDS.filter((x) => x.bank === bank).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </select>
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Tên gợi nhớ (tuỳ chọn)</span>
          <input value={c.nickname ?? ""} onChange={(e) => set({ nickname: e.target.value || undefined })} className={field} />
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">4 số cuối (tuỳ chọn)</span>
          <input value={c.last4 ?? ""} maxLength={4} inputMode="numeric" className={field}
            onChange={(e) => set({ last4: e.target.value.replace(/\D/g, "").slice(0, 4) || undefined })} />
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Ngày sao kê hằng tháng</span>
          <input type="number" min={1} max={31} value={c.statementDay ?? ""} className={field}
            onChange={(e) => set({ statementDay: e.target.value ? Number(e.target.value) : undefined })} />
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Ngày hạn thanh toán</span>
          <input type="number" min={1} max={31} value={c.dueDay ?? ""} className={field}
            onChange={(e) => set({ dueDay: e.target.value ? Number(e.target.value) : undefined })} />
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Chi tiêu ước tính tháng này (đ)</span>
          <input inputMode="numeric" value={vnd(c.monthSpend)} className={field} onChange={(e) => set({ monthSpend: num(e.target.value) })} />
        </label>
        <label className="text-sm"><span className="mb-1 block text-muted">Tổng chi kỳ sao kê trước (đ)</span>
          <input inputMode="numeric" value={vnd(c.prevStatementSpend)} className={field} onChange={(e) => set({ prevStatementSpend: num(e.target.value) })} />
        </label>
      </div>

      {spec && (
        <fieldset className="space-y-2">
          <legend className="text-sm text-muted">Danh mục bạn đã đăng ký (tối đa {spec.max}) — {spec.howTo.toLowerCase()}</legend>
          <div className="flex flex-wrap gap-2">
            {spec.options.map((o) => {
              const on = c.selected?.includes(o.key);
              return (
                <button type="button" key={o.key} onClick={() => toggle(o.key)}
                  className={`rounded-full border px-3 py-1 text-sm ${on ? "border-accent bg-accent-soft text-accent" : "border-line text-muted"}`}>
                  {o.label}
                </button>
              );
            })}
          </div>
        </fieldset>
      )}

      <p className="text-xs text-muted">Mức chi tiêu giúp tính đúng các thẻ hoàn theo bậc (TPBank EVO, VIB Cash Back…). Không lưu số thẻ đầy đủ.</p>
      <div className="flex gap-2">
        <button type="submit" className="rounded-lg bg-accent px-4 py-2 text-sm font-semibold text-surface">Lưu</button>
        <button type="button" onClick={onCancel} className="rounded-lg px-4 py-2 text-sm hover:bg-soft">Huỷ</button>
      </div>
    </form>
  );
}
