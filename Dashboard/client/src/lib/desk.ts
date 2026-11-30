/* ---------- formatters ---------- */
export function parseEATime(value?: string): Date | null {
  if (!value) return null;
  const normalized = value.replace(/^(\d{4})\.(\d{2})\.(\d{2}) /, '$1-$2-$3T');
  const parsed = new Date(normalized);
  return Number.isNaN(parsed.getTime()) ? null : parsed;
}
export const fmtTime = (iso: string) => parseEATime(iso)?.toLocaleTimeString('en-GB', { hour12: false }) ?? '—';

export function isLiveExecutionMode(mode?: string): boolean {
  return mode === 'LIVE' || mode === 'AI_ONLY' || mode === 'HYBRID' ||
         mode === 'AI_ASSISTED' || mode === 'INDICATOR_FILTERED';
}

export function modeChipClass(mode?: string): string {
  return isLiveExecutionMode(mode) ? 'live' : mode === 'SHADOW' || mode === 'INDICATOR_ONLY' ? 'shadow' : 'off';
}
export const pct = (n: number) => `${(n * 100).toFixed(1)}%`;
export const money = (n: number) => n.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
export const money0 = (n: number) => n.toLocaleString(undefined, { maximumFractionDigits: 0 });

export function formatDuration(min: number): string {
  if (min < 60) return `${min}m`;
  const h = Math.floor(min / 60); const m = min % 60;
  if (h < 24) return `${h}h ${m}m`;
  const d = Math.floor(h / 24); return `${d}d ${h % 24}h`;
}

/* signed tone class for numbers */
export const tone = (n: number) => (n > 0 ? 'pos' : n < 0 ? 'neg' : 'dim');

/* ---------- recharts shared styles ---------- */
export const tipStyle = {
  background: 'var(--surface)', border: '1px solid var(--border-strong)',
  borderRadius: 8, fontSize: 11.5, color: 'var(--text)', boxShadow: 'var(--shadow-1)',
  fontFamily: 'var(--font-mono)',
};
export const tipLabel = { color: 'var(--text-3)' };
export const axisTick = { fontSize: 9, fill: 'var(--text-3)', fontFamily: 'var(--font-mono)' } as const;
export const axisLine = { stroke: 'var(--border)' } as const;
