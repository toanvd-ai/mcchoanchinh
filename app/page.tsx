import Finder from "@/components/Finder";

export default function Home() {
  return (
    <div className="space-y-6">
      <section>
        <h1 className="text-2xl font-bold tracking-tight">Quẹt thẻ nào ở đâu?</h1>
        <p className="mt-1 text-sm text-muted">
          Gõ tên cửa hàng, app hoặc mã MCC — xem mã ngành dự kiến và thẻ nào trong ví bạn hoàn tiền nhiều nhất.
        </p>
      </section>
      <Finder />
    </div>
  );
}
