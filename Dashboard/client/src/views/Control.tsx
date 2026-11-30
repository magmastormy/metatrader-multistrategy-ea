import type { EAFeed } from '../types/ea-state';
import StatusBadge from '../components/shared/StatusBadge';
import { ViewHead, Panel, KV, Empty } from '../components/shared/ui';
import { fmtTime, isLiveExecutionMode, modeChipClass, money0 } from '../lib/desk';

export default function Control({ feed }: { feed: EAFeed }) {
  const { state, isConnected, isStateFresh, connectionStatus, reconnect } = feed;
  const b = state?.python_bridge;
  const errRate = b && b.requests > 0 ? (b.errors / b.requests) * 100 : 0;

  return (
    <>
      <ViewHead index="07" title="Execution" meta="read-only console" />
      <div className="grid cols-3" style={{ alignItems: 'start' }}>
        <Panel title="Connection">
          <div className="between" style={{ marginBottom: 10 }}>
            <span className="row" style={{ gap: 8 }}>
              <span className={`status-dot ${isConnected ? 'connected' : connectionStatus === 'reconnecting' ? 'reconnecting' : 'disconnected'}`} />
              <span className="mono strong" style={{ fontSize: 13 }}>
                {!isConnected ? connectionStatus === 'reconnecting' ? 'RECONNECTING' : connectionStatus === 'error' ? 'ERROR' : 'OFFLINE'
                  : isStateFresh ? 'CONNECTED' : 'STALE SNAPSHOT'}
              </span>
            </span>
            <button className="btn sm" onClick={reconnect} disabled={isConnected}>Reconnect</button>
          </div>
          <KV k="Endpoint" v="ws://127.0.0.1:8765/ws" />
          <KV k="Transport" v={connectionStatus} />
          <KV k="EA snapshot" v={isStateFresh ? 'Fresh' : 'Stale'} cls={isStateFresh ? 'pos' : 'warn'} />
          <KV k="Last tick" v={state ? fmtTime(state.received_at ?? state.timestamp) : '—'} />
        </Panel>

        <Panel title="Execution mode">
          <div className="between" style={{ marginBottom: 10 }}>
            <span className={`mode-chip ${modeChipClass(state?.execution_mode)}`}
              style={{ fontSize: 13, padding: '6px 12px' }}>
              {state?.execution_mode ?? '—'}
            </span>
            <StatusBadge
              status={isLiveExecutionMode(state?.execution_mode) ? 'danger' : state?.execution_mode === 'SHADOW' ? 'warning' : 'offline'}
              label={isLiveExecutionMode(state?.execution_mode) ? 'Real orders' : state?.execution_mode === 'SHADOW' ? 'Paper' : 'Disabled'}
            />
          </div>
          <KV k="Heartbeat scans" v={state ? money0(state.heartbeat.scans) : '—'} />
          <KV k="Trades opened" v={state ? money0(state.heartbeat.trades_opened) : '—'} />
          <KV k="Shadow trades" v={state?.heartbeat.shadow_trades !== undefined ? money0(state.heartbeat.shadow_trades) : 'N/A'} />
        </Panel>

        <Panel title="Python bridge">
          {b ? (
            <>
              <div className="between" style={{ marginBottom: 10 }}>
                <StatusBadge status={b.connected ? 'online' : 'offline'} label={b.connected ? 'Linked' : 'Down'} />
                <span className="mono muted" style={{ fontSize: 11 }}>v{b.version}</span>
              </div>
              <KV k="Requests" v={money0(b.requests)} />
              <KV k="OK" v={money0(b.ok)} cls="pos" />
              <KV k="Errors" v={money0(b.errors)} cls={b.errors > 0 ? 'neg' : 'dim'} />
              <KV k="Error rate" v={`${errRate.toFixed(2)}%`} cls={errRate > 1 ? 'neg' : errRate > 0.1 ? 'warn' : 'dim'} />
            </>
          ) : <Empty title="No bridge data" />}
        </Panel>
      </div>

      <div style={{ marginTop: 'var(--gap)' }}>
      <Panel title="About this console">
        <div className="stack" style={{ gap: 8 }}>
          <p className="note">
            This dashboard is <strong>read-only</strong>. It mirrors EA telemetry over a local WebSocket —
            it cannot place, modify, or cancel orders.
          </p>
          <p className="note">
            To change strategy inputs, risk limits, or to stop trading, use the MetaTrader terminal
            (EA inputs / the Experts tab). Emergency actions live there, not here.
          </p>
          <p className="note mono" style={{ fontSize: 11 }}>
            shortcuts: <span className="accent">1–7</span> switch views · <span className="accent">T</span> theme ·{' '}
            <span className="accent">D</span> density · <span className="accent">?</span> help
          </p>
        </div>
      </Panel>
      </div>
    </>
  );
}
