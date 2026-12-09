/** Sinh lịch ICS: nhắc ngày sao kê và hạn thanh toán hằng tháng cho từng thẻ. */
export interface CalendarCard {
  id: string;
  title: string; // vd. "TPBank EVO ••1234"
  statementDay?: number;
  dueDay?: number;
}

const esc = (s: string) => s.replace(/\\/g, "\\\\").replace(/;/g, "\\;").replace(/,/g, "\\,").replace(/\n/g, "\\n");

function stamp(d: Date) {
  return d.toISOString().replace(/[-:]/g, "").replace(/\.\d{3}/, "");
}

/** Ngày đầu tiên >= hôm nay có day-of-month = day (kẹp về cuối tháng nếu tháng ngắn). */
function nextDate(day: number, from: Date): string {
  for (let i = 0; i < 2; i++) {
    const y = from.getFullYear();
    const m = from.getMonth() + i;
    const last = new Date(y, m + 1, 0).getDate();
    const d = new Date(y, m, Math.min(day, last));
    if (i === 1 || d >= new Date(from.getFullYear(), from.getMonth(), from.getDate())) {
      return `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}`;
    }
  }
  return "";
}

function event(uid: string, date: string, day: number, summary: string, description: string, alarmDays: number[], now: Date) {
  // Ngày > 28: RRULE BYMONTHDAY=-1 nếu là ngày cuối tháng; còn lại dùng ngày cố định
  // (tháng không có ngày đó sẽ bị bỏ qua theo chuẩn — ghi chú trong mô tả).
  const rrule = day >= 31 ? "FREQ=MONTHLY;BYMONTHDAY=-1" : `FREQ=MONTHLY;BYMONTHDAY=${day}`;
  const alarms = alarmDays.map((n) => [
    "BEGIN:VALARM", "ACTION:DISPLAY", `DESCRIPTION:${esc(summary)}`, `TRIGGER:-P${n}DT0H`, "END:VALARM",
  ].join("\r\n"));
  return [
    "BEGIN:VEVENT",
    `UID:${uid}@mcc-app`,
    `DTSTAMP:${stamp(now)}`,
    `DTSTART;VALUE=DATE:${date}`,
    `RRULE:${rrule}`,
    `SUMMARY:${esc(summary)}`,
    `DESCRIPTION:${esc(description)}`,
    "TRANSP:TRANSPARENT",
    ...alarms,
    "END:VEVENT",
  ].join("\r\n");
}

export function buildIcs(cards: CalendarCard[], now = new Date()): string {
  const events: string[] = [];
  for (const c of cards) {
    if (c.statementDay) {
      events.push(event(`${c.id}-statement`, nextDate(c.statementDay, now), c.statementDay,
        `Sao kê: ${c.title}`, "Ngày chốt sao kê. Chi tiêu sau ngày này tính vào kỳ sau.", [1], now));
    }
    if (c.dueDay) {
      events.push(event(`${c.id}-due`, nextDate(c.dueDay, now), c.dueDay,
        `Hạn thanh toán: ${c.title}`, "Thanh toán đủ dư nợ sao kê để không mất phí, lãi.", [3, 1], now));
    }
  }
  return [
    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//MCC App//VI", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
    "X-WR-CALNAME:Lịch thẻ tín dụng", "X-WR-TIMEZONE:Asia/Ho_Chi_Minh",
    ...events, "END:VCALENDAR",
  ].join("\r\n") + "\r\n";
}
