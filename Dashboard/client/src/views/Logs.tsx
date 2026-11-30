import { useEffect, useMemo, useRef, useState } from 'react';
import type { EAFeed, LogEntry } from '../types/ea-state';
import { ViewHead, Panel } from '../components/shared/ui';
import { fmtTime } from '../lib/desk';

export default function Logs({ feed }: { feed: EAFeed }) {
  const { logs } = feed;
  const [tag, setTag] = useState('ALL');
  const [lvl, setLvl] = useState('ALL');
  const [q, setQ] = useState('');
  const [auto, setAuto] = useState(true);
  const [open, setOpen] = useState<number | null>(null);
  const ref = useRef<HTMLDivElement>(null);

  const tags = useMemo(() => ['ALL', ...Array.from(new Set(logs.map((l) => l.tag))).sort()], [logs]);
  const filtered = useMemo(() => logs.filter((l) => {
    const level = l.fields.level || l.raw.split(' ')[1]?.replaceAll('[', '').replaceAll(']', '');
    if (tag !== 'ALL' && l.tag !== tag) return false;
    if (lvl !== 'ALL' && level !== lvl) return false;
    if (q && !l.raw.toLowerCase().includes(q.toLowerCase())) return false;
    return true;
  }), [logs, tag, lvl, q]);

  useEffect(() => {
    if (auto && ref.current) ref.current.scrollTop = ref.current.scrollHeight;
  }, [filtered.length, auto]);

  const levelOf = (l: LogEntry) =>
    (l.fields.level || l.raw.split(' ')[1]?.replaceAll('[', '').replaceAll(']', '') || 'INFO') as string;

  return (
    <>
      <ViewHead index="06" title="Logs" meta={`${filtered.length} / ${logs.length} entries`} />
      <Panel flush>
        <div style={{ padding: '12px 16px 0' }}>
          <div className="toolbar" style={{ marginBottom: 12 }}>
            <select className="select" style={{ width: 190 }} value={tag} onChange={(e) => setTag(e.target.value)}>
              {tags.map((t) => <option key={t} value={t}>{t}</option>)}
            </select>
            <select className="select" style={{ width: 140 }} value={lvl} onChange={(e) => setLvl(e.target.value)}>
              {['ALL', 'ERROR', 'WARNING', 'INFO', 'DEBUG', 'CRITICAL'].map((l) => <option key={l} value={l}>{l}</option>)}
            </select>
            <div className="grow" style={{ position: 'relative' }}>
              <input className="input" placeholder="Search logs…" value={q} onChange={(e) => setQ(e.target.value)} />
            </div>
            <span className="mono muted" style={{ fontSize: 11 }}>{filtered.length}/{logs.length}</span>
            <label className="row" style={{ gap: 6, fontSize: 11.5, color: 'var(--text-2)', cursor: 'pointer' }}>
              <input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} /> Auto-scroll
            </label>
            <button className="btn ghost sm" onClick={() => { setQ(''); setTag('ALL'); setLvl('ALL'); }}>Clear</button>
          </div>
        </div>
        <div className="logfeed" ref={ref} style={{ border: 'none', borderRadius: 0, maxHeight: 'calc(100vh - 240px)' }}>
          {filtered.length === 0 ? (
            <div className="empty"><div className="em">No log entries</div>Adjust filters or wait for logs.</div>
          ) : filtered.map((entry, i) => {
            const level = levelOf(entry);
            const symbol = entry.fields.symbol as string | undefined;
            const event = (entry.fields.event_type || entry.fields.eventType) as string | undefined;
            const isOpen = open === i;
            return (
              <div key={`${entry.timestamp}-${i}`} className={`logrow lvl-${level} ${isOpen ? 'open' : ''}`}
                onClick={() => setOpen(isOpen ? null : i)}>
                <div className="log-line1">
                  <span className="log-time">{fmtTime(entry.timestamp)}</span>
                  <span className="tag">{entry.tag}</span>
                  <span className={`lvl-${level}`} style={{ fontSize: 10, fontFamily: 'var(--font-mono)' }}>{level}</span>
                  {symbol && <span className="tag accent">{symbol}</span>}
                  {event && <span className="tag">{event}</span>}
                  <span className="muted mono" style={{ fontSize: 9.5, marginLeft: 'auto' }}>#{i + 1}</span>
                </div>
                <div className="log-msg">{entry.raw}</div>
                {isOpen && (
                  <div className="log-json">
                    <pre>{JSON.stringify(entry.fields, null, 2)}</pre>
                  </div>
                )}
              </div>
            );
          })}
        </div>
      </Panel>
    </>
  );
}
