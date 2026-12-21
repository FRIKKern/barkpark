export function safeHref(raw: unknown): string | undefined {
  if (typeof raw !== "string") return undefined;
  const href = raw.replace(/[\t\n\r]/g, "").trim();
  if (!/^https?:\/\/[^/\\\s]/i.test(href)) return undefined;
  return URL.canParse(href) ? href : undefined;
}
