import type { Metadata, Viewport } from "next";
import Link from "next/link";
import "@fontsource/be-vietnam-pro/vietnamese-400.css";
import "@fontsource/be-vietnam-pro/vietnamese-500.css";
import "@fontsource/be-vietnam-pro/vietnamese-600.css";
import "@fontsource/be-vietnam-pro/vietnamese-700.css";
import "@fontsource/be-vietnam-pro/latin-400.css";
import "@fontsource/be-vietnam-pro/latin-500.css";
import "@fontsource/be-vietnam-pro/latin-600.css";
import "@fontsource/be-vietnam-pro/latin-700.css";
import "./globals.css";

export const metadata: Metadata = {
  title: "Hoàn Chính — tra MCC, chọn thẻ hoàn tiền",
  description: "Tra mã MCC của cửa hàng và biết ngay thẻ nào trong ví hoàn tiền nhiều nhất.",
  appleWebApp: { capable: true, title: "Hoàn Chính", statusBarStyle: "default" },
};

export const viewport: Viewport = { themeColor: "#0f766e", width: "device-width", initialScale: 1 };

const NAV = [
  { href: "/", label: "Tra cứu" },
  { href: "/vi-the", label: "Ví thẻ" },
  { href: "/lich", label: "Lịch" },
];

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="vi" className="h-full antialiased">
      <body className="min-h-full flex flex-col">
        <header className="sticky top-0 z-10 border-b border-line bg-surface/90 backdrop-blur">
          <nav className="mx-auto flex max-w-3xl items-center gap-0.5 whitespace-nowrap px-3 py-3 sm:gap-1 sm:px-4">
            <Link href="/" className="mr-auto text-base font-bold tracking-tight text-accent">
              Hoàn Chính
            </Link>
            {NAV.map((n) => (
              <Link key={n.href} href={n.href} className="rounded-lg px-2 py-1.5 text-sm font-medium text-muted sm:px-3 hover:bg-soft hover:text-ink">
                {n.label}
              </Link>
            ))}
            <Link href="/dang-nhap" className="ml-1 rounded-lg border border-line px-2.5 py-1.5 text-sm font-medium hover:bg-soft">
              Đăng nhập
            </Link>
          </nav>
        </header>
        <main className="mx-auto w-full max-w-3xl flex-1 px-4 py-6">{children}</main>
        <footer className="mx-auto w-full max-w-3xl px-4 pb-8 text-xs text-muted">
          Số liệu là ước tính từ thể lệ công khai và dữ liệu cộng đồng (12/2026). MCC thực tế do ngân hàng ghi nhận có thể khác —
          luôn đối chiếu thể lệ của ngân hàng.
        </footer>
      </body>
    </html>
  );
}
