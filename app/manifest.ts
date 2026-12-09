import type { MetadataRoute } from "next";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Hoàn Chính — tra MCC, chọn thẻ hoàn tiền",
    short_name: "Hoàn Chính",
    description: "Tra mã MCC và chọn thẻ tín dụng hoàn tiền tốt nhất.",
    start_url: "/",
    display: "standalone",
    background_color: "#ffffff",
    theme_color: "#0f766e",
    lang: "vi",
    icons: [{ src: "/favicon.ico", sizes: "any", type: "image/x-icon" }],
  };
}
