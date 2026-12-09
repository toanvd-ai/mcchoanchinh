"use client";
import Link from "next/link";
import { useMemo, useState } from "react";
import { cardsWithRules, rankCards } from "@/lib/cashback/engine";
import type { Channel, Estimate, Txn } from "@/lib/cashback/types";
import { cardById, defaultChannel, mccInfo, search, type Merchant, type SearchHit } from "@/lib/catalog";
import { useWallet } from "@/lib/wallet";

const SUGGEST = ["Grab", "Shopee", "Co.opmart", "Uniqlo", "Agoda", "Vinschool", "Prudential", "Petrolimex"];
const vnd = (n: number) => n.toLocaleString("vi-VN");

type Target = { title: string; mcc: string; brand?: string; channel: Channel; merchant?: Merchant };

export default function Finder() {
  const [query, setQuery] = useState("");
  const [target, setTarget] = useState<Target | null>(null);
  const hits = useMemo(() => search(query), [query]);

  function pick(hit: SearchHit) {
    if (hit.kind === "merchant") {
      const m = hit.merchant;
      setTarget({ title: m.brand, mcc: m.mcc, brand: m.brand, channel: defaultChannel(m), merchant: m });
    } else {
      setTarget({ title: `MCC ${hit.mcc.mcc} · ${hit.mcc.nameVi}`, mcc: hit.mcc.mcc.split("-")[0], channel: "offline" });
    }
    setQuery("");
  }

  return (
    <div className="space-y-5">
      <div className="relative">
        <input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="Vd: Grab, Co.opmart, học phí, 5411…"
          className="w-full rounded-xl border border-line bg-surface px-4 py-3 text-base outline-none focus:border-accent"
          autoFocus
          aria-label="Tìm cửa hàng hoặc mã MCC"
        />
        {query && (
          <ul className="absolute z-20 mt-1 max-h-80 w-full overflow-auto rounded-xl border border-line bg-surface shadow-lg">
            {hits.length === 0 && <li className="px-4 py-3 text-sm text-muted">Chưa có trong kho — thử tên khác hoặc gõ mã MCC.</li>}
            {hits.map((h) => (
              <li key={h.kind === "merchant" ? `m${h.merchant.id}` : `c${h.mcc.mcc}`}>
                <button onClick={() => pick(h)} className="flex w-full items-baseline gap-3 px-4 py-2.5 text-left hover:bg-soft">
                  <span className="font-medium">{h.kind === "merchant" ? h.merchant.brand : h.mcc.nameVi}</span>
                  <span className="ml-auto shrink-0 text-xs text-muted tabular">
                    {h.kind === "merchant" ? `${h.merchant.domain} · MCC ${h.merchant.mcc}` : `MCC ${h.mcc.mcc}`}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>

      {!target && (
        <div className="flex flex-wrap gap-2">
          {SUGGEST.map((s) => (
            <button key={s} onClick={() => { const h = search(s, 1)[0]; if (h) pick(h); }}
              className="rounded-full border border-line px-3 py-1 text-sm text-muted hover:border-accent hover:text-accent">
              {s}
            </button>
          ))}
        </div>
      )}

      {target && <Result key={target.title} target={target} onClose={() => setTarget(null)} />}
    </div>
  );
}

function Result({ target, onClose }: { target: Target; onClose: () => void }) {
  const { cards, ready } = useWallet();
  const [amount, setAmount] = useState(1_000_000);
  const [channel, setChannel] = useState<Channel>(target.channel);
  const [via, setVia] = useState<"card" | "ewallet">("card");
  const [mcc, setMcc] = useState(target.mcc);
  const m = target.merchant;
  const info = mccInfo(mcc);

  const txn: Txn = { amount, mcc, brand: target.brand, channel, via, date: new Date().toISOString().slice(0, 10) };
  const mine = rankCards(txn, cards, "strict");
  const market = rankCards(txn, cardsWithRules().map((cardId) => ({ cardId })), "optimistic")
    .filter((e) => e.cashback > 0 && !cards.some((c) => c.cardId === e.cardId))
    .slice(0, 3);

  return (
    <section className="space-y-5 rounded-2xl border border-line p-4 sm:p-5">
      <div className="flex items-start gap-3">
        <div>
          <h2 className="text-lg font-semibold">{target.title}</h2>
          {m && <p className="text-sm text-muted">{m.domain} · {m.channel} · ghi nhận {m.recordedAt}</p>}
        </div>
        <button onClick={onClose} className="ml-auto rounded-lg px-2 py-1 text-sm text-muted hover:bg-soft" aria-label="Đóng">✕</button>
      </div>

      <div className="space-y-2">
        <p className="text-xs font-medium uppercase tracking-wide text-muted">Mã MCC dự kiến</p>
        <div className="flex flex-wrap gap-2">
          {[target.mcc, ...(m?.altMcc ? [m.altMcc] : [])].map((code, i) => (
            <button key={code} onClick={() => setMcc(code)}
              className={`rounded-xl border px-3 py-2 text-left ${mcc === code ? "border-accent bg-accent-soft" : "border-line hover:bg-soft"}`}>
              <span className="block font-semibold tabular">{code}</span>
              <span className="block text-xs text-muted">{i === 0 ? `Hay gặp nhất · ${m?.confidence ?? "mã chuẩn"}` : "Có thể gặp"}</span>
            </button>
          ))}
        </div>
        {info && <p className="text-sm text-muted">{info.nameVi} — {info.nameEn}</p>}
        {m?.note && <p className="rounded-lg bg-warn-soft px-3 py-2 text-sm text-warn">{m.note}</p>}
      </div>

      <div className="grid gap-3 sm:grid-cols-3">
        <label className="text-sm">
          <span className="mb-1 block text-muted">Số tiền (đ)</span>
          <input inputMode="numeric" value={vnd(amount)} onChange={(e) => setAmount(Number(e.target.value.replace(/\D/g, "")) || 0)}
            className="w-full rounded-lg border border-line bg-surface px-3 py-2 tabular" />
        </label>
        <Toggle label="Kênh" value={channel} onChange={setChannel} options={[["offline", "Tại quầy"], ["online", "Online / app"]]} />
        <Toggle label="Thanh toán" value={via} onChange={setVia} options={[["card", "Quẹt thẻ"], ["ewallet", "Qua ví"]]} />
      </div>

      <div className="space-y-2">
        <p className="text-xs font-medium uppercase tracking-wide text-muted">Thẻ trong ví của bạn</p>
        {!ready ? <p className="text-sm text-muted">Đang tải ví…</p> : cards.length === 0 ? (
          <p className="text-sm">
            Ví đang trống. <Link href="/vi-the" className="font-medium text-accent underline">Thêm thẻ bạn đang có</Link> để xem thẻ nên quẹt.
          </p>
        ) : (
          <ol className="space-y-2">{mine.map((e, i) => <EstimateRow key={`${e.cardId}${i}`} e={e} best={i === 0 && e.cashback > 0} />)}</ol>
        )}
      </div>

      {market.length > 0 && (
        <div className="space-y-2">
          <p className="text-xs font-medium uppercase tracking-wide text-muted">Thẻ khác hoàn tốt ở đây (nếu đạt điều kiện)</p>
          <ol className="space-y-2">{market.map((e) => <EstimateRow key={e.cardId} e={e} />)}</ol>
        </div>
      )}
    </section>
  );
}

function EstimateRow({ e, best }: { e: Estimate; best?: boolean }) {
  const card = cardById(e.cardId);
  return (
    <li className={`rounded-xl border p-3 ${best ? "border-accent bg-accent-soft" : "border-line"}`}>
      <div className="flex items-baseline gap-3">
        <div className="min-w-0">
          <p className="font-medium">{card?.name ?? e.cardId}{best && <span className="ml-2 inline-block whitespace-nowrap rounded-full bg-accent px-2 py-0.5 align-middle text-[11px] font-semibold text-surface">Nên quẹt</span>}</p>
          <p className="text-sm text-muted">{e.excluded ?? `${e.label}${e.rate ? ` · ${(e.rate * 100).toLocaleString("vi-VN")}%` : ""}`}</p>
        </div>
        <p className="ml-auto shrink-0 text-right font-semibold tabular">
          {e.rankable ? `${vnd(e.cashback)}${e.unit === "point" ? " điểm" : "đ"}` : `đến ${vnd(e.cashback)}đ`}
        </p>
      </div>
      {(e.assumptions.length > 0 || e.notes.length > 0) && (
        <ul className="mt-2 space-y-0.5 text-xs text-muted">
          {e.assumptions.map((a) => <li key={a}>Giả định: {a}</li>)}
          {e.notes.map((n) => <li key={n}>• {n}</li>)}
        </ul>
      )}
    </li>
  );
}

function Toggle<T extends string>({ label, value, onChange, options }: { label: string; value: T; onChange: (v: T) => void; options: [T, string][] }) {
  return (
    <div className="text-sm">
      <span className="mb-1 block text-muted">{label}</span>
      <div className="flex rounded-lg border border-line p-0.5">
        {options.map(([v, l]) => (
          <button key={v} onClick={() => onChange(v)}
            className={`flex-1 rounded-md px-2 py-1.5 ${value === v ? "bg-accent text-surface" : "text-muted hover:bg-soft"}`}>
            {l}
          </button>
        ))}
      </div>
    </div>
  );
}
