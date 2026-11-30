import { useMemo, useState } from 'react';
import {
  BarChart, Bar, Cell, XAxis, YAxis, Tooltip, ResponsiveContainer,
} from 'recharts';
import type { EAFeed, EAState } from '../types/ea-state';
import StatusBadge from '../components/shared/StatusBadge';
import { ViewHead, Panel, Empty } from '../components/shared/ui';
import { pct, tipStyle, axisTick, axisLine } from '../lib/desk';

const MODES = ['ALL', 'ACTIVE', 'SHADOW', 'OFF'] as const;

export default function Strategies({ feed }: { feed: EAFeed }) {
  const { state } = feed;
  const [modeFilter, setModeFilter] = useState<(typeof MODES)[number]>('ALL');

  const grouped = useMemo(() => {
    const out: Record<string, EAState['strategies']> = {};
    for (const s of state?.strategies ?? []) (out[s.symbol] ??= []).push(s);
    return out;
  }, [state]);

  const filtered = useMemo(
    () => (state?.strategies ?? []).filter((s) => modeFilter === 'ALL' || s.mode === modeFilter),
    [state, modeFilter],
  );

  const weightData = useMemo(
    () => filtered.map((s) => ({ ...s })),
    [filtered],
  );

  return (
    <>
      <ViewHead
        index="03"
        title="Strategies"
        meta={state ? `${state.strategies.length} strategies · ${Object.keys(grouped).length} symbols` : undefined}
        actions={
          <div className="chip-row">
            {MODES.map((m) => (
              <button key={m} className={`fchip ${modeFilter === m ? 'sel' : ''}`} onClick={() => setModeFilter(m)}>{m}</button>
            ))}
          </div>
        }
      />

      {!state ? (
        <Panel><Empty title="No telemetry" hint="Waiting for EA state." /></Panel>
      ) : (
        <div className="stack">
          <div className="split-7-5">
            <Panel title="Registry" meta={`${filtered.length} shown`} flush>
              {filtered.length > 0 ? (
                <div style={{ maxHeight: '56vh', overflowY: 'auto' }}>
                  {Object.entries(grouped)
                    .map(([symbol, list]) => ({ symbol, list: list.filter((s) => modeFilter === 'ALL' || s.mode === modeFilter) }))
                    .filter((g) => g.list.length > 0)
                    .map((g) => (
                      <div key={g.symbol}>
                        <div className="between" style={{ padding: '8px 16px 4px' }}>
                          <span className="mono strong" style={{ fontSize: 12 }}>{g.symbol}</span>
                          <span className="mono muted" style={{ fontSize: 10.5 }}>{g.list.length} strategies</span>
                        </div>
                        {g.list.map((s, i) => (
                          <div key={`${s.name}-${i}`} className="between"
                            style={{ padding: '8px 16px', borderTop: '1px solid var(--border-faint)', gap: 12 }}>
                            <div className="row" style={{ gap: 10, minWidth: 0 }}>
                              <span className="strong" style={{ fontSize: 12.5 }}>{s.name}</span>
                              <span className="muted mono" style={{ fontSize: 10.5 }}>{s.role}</span>
                            </div>
                            <div className="row" style={{ gap: 12, flexShrink: 0 }}>
                              <span className="mono dim" style={{ fontSize: 11, width: 44, textAlign: 'right' }}>w {s.weight.toFixed(2)}</span>
                              <StatusBadge
                                status={s.mode === 'ACTIVE' ? 'online' : s.mode === 'SHADOW' ? 'warning' : 'offline'}
                                label={s.mode} showDot={false}
                              />
                            </div>
                          </div>
                        ))}
                      </div>
                    ))}
                </div>
              ) : <Empty title="No strategies match filter" />}
            </Panel>

            <Panel title="Consensus" meta="per symbol" flush>
              {Object.keys(state.consensus.symbols).length > 0 ? (
                <div style={{ maxHeight: '56vh', overflowY: 'auto' }}>
                  {Object.entries(state.consensus.symbols).map(([symbol, d]) => (
                    <div key={symbol} style={{ padding: '12px 16px', borderBottom: '1px solid var(--border-faint)' }}>
                      <div className="between" style={{ marginBottom: 10 }}>
                        <span className="mono strong" style={{ fontSize: 13 }}>{symbol}</span>
                        <StatusBadge status={d.quorum_met ? 'online' : 'warning'} label={d.quorum_met ? 'Quorum' : 'No quorum'} />
                      </div>
                      <div className="grid cols-3" style={{ gap: 10 }}>
                        <Field k="Signal" v={d.last_signal} cls={d.last_signal === 'BUY' ? 'pos' : d.last_signal === 'SELL' ? 'neg' : 'dim'} />
                        <Field k="Conf" v={pct(d.confidence)} />
                        <Field k="Veto" v={d.veto_code || '—'} cls={d.veto_code ? 'warn' : 'dim'} />
                        <Field k="Buy" v={d.buy_score.toFixed(2)} cls="pos" />
                        <Field k="Sell" v={d.sell_score.toFixed(2)} cls="neg" />
                        <Field k="Cluster" v={d.dominant_cluster} />
                      </div>
                      <div className="mono muted" style={{ fontSize: 10.5, marginTop: 8 }}>
                        {d.voted_strategies}/{d.active_strategies} voted · {d.active_strategies} active
                      </div>
                    </div>
                  ))}
                </div>
              ) : <Empty title="No consensus data" />}
            </Panel>
          </div>

          <Panel title="Weight distribution" meta="consensus weights">
            <div style={{ height: Math.max(140, weightData.length * 30) }}>
              {weightData.length > 0 ? (
                <ResponsiveContainer width="100%" height="100%">
                  <BarChart data={weightData} layout="vertical" margin={{ top: 4, right: 16, left: 8, bottom: 0 }}>
                    <XAxis type="number" tick={axisTick} axisLine={axisLine} tickLine={false} />
                    <YAxis type="category" dataKey="name" width={170} tick={axisTick} axisLine={axisLine} tickLine={false} />
                    <Tooltip contentStyle={tipStyle} cursor={{ fill: 'rgba(148,163,184,0.07)' }}
                      formatter={(v: string | number | readonly (string | number)[] | undefined) => [Number(v ?? 0).toFixed(2), 'Weight']} />
                    <Bar dataKey="weight" radius={[0, 3, 3, 0]} barSize={14} isAnimationActive={false}>
                      {weightData.map((s, i) => (
                        <Cell key={i} fill={s.mode === 'ACTIVE' ? '#22d3ee' : s.mode === 'SHADOW' ? '#fbbf24' : '#525f6d'} />
                      ))}
                    </Bar>
                  </BarChart>
                </ResponsiveContainer>
              ) : <Empty title="Nothing to chart" />}
            </div>
          </Panel>
        </div>
      )}
    </>
  );
}

function Field({ k, v, cls = 'dim' }: { k: string; v: string; cls?: string }) {
  return (
    <div>
      <div className="mono muted" style={{ fontSize: 9, textTransform: 'uppercase', letterSpacing: '0.1em' }}>{k}</div>
      <div className={`mono strong ${cls}`} style={{ fontSize: 13, marginTop: 2 }}>{v}</div>
    </div>
  );
}
