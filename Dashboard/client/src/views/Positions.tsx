import { useMemo, useState } from 'react';
import type { EAFeed } from '../types/ea-state';
import AnimatedCounter from '../components/shared/AnimatedCounter';
import { ViewHead, Panel, Empty } from '../components/shared/ui';
import { fmtTime, money, formatDuration, tone } from '../lib/desk';

type SortKey = 'ticket' | 'symbol' | 'type' | 'lots' | 'open_price' | 'current_price' | 'profit' | 'duration_minutes' | 'strategy';

const COLS: { key: SortKey; label: string; num?: boolean }[] = [
  { key: 'ticket', label: 'Ticket' },
  { key: 'symbol', label: 'Symbol' },
  { key: 'type', label: 'Type' },
  { key: 'lots', label: 'Lots', num: true },
  { key: 'open_price', label: 'Open', num: true },
  { key: 'current_price', label: 'Current', num: true },
  { key: 'profit', label: 'P&L', num: true },
  { key: 'duration_minutes', label: 'Duration', num: true },
  { key: 'strategy', label: 'Strategy' },
];

export default function Positions({ feed }: { feed: EAFeed }) {
  const { state } = feed;
  const [sortKey, setSortKey] = useState<SortKey>('profit');
  const [sortDir, setSortDir] = useState<-1 | 1>(-1);

  const positions = useMemo(() => state?.positions ?? [], [state]);
  const sorted = useMemo(() => {
    const arr = [...positions];
    arr.sort((a, b) => {
      const av = a[sortKey]; const bv = b[sortKey];
      const c = typeof av === 'number' && typeof bv === 'number' ? av - bv : String(av).localeCompare(String(bv));
      return c * sortDir;
    });
    return arr;
  }, [positions, sortKey, sortDir]);

  const totals = useMemo(() => ({
    pnl: positions.reduce((s, p) => s + p.profit, 0),
    swap: positions.reduce((s, p) => s + p.swap, 0),
    lots: positions.reduce((s, p) => s + p.lots, 0),
  }), [positions]);

  const toggleSort = (k: SortKey) => {
    if (k === sortKey) setSortDir((d) => (d === 1 ? -1 : 1));
    else { setSortKey(k); setSortDir(k === 'symbol' || k === 'type' || k === 'strategy' ? 1 : -1); }
  };

  return (
    <>
      <ViewHead
        index="02"
        title="Positions"
        meta={state ? `${positions.length} open · ${totals.lots.toFixed(2)} lots · P&L ${totals.pnl >= 0 ? '+' : '−'}$${money(Math.abs(totals.pnl))}` : undefined}
      />
      <Panel flush>
        {positions.length > 0 ? (
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr>
                  {COLS.map((c) => (
                    <th key={c.key} className={`sortable ${c.num ? 'num' : ''}`}
                      onClick={() => toggleSort(c.key)}>
                      {c.label}
                      {sortKey === c.key && <span className="sort-arrow">{sortDir === 1 ? '↑' : '↓'}</span>}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {sorted.map((p) => (
                  <tr key={p.ticket}>
                    <td className="mono dim">{p.ticket}</td>
                    <td className="strong mono">{p.symbol}</td>
                    <td><span className={`pill ${p.type === 'BUY' ? 'buy' : 'sell'}`}>{p.type}</span></td>
                    <td className="num mono">{p.lots.toFixed(2)}</td>
                    <td className="num mono">{p.open_price.toFixed(5)}</td>
                    <td className="num mono">{p.current_price.toFixed(5)}</td>
                    <td className={`num mono strong ${tone(p.profit)}`}>
                      <AnimatedCounter value={p.profit} prefix="$" decimals={2} />
                    </td>
                    <td className="num muted mono" title={fmtTime(p.open_time)}>{formatDuration(p.duration_minutes)}</td>
                    <td className="dim" style={{ fontSize: 11.5 }}>{p.strategy}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <Empty title={state ? 'No open positions' : 'No telemetry'} hint={state ? 'Positions appear here when trades are opened.' : 'Waiting for EA state.'} />
        )}
      </Panel>
      {positions.length > 0 && (
        <div className="strip" style={{ marginTop: 14 }}>
          <StripCell k="Total P&L" v={`${totals.pnl >= 0 ? '+' : '−'}$${money(Math.abs(totals.pnl))}`} cls={tone(totals.pnl)} />
          <StripCell k="Swap" v={`${totals.swap >= 0 ? '+' : '−'}$${money(Math.abs(totals.swap))}`} cls={tone(totals.swap)} />
          <StripCell k="Gross lots" v={totals.lots.toFixed(2)} />
          <StripCell k="Positions" v={String(positions.length)} />
        </div>
      )}
    </>
  );
}

function StripCell({ k, v, cls = '' }: { k: string; v: string; cls?: string }) {
  return (
    <div className="cell">
      <span className="k">{k}</span>
      <span className={`v ${cls}`}>{v}</span>
    </div>
  );
}
