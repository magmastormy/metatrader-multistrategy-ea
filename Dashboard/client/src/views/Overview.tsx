import { useMemo, type MutableRefObject } from 'react';
import {
  AreaChart, Area, XAxis, YAxis, Tooltip, ResponsiveContainer, ReferenceLine,
} from 'recharts';
import type { EAFeed, EAHistory } from '../types/ea-state';
import StatusBadge from '../components/shared/StatusBadge';
import AnimatedCounter from '../components/shared/AnimatedCounter';
import {
  ViewHead, Panel, KV, Empty,
} from '../components/shared/ui';
import { fmtTime, pct, money, money0, tone, tipStyle, tipLabel, axisTick } from '../lib/desk';

export default function Overview({ feed, hist }: { feed: EAFeed; hist: MutableRefObject<EAHistory> }) {
  const { state, isConnected, isStateFresh, connectionStatus, reconnect } = feed;
  const eq = hist.current.equity;
  const liveExecution = state?.execution_mode === 'LIVE' || state?.execution_mode === 'AI_ONLY' ||
                        state?.execution_mode === 'HYBRID' || state?.execution_mode === 'AI_ASSISTED' ||
                        state?.execution_mode === 'INDICATOR_FILTERED';
  const mode = state?.execution_mode ?? '—';
  const modeCls = liveExecution ? 'live' : mode === 'SHADOW' || mode === 'INDICATOR_ONLY' ? 'shadow' : 'off';

  const unrealized = state ? state.account.equity - state.account.balance : 0;
  const posPnl = useMemo(
    () => (state ? state.positions.reduce((s, p) => s + p.profit, 0) : 0),
    [state],
  );

  const statusMeta = !isConnected
    ? connectionStatus === 'reconnecting' ? 'reconnecting…'
    : connectionStatus === 'error' ? 'connection failed, click Reconnect to retry'
    : 'connecting…'
    : !isStateFresh ? 'stale EA snapshot'
    : liveExecution ? 'streaming · live'
    : 'streaming · monitoring';

  return (
    <>
      <ViewHead
        index="01"
        title="Overview"
        meta={statusMeta}
        actions={
          <button className="btn ghost sm" onClick={reconnect} disabled={isConnected}>
            Reconnect
          </button>
        }
      />

      {!state ? (
        <Panel><Empty title="Waiting for EA telemetry" hint="Start the dashboard server and attach the EA." /></Panel>
      ) : (
        <div className="stack">
          {/* ---------- command hero ---------- */}
          <div className="hero">
            <div className="hero-l">
              <div className="between">
                <span className="hero-label">Equity</span>
                <span
                  className={`status-dot ${isStateFresh ? 'connected' : connectionStatus === 'reconnecting' ? 'reconnecting' : 'disconnected'}`}
                  onClick={!isStateFresh ? reconnect : undefined}
                  style={{ cursor: !isStateFresh ? 'pointer' : 'default' }}
                  title={isStateFresh ? 'Connected' : 'Click to retry'}
                />
              </div>
              <div>
                <div className="hero-value tnum">
                  <AnimatedCounter value={state.account.equity} prefix="$" decimals={2} />
                </div>
                <div className="hero-delta" style={{ marginTop: 8 }}>
                  <span className={`mono strong ${tone(unrealized)}`}>
                    {unrealized >= 0 ? '+' : '−'}${money(Math.abs(unrealized))}
                  </span>
                  <span className="mono muted" style={{ fontSize: 11 }}>unrealized</span>
                </div>
              </div>
              <div className="hero-side" style={{ padding: 0 }}>
                <div className="kv2">
                  <span className="k">Balance</span>
                  <span className="v"><AnimatedCounter value={state.account.balance} prefix="$" decimals={2} /></span>
                </div>
                <div className="kv2">
                  <span className="k">Free margin</span>
                  <span className="v">${money(state.account.free_margin)}</span>
                </div>
                <div className="kv2">
                  <span className="k">Margin level</span>
                  <span className={`v ${state.account.margin_level > 0 && state.account.margin_level < 200 ? 'neg' : ''}`}>{state.account.margin_level > 0 ? `${state.account.margin_level.toFixed(1)}%` : 'N/A'}</span>
                </div>
                <div className="kv2">
                  <span className="k">Mode</span>
                  <span className={`v`}><span className={`mode-chip ${modeCls}`}>{mode}</span></span>
                </div>
              </div>
            </div>
            <div className="hero-r">
              <div className="between" style={{ marginBottom: 4 }}>
                <span className="hero-label">Equity curve · last {eq.length} ticks</span>
                <span className="mono muted" style={{ fontSize: 10 }}>{fmtTime(state.received_at ?? state.timestamp)}</span>
              </div>
              <div className="chart">
                {eq.length > 1 ? (
                  <ResponsiveContainer width="100%" height="100%">
                    <AreaChart data={eq} margin={{ top: 6, right: 4, left: 4, bottom: 0 }}>
                      <defs>
                        <linearGradient id="eqGrad" x1="0" y1="0" x2="0" y2="1">
                          <stop offset="0%" stopColor="rgba(34,211,238,0.22)" />
                          <stop offset="100%" stopColor="rgba(34,211,238,0)" />
                        </linearGradient>
                      </defs>
                      <XAxis dataKey="time" tick={axisTick} axisLine={false} tickLine={false} minTickGap={40} />
                      <YAxis tick={axisTick} axisLine={false} tickLine={false} width={46} domain={['auto', 'auto']}
                        tickFormatter={(v: number) => `$${(v / 1000).toFixed(1)}k`} />
                      <Tooltip contentStyle={tipStyle} labelStyle={tipLabel}
                        formatter={(v: string | number | readonly (string | number)[] | undefined) => [`$${Number(v ?? 0).toFixed(2)}`, 'Equity']} />
                      <ReferenceLine y={state.account.balance} stroke="rgba(148,163,184,0.35)" strokeDasharray="3 3" />
                      <Area type="monotone" dataKey="equity" stroke="#22d3ee" strokeWidth={1.6} fill="url(#eqGrad)" isAnimationActive={false} />
                    </AreaChart>
                  </ResponsiveContainer>
                ) : <Empty title="Collecting equity data" hint="History builds as ticks arrive." />}
              </div>
            </div>
          </div>

          {/* ---------- quote strip ---------- */}
          <div className="strip">
            <StripCell k="Win rate" v={state.performance.total_trades > 0 ? pct(state.performance.win_rate) : 'N/A'} s="of closed trades" />
            <StripCell k="Profit factor" v={state.performance.total_trades > 0 ? state.performance.profit_factor.toFixed(2) : 'N/A'} s={state.performance.total_trades > 0 ? `avg W ${money0(state.performance.avg_win)} / L ${money0(state.performance.avg_loss)}` : undefined} />
            <StripCell k="Sharpe" v={state.performance.total_trades > 0 ? state.performance.sharpe_ratio.toFixed(2) : 'N/A'} s={state.performance.total_trades > 0 ? `max DD ${state.performance.max_drawdown.toFixed(1)}%` : undefined} />
            <StripCell k="Recovery" v={state.performance.total_trades > 0 ? state.performance.recovery_factor.toFixed(2) : 'N/A'} s={state.performance.total_trades > 0 ? 'net / max DD' : undefined} />
            <StripCell k="Net P/L" v={`$${money0(state.performance.net_profit)}`} cls={tone(state.performance.net_profit)} s={`${money0(state.performance.total_trades)} trades`} />
            <StripCell k="Drawdown" v={`${state.risk.current_drawdown_pct.toFixed(2)}%`} cls={state.risk.current_drawdown_pct > 5 ? 'neg' : ''} s={`gate ${state.risk.gate_approved}✓ / ${state.risk.gate_rejected}✗`} />
          </div>

          {/* ---------- main grid ---------- */}
          <div className="grid cols-3">
            <Panel title="Open positions" meta={`${state.positions.length} open · ${posPnl >= 0 ? '+' : '−'}$${money(Math.abs(posPnl))}`} flush>
              {state.positions.length > 0 ? (
                <table className="table">
                  <thead><tr><th>Symbol</th><th>Side</th><th className="num">Lots</th><th className="num">P&L</th><th>Strategy</th></tr></thead>
                  <tbody>
                    {state.positions.slice(0, 6).map((p) => (
                      <tr key={p.ticket}>
                        <td className="strong mono">{p.symbol}</td>
                        <td><span className={`pill ${p.type === 'BUY' ? 'buy' : 'sell'}`}>{p.type}</span></td>
                        <td className="num mono">{p.lots.toFixed(2)}</td>
                        <td className={`num mono strong ${tone(p.profit)}`}><AnimatedCounter value={p.profit} prefix="$" decimals={2} /></td>
                        <td className="dim" style={{ fontSize: 11.5 }}>{p.strategy}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : <Empty title="Flat" hint="No open positions." />}
            </Panel>

            <Panel title="Heartbeat" meta="cumulative">
              <div className="hb-grid">
                <HB k="Scans" v={state.heartbeat.scans} />
                <HB k="Signals" v={state.heartbeat.signals_generated} />
                <HB k="Validated" v={state.heartbeat.signals_validated} />
                <HB k="Opened" v={state.heartbeat.trades_opened} />
                <HB k="Shadow" v={state.heartbeat.shadow_trades} />
                <HB k="Spikes" v={state.heartbeat.spike_events} />
              </div>
              <div style={{ marginTop: 12 }}>
                <KV k="Python bridge" v={state.python_bridge.connected ? `v${state.python_bridge.version}` : 'offline'} cls={state.python_bridge.connected ? 'pos' : 'neg'} />
                <KV k="Bridge errors" v={money0(state.python_bridge.errors)} cls={state.python_bridge.errors > 0 ? 'warn' : 'dim'} />
              </div>
            </Panel>

            <div className="stack">
              <Panel title="Scalp engine">
                {state.scalp.available ? (
                  <>
                    <div className="between" style={{ marginBottom: 10 }}>
                      <StatusBadge status={state.scalp.active ? 'online' : 'offline'} label={state.scalp.active ? 'Active' : 'Inactive'} />
                      <span className="mono dim" style={{ fontSize: 11.5 }}>{state.scalp.open_positions}/{state.scalp.max_positions} pos</span>
                    </div>
                    <KV k="Pending async" v={state.scalp.pending_async?.toString() ?? 'N/A'} />
                  </>
                ) : <Empty title="Unavailable" hint="Scalp telemetry not connected." />}
              </Panel>

              <Panel title="Consensus">
                {Object.keys(state.consensus.symbols).length > 0 ? (
                  <div className="stack" style={{ gap: 8 }}>
                    {Object.entries(state.consensus.symbols).map(([sym, d]) => (
                      <div key={sym} className="between" style={{ padding: '8px 10px', border: '1px solid var(--border-faint)', borderRadius: 7, background: 'var(--surface-2)' }}>
                        <span className="mono strong" style={{ fontSize: 12.5 }}>{sym}</span>
                        <span className={`mono strong ${d.last_signal === 'BUY' ? 'pos' : d.last_signal === 'SELL' ? 'neg' : 'dim'}`} style={{ fontSize: 12 }}>{d.last_signal}</span>
                        <span className="mono muted" style={{ fontSize: 11 }}>{pct(d.confidence)}</span>
                        <StatusBadge status={d.quorum_met ? 'online' : 'warning'} label={d.quorum_met ? 'Q' : 'NoQ'} showDot={false} />
                      </div>
                    ))}
                  </div>
                ) : <Empty title="No consensus data" />}
              </Panel>
            </div>
          </div>
        </div>
      )}
    </>
  );
}

function StripCell({ k, v, s, cls = '' }: { k: string; v: string; s?: string; cls?: string }) {
  return (
    <div className="cell">
      <span className="k">{k}</span>
      <span className={`v ${cls}`}>{v}</span>
      {s && <span className="s">{s}</span>}
    </div>
  );
}

function HB({ k, v }: { k: string; v: number | undefined }) {
  return (
    <div className="hb-cell">
      <div className="n">{v === undefined ? 'N/A' : money0(v)}</div>
      <div className="l">{k}</div>
    </div>
  );
}
