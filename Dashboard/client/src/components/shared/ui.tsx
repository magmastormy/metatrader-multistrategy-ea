import type { ReactNode } from 'react';

/* ---------- view header ---------- */
export function ViewHead({ index, title, meta, actions }: { index: string; title: string; meta?: ReactNode; actions?: ReactNode }) {
  return (
    <div className="view-head">
      <span className="view-index">{index}</span>
      <h1 className="view-title">{title}</h1>
      {meta && <span className="view-meta">{meta}</span>}
      {actions && <div className="view-actions">{actions}</div>}
    </div>
  );
}

/* ---------- panel ---------- */
export function Panel({
  title, meta, actions, children, className = '', bodyClassName = '', flush = false,
}: {
  title?: string; meta?: ReactNode; actions?: ReactNode;
  children: ReactNode; className?: string; bodyClassName?: string; flush?: boolean;
}) {
  return (
    <section className={`panel ${flush ? 'flush' : 'pad'} ${className}`}>
      {(title || actions) && (
        <header className="panel-head">
          {title && <span className="panel-title">{title}</span>}
          {meta && <span className="panel-meta">{meta}</span>}
          {actions && <span style={{ marginLeft: 'auto', display: 'inline-flex', alignItems: 'center', gap: 8 }}>{actions}</span>}
        </header>
      )}
      {flush ? children : <div className={bodyClassName}>{children}</div>}
    </section>
  );
}

/* ---------- key/value row ---------- */
export function KV({ k, v, cls = '' }: { k: string; v: ReactNode; cls?: string }) {
  return (
    <div className="kv">
      <span className="k">{k}</span>
      <span className={`v ${cls}`}>{v}</span>
    </div>
  );
}

/* ---------- labeled micro-stat ---------- */
export function Micro({ k, v, cls = '', sub }: { k: string; v: ReactNode; cls?: string; sub?: ReactNode }) {
  return (
    <div>
      <div className="hero-label">{k}</div>
      <div className={`mono strong ${cls}`} style={{ fontSize: 15, marginTop: 3 }}>{v}</div>
      {sub && <div className="mono muted" style={{ fontSize: 10.5, marginTop: 2 }}>{sub}</div>}
    </div>
  );
}

/* ---------- progress bar ---------- */
export function Bar({ value, max = 100, tone: t = '', lg = false }: { value: number; max?: number; tone?: string; lg?: boolean }) {
  const w = Math.min((value / max) * 100, 100);
  return (
    <div className={`bar ${lg ? 'lg' : ''}`}>
      <div className={`bar-fill ${t}`} style={{ width: `${w}%` }} />
    </div>
  );
}

/* ---------- risk gauge with zone ticks ---------- */
export function Gauge({
  label, used, max, detail, ticks = [50, 80],
}: { label: string; used: number; max: number; detail?: string; ticks?: number[] }) {
  const pctV = Math.min((used / max) * 100, 100);
  const cls = pctV > 80 ? 'neg' : pctV > 50 ? 'warn' : '';
  return (
    <div className="panel pad" style={{ padding: '12px 16px' }}>
      <div className="between" style={{ marginBottom: 10 }}>
        <span className="divider-label" style={{ margin: 0 }}>{label}</span>
        <span className="mono muted" style={{ fontSize: 11.5 }}>{detail ?? `${pctV.toFixed(1)}%`}</span>
      </div>
      <div className="gauge">
        <div className="zones">
          <span style={{ width: '50%', background: 'color-mix(in srgb, var(--pos) 14%, transparent)' }} />
          <span style={{ width: '30%', background: 'color-mix(in srgb, var(--warn) 16%, transparent)' }} />
          <span style={{ width: '20%', background: 'color-mix(in srgb, var(--neg) 18%, transparent)' }} />
        </div>
        <div className={`fill ${cls}`} style={{ width: `${pctV}%` }} />
        {ticks.map((t) => (
          <span key={t} className="tick" style={{ left: `${(t / max) * 100}%` }} />
        ))}
      </div>
      <div className="between" style={{ marginTop: 6 }}>
        <span className="mono muted" style={{ fontSize: 9.5 }}>0%</span>
        <span className="mono muted" style={{ fontSize: 9.5 }}>{max}% budget</span>
      </div>
    </div>
  );
}

/* ---------- empty state ---------- */
export function Empty({ title, hint }: { title: string; hint?: string }) {
  return (
    <div className="empty">
      <div className="em">{title}</div>
      {hint}
    </div>
  );
}
