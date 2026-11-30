import { useCallback, useEffect, useRef, useState } from 'react';
import {
  Gauge, Briefcase, Network, ShieldAlert, Brain, TerminalSquare, SlidersHorizontal,
  Sun, Moon, Rows3, Command, X, Info, AlertTriangle, OctagonAlert,
} from 'lucide-react';
import { useEAState } from './hooks/useEAState';
import { parseEATime } from './lib/desk';
import type { EAHistory, EAFeed, AlertEntry } from './types/ea-state';
import Overview from './views/Overview';
import Positions from './views/Positions';
import Strategies from './views/Strategies';
import Risk from './views/Risk';
import AI from './views/AI';
import Logs from './views/Logs';
import Control from './views/Control';

const VIEWS: { id: string; label: string; icon: typeof Gauge; key: string }[] = [
  { id: 'overview', label: 'Overview', icon: Gauge, key: '1' },
  { id: 'positions', label: 'Positions', icon: Briefcase, key: '2' },
  { id: 'strategies', label: 'Strategies', icon: Network, key: '3' },
  { id: 'risk', label: 'Risk', icon: ShieldAlert, key: '4' },
  { id: 'ai', label: 'AI & Consensus', icon: Brain, key: '5' },
  { id: 'logs', label: 'Logs', icon: TerminalSquare, key: '6' },
  { id: 'control', label: 'Execution', icon: SlidersHorizontal, key: '7' },
];

type Density = 'comfortable' | 'compact';

