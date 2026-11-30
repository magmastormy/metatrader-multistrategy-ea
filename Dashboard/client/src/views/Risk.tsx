import type { EAFeed } from '../types/ea-state';
import StatusBadge from '../components/shared/StatusBadge';
import { ViewHead, Panel, KV, Gauge, Empty, Bar } from '../components/shared/ui';
import { modeChipClass } from '../lib/desk';

export default function Risk({ feed }: { feed: EAFeed }) {
  const { state } = feed;
  const r = state?.risk;

  const gateTotal = r ? r.gate_approved + r.gate_rejected : 0;
  const approvePct = gateTotal > 0 ? (r!.gate_approved / gateTotal) * 100 : 0;

  return (
    <>
      <ViewHead
        index="04"
        title="Risk"
        meta={r ? `gate ${r.gate_approved} approved / ${r.gate_rejected} rejected` : undefined}
      />
      {!state || !r ? (
        <Panel><Empty title="No telemetry" hint="Waiting for EA state." /></Panel>
      ) : (
        <div className="grid split-8-4" style={{ alignItems: 'start' }}>
          <div className="stack">
            <Gauge label="Daily risk used" used={r.daily_risk_used_pct} max={r.max_daily_risk_pct}
              detail={`${r.daily_risk_used_pct.toFixed(2)}% / ${r.max_daily_risk_pct.toFixed(2)}% budget`} />
            <Gauge label="Daily entry risk" used={r.daily_entry_risk_pct} max={r.max_daily_risk_pct}
              detail={`${r.daily_entry_risk_pct.toFixed(2)}% committed`} />
            <Gauge label="Open exposure" used={r.open_exposure_pct} max={100}
              detail={`${r.open_exposure_pct.toFixed(2)}% of equity`} />
            <Gauge label="Portfolio risk" used={r.portfolio_risk_pct} max={100}
              detail={`${r.portfolio_risk_pct.toFixed(2)}% aggregate`} />

            <Panel title="Current drawdown">
              <div className="row" style={{ gap: 18 }}>
                <span className={`mono strong ${r.current_drawdown_pct > 5 ? 'neg' : r.current_drawdown_pct > 2 ? 'warn' : 'pos'}`}
                  style={{ fontSize: 30, fontVariantNumeric: 'tabular-nums' }}>
                  {r.current_drawdown_pct.toFixed(2)}%
                </span>
                <div style={{ flex: 1 }}>
                  <Bar value={r.current_drawdown_pct} max={Math.max(r.current_drawdown_pct, 10)}
                    tone={r.current_drawdown_pct > 5 ? 'neg' : r.current_drawdown_pct > 2 ? 'warn' : 'mix'} lg />
                  <div className="mono muted" style={{ fontSize: 10, marginTop: 6 }}>
                    peak-to-trough on live equity
                  </div>
                </div>
              </div>
            </Panel>
          </div>

          <div className="stack">
            <Panel title="Mode status">
              <KV k="Conservative" v={<StatusBadge status={r.conservative_mode ? 'danger' : 'offline'} label={r.conservative_mode ? 'ACTIVE' : 'OFF'} />} />
              <KV k="Emergency" v={<StatusBadge status={r.emergency_mode ? 'danger' : 'offline'} label={r.emergency_mode ? 'ACTIVE' : 'OFF'} />} />
              <KV k="Exec mode" v={<span className={`mode-chip ${modeChipClass(state.execution_mode)}`}>{state.execution_mode}</span>} />
            </Panel>

            <Panel title="Risk gate">
              <div className="grid cols-2" style={{ gap: 10, marginBottom: 10 }}>
                <div>
                  <div className="mono muted" style={{ fontSize: 10, textTransform: 'uppercase', letterSpacing: '0.1em' }}>Approved</div>
                  <div className="mono strong pos" style={{ fontSize: 22, fontVariantNumeric: 'tabular-nums' }}>{r.gate_approved}</div>
                </div>
                <div>
                  <div className="mono muted" style={{ fontSize: 10, textTransform: 'uppercase', letterSpacing: '0.1em' }}>Rejected</div>
                  <div className="mono strong neg" style={{ fontSize: 22, fontVariantNumeric: 'tabular-nums' }}>{r.gate_rejected}</div>
                </div>
              </div>
              <div className="bar">
                <div className="bar-fill pos" style={{ width: `${approvePct}%` }} />
                <div className="bar-fill neg" style={{ width: `${100 - approvePct}%` }} />
              </div>
              <div className="mono muted" style={{ fontSize: 10, marginTop: 6 }}>{gateTotal > 0 ? `${approvePct.toFixed(1)}% approval rate` : 'No gate decisions yet'}</div>
            </Panel>

            <Panel title="Budgets">
              <KV k="Risk / trade" v={`${r.active_risk_per_trade_pct.toFixed(2)}%`} />
              <KV k="Daily MtM loss" v={`${r.daily_mtm_loss_pct.toFixed(2)}%`} cls={r.daily_mtm_loss_pct > 2 ? 'warn' : ''} />
              <KV k="Max daily risk" v={`${r.max_daily_risk_pct.toFixed(2)}%`} />
            </Panel>
          </div>
        </div>
      )}
    </>
  );
}