export default function App() {
  const { state, logs, alerts, isConnected, isStateFresh, connectionStatus, reconnect } = useEAState();
  const [theme, setTheme] = useState<string>(() => (document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light'));
  const [density, setDensity] = useState<Density>(() => {
    try { return (localStorage.getItem('ea-density') as Density) || 'comfortable'; } catch { return 'comfortable'; }
  });
  const [view, setView] = useState(() => {
    const h = window.location.hash.replace('#', '');
    return VIEWS.some((v) => v.id === h) ? h : 'overview';
  });
  const [clock, setClock] = useState('');
  const [help, setHelp] = useState(false);
  const [dismissedAlerts, setDismissedAlerts] = useState<Set<number>>(new Set());

  const histRef = useRef<EAHistory>({ equity: [], conf: [] });

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    try { localStorage.setItem('ea-theme', theme); } catch { /* ignore */ }
  }, [theme]);

  useEffect(() => {
    try { localStorage.setItem('ea-density', density); } catch { /* ignore */ }
  }, [density]);

  useEffect(() => {
    const id = setInterval(() => setClock(new Date().toLocaleTimeString('en-GB', { hour12: false })), 1000);
    return () => clearInterval(id);
  }, []);

  // rolling telemetry history for charts (survives view switches)
  useEffect(() => {
    if (!state) return;
    const h = histRef.current;
    const observedAt = parseEATime(state.received_at ?? state.timestamp) ?? new Date();
    const observedTime = observedAt.toLocaleTimeString('en-GB', { hour12: false });
    h.equity = [...h.equity.slice(-99), {
      time: observedTime,
      equity: state.account.equity,
      balance: state.account.balance,
    }];
    const nn = state.ai.neural_net;
    if (nn) {
      h.conf = [...h.conf.slice(-49), {
        time: observedTime,
        confidence: nn.confidence ?? 0,
        conformal: nn.conformal_quantile ?? 0,
      }];
    }
  }, [state]);

  const feed: EAFeed = { state, logs, alerts, isConnected, isStateFresh, connectionStatus, reconnect };

  const goView = (id: string) => {
    setView(id);
    if (window.location.hash !== `#${id}`) history.replaceState(null, '', `#${id}`);
  };

  // deep links: #positions etc.
  useEffect(() => {
    const onHash = () => {
      const h = window.location.hash.replace('#', '');
      if (VIEWS.some((v) => v.id === h)) setView(h);
    };
    window.addEventListener('hashchange', onHash);
    return () => window.removeEventListener('hashchange', onHash);
  }, []);

  // keyboard shortcuts
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement;
      if (t && (t.tagName === 'INPUT' || t.tagName === 'SELECT' || t.tagName === 'TEXTAREA' || t.isContentEditable)) return;
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      const v = VIEWS.find((x) => x.key === e.key);
      if (v) { goView(v.id); return; }
      if (e.key === 't' || e.key === 'T') setTheme((th) => (th === 'dark' ? 'light' : 'dark'));
      else if (e.key === 'd' || e.key === 'D') setDensity((d) => (d === 'compact' ? 'comfortable' : 'compact'));
      else if (e.key === '?') setHelp((h) => !h);
      else if (e.key === 'Escape') setHelp(false);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  const visibleAlerts = alerts.filter((a) => !dismissedAlerts.has(a.id)).slice(0, 4);
  const dismissAlert = useCallback((id: number) => {
    setDismissedAlerts((s) => (s.has(id) ? s : new Set(s).add(id)));
  }, []);

  const mode = state?.execution_mode ?? '—';
  const liveExecution = mode === 'LIVE' || mode === 'AI_ONLY' || mode === 'HYBRID' ||
                        mode === 'AI_ASSISTED' || mode === 'INDICATOR_FILTERED';
  const modeCls = liveExecution ? 'live' : mode === 'SHADOW' || mode === 'INDICATOR_ONLY' ? 'shadow' : 'off';
  const openPnl = state ? state.positions.reduce((s, p) => s + p.profit, 0) : 0;

  return (
    <div className="shell" data-density={density}>
      {/* ---------- sidebar ---------- */}
      <aside className="sidebar">
        <div className="side-brand">
          <span className="glyph"><Command size={15} /></span>
          <div>
            <div className="name">EA·DESK</div>
            <div className="sub">multi-strategy</div>
          </div>
        </div>

        <nav className="nav-label">Console</nav>
        {VIEWS.map((v) => (
          <button key={v.id} className={`nav-item ${view === v.id ? 'active' : ''}`}
            onClick={() => goView(v.id)}>
            <v.icon className="ico" size={15} strokeWidth={1.8} />
            {v.label}
            {v.id === 'logs' && alerts.some((a) => !dismissedAlerts.has(a.id)) && <span className="alert-dot" title="New alerts" />}
            <span className="kbd">{v.key}</span>
          </button>
        ))}

        <div className="side-foot">
          <div className="conn-card">
            <div className="conn-row">
              <span className={`status-dot ${isConnected ? 'connected' : connectionStatus === 'reconnecting' ? 'reconnecting' : 'disconnected'}`} />
              <span className="grow">{!isConnected ? 'NO LINK' : isStateFresh ? 'EA LINK' : 'SERVER ONLY'}</span>
              <span className="mono" style={{ color: isStateFresh ? 'var(--pos)' : 'var(--warn)' }}>{isStateFresh ? 'FRESH' : 'STALE'}</span>
            </div>
            <div className="conn-row">
              <span className="grow">MODE</span>
              <span className={`mode-chip ${modeCls}`}>{mode}</span>
            </div>
            <div className="conn-row">
              <span className="grow">FEED</span>
              <span>{logs.length} logs</span>
            </div>
          </div>
          <div className="side-actions">
            <button className="icon-btn" onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}
              aria-label="Toggle theme" title="Theme (T)">
              {theme === 'dark' ? <Sun size={15} /> : <Moon size={15} />}
            </button>
            <button className="icon-btn" onClick={() => setDensity(density === 'compact' ? 'comfortable' : 'compact')}
              aria-label="Toggle density" title="Density (D)">
              <Rows3 size={15} />
            </button>
            <button className="icon-btn" onClick={() => setHelp(true)} aria-label="Shortcuts" title="Shortcuts (?)">
              <Command size={15} />
            </button>
          </div>
        </div>
      </aside>

      {/* ---------- main ---------- */}
      <div className="main">
        <main className="view" key={view}>
          {view === 'overview' && <Overview feed={feed} hist={histRef} />}
          {view === 'positions' && <Positions feed={feed} />}
          {view === 'strategies' && <Strategies feed={feed} />}
          {view === 'risk' && <Risk feed={feed} />}
          {view === 'ai' && <AI feed={feed} hist={histRef} theme={theme} />}
          {view === 'logs' && <Logs feed={feed} />}
          {view === 'control' && <Control feed={feed} />}
        </main>

        {/* ---------- status bar ---------- */}
        <footer className="statusbar">
          <span className="item">
            <span className={`status-dot ${isConnected ? 'connected' : 'disconnected'}`} />
            <span className="val">{isStateFresh ? 'LIVE FEED' : state ? 'STALE SNAPSHOT' : connectionStatus.toUpperCase()}</span>
          </span>
          <span className="sep" />
          <span className="item">MODE <span className="val">{mode}</span></span>
          {state && (
            <>
              <span className="sep" />
              <span className="item">POS <span className="val">{state.positions.length}</span></span>
              <span className="item">P&L <span className={`val ${openPnl >= 0 ? 'pos' : 'neg'}`}>{openPnl >= 0 ? '+' : '−'}${Math.abs(openPnl).toFixed(2)}</span></span>
              <span className="item">EQ <span className="val">${state.account.equity.toFixed(2)}</span></span>
            </>
          )}
          <span className="grow" />
          <span className="item">{clock}</span>
          <span className="sep" />
          <span className="item" style={{ cursor: 'pointer' }} onClick={() => setHelp(true)}>?</span>
        </footer>
      </div>

      {/* ---------- toasts ---------- */}
      <div className="toasts">
        {visibleAlerts.map((a) => <Toast key={a.id} alert={a} onDone={dismissAlert} />)}
      </div>

      {/* ---------- help ---------- */}
      {help && (
        <div className="overlay" onClick={() => setHelp(false)}>
          <div className="help-card" onClick={(e) => e.stopPropagation()}>
            <div className="between" style={{ marginBottom: 14 }}>
              <h3>Keyboard shortcuts</h3>
              <button className="icon-btn" onClick={() => setHelp(false)} aria-label="Close"><X size={14} /></button>
            </div>
            <div className="help-grid">
              {VIEWS.map((v) => (
                <div className="hk" key={v.id}><kbd>{v.key}</kbd>{v.label}</div>
              ))}
              <div className="hk"><kbd>T</kbd>Toggle theme</div>
              <div className="hk"><kbd>D</kbd>Toggle density</div>
              <div className="hk"><kbd>?</kbd>This help</div>
              <div className="hk"><kbd>Esc</kbd>Close</div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function Toast({ alert, onDone }: { alert: AlertEntry; onDone: (id: number) => void }) {
  const { id } = alert;
  useEffect(() => {
    const t = setTimeout(() => onDone(id), 7000);
    return () => clearTimeout(t);
  }, [id, onDone]);
  const Icon = alert.severity === 'error' ? OctagonAlert : alert.severity === 'warning' ? AlertTriangle : Info;
  const color = alert.severity === 'error' ? 'var(--neg)' : alert.severity === 'warning' ? 'var(--warn)' : 'var(--accent)';
  return (
    <div className={`toast sev-${alert.severity}`} onClick={() => onDone(id)} role="status">
      <Icon size={14} className="t-ico" style={{ color }} />
      <span className="t-msg">{alert.message}</span>
      <span className="t-time">{new Date(alert.timestamp).toLocaleTimeString('en-GB', { hour12: false })}</span>
    </div>
  );
}
