import { useState, type MutableRefObject } from 'react';
import {
  AreaChart, Area, XAxis, YAxis, Tooltip, ResponsiveContainer,
} from 'recharts';
import type { EAFeed, EAHistory, EAState } from '../types/ea-state';
import NeuralNetViz from '../components/shared/NeuralNetViz';
import { AIModelSelector } from '../components/ai/AIModelSelector';
import { ModelTopology } from '../components/ai/ModelTopology';
import StatusBadge from '../components/shared/StatusBadge';
import {
  ViewHead, Panel, KV, Micro, Empty,
} from '../components/shared/ui';
import { pct, tipStyle, tipLabel, axisTick } from '../lib/desk';

export default function AI({ feed, hist, theme }: { feed: EAFeed; hist: MutableRefObject<EAHistory>; theme: string }) {
  const { state } = feed;
  const [selectedModel, setSelectedModel] = useState<'Neural Net (MLP)' | 'Transformer' | 'Ensemble' | 'ONNX' | 'Meta-Labeler'>('Neural Net (MLP)');
  const conf = hist.current.conf;
  const nn = state?.ai.neural_net;
  const regime = state?.ai.regime;

  return (
    <>
      <ViewHead
        index="05"
        title="AI & Consensus"
        meta={state?.ai.features_total !== undefined ? `features ${state.ai.features_total}` : undefined}
      />
      {!state ? (
        <Panel><Empty title="No telemetry" hint="Waiting for EA state." /></Panel>
      ) : (
        <div className="stack">
          {/* ---------- stat strip ---------- */}
          <div className="grid cols-6">
            <Micro k="NN signal" v={nn?.signal ?? '—'} cls={nn?.signal === 'BUY' ? 'pos' : nn?.signal === 'SELL' ? 'neg' : ''} />
            <Micro k="Confidence" v={nn?.confidence !== undefined ? pct(nn.confidence) : '—'} />
            <Micro k="Conformal Q" v={nn?.conformal_quantile?.toFixed(3) ?? '—'} />
            <Micro k="Regime" v={regime?.current ?? '—'} />
            <Micro k="Labels" v={nn?.labels_resolved?.toString() ?? '—'} />
            <Micro k="Train steps" v={nn?.training_steps?.toLocaleString() ?? '—'} />
          </div>

          {/* ---------- neural viz + confidence ---------- */}
          <div className="grid split-5-7" style={{ alignItems: 'stretch' }}>
            <div className="netframe">
              <div className="between" style={{ width: '100%', marginBottom: 8 }}>
                <span className="divider-label" style={{ margin: 0 }}>Neural network</span>
                <StatusBadge status={nn?.active ? 'online' : 'offline'} label={nn?.active ? 'Live' : 'Off'} />
              </div>
              <NeuralNetViz confidence={nn?.confidence ?? 0.5} signal={nn?.signal ?? 'NONE'}
                training={false} theme={theme} regime={regime?.current ?? 'RANGE'} width={380} height={220} />
              <div className="netlegend">
                <span className="li"><span className="sw" style={{ background: 'var(--accent)' }} /> Active</span>
                <span className="li"><span className="sw" style={{ background: 'var(--text-3)' }} /> Inactive</span>
              </div>
            </div>
            <Panel title="Confidence timeline" meta="rolling window">
              <div style={{ height: 210 }}>
                {conf.length > 1 ? (
                  <ResponsiveContainer width="100%" height="100%">
                    <AreaChart data={conf} margin={{ top: 6, right: 8, left: 0, bottom: 0 }}>
                      <defs>
                        <linearGradient id="confGrad" x1="0" y1="0" x2="0" y2="1">
                          <stop offset="0%" stopColor="rgba(34,211,238,0.20)" />
                          <stop offset="100%" stopColor="rgba(34,211,238,0)" />
                        </linearGradient>
                      </defs>
                      <XAxis dataKey="time" tick={axisTick} axisLine={false} tickLine={false} minTickGap={36} />
                      <YAxis tick={axisTick} axisLine={false} tickLine={false} domain={[0, 1]} width={30} />
                      <Tooltip contentStyle={tipStyle} labelStyle={tipLabel} isAnimationActive={false}
                        formatter={(v: string | number | readonly (string | number)[] | undefined) => [Number(v ?? 0).toFixed(3), 'Confidence']} />
                      <Area type="monotone" dataKey="confidence" stroke="#22d3ee" strokeWidth={1.6} fill="url(#confGrad)" isAnimationActive={false} />
                      <Area type="monotone" dataKey="conformal" stroke="#fbbf24" strokeWidth={1} fill="none" strokeDasharray="4 3" isAnimationActive={false} />
                    </AreaChart>
                  </ResponsiveContainer>
                ) : <Empty title="Collecting…" />}
              </div>
              <div className="row" style={{ gap: 16, marginTop: 6 }}>
                <span className="mono muted" style={{ fontSize: 10.5 }}><span style={{ color: '#22d3ee' }}>—</span> confidence</span>
                <span className="mono muted" style={{ fontSize: 10.5 }}><span style={{ color: '#fbbf24' }}>- -</span> conformal q</span>
              </div>
            </Panel>
          </div>

          {/* ---------- model explorer ---------- */}
          <Panel title="Model explorer" meta="local preview — does not reconfigure the EA">
            <AIModelSelector selected={selectedModel} onSelect={setSelectedModel} />
            <ModelTopology modelName={selectedModel} />
          </Panel>

          <div className="grid split-6-6" style={{ alignItems: 'start' }}>
            {/* regime */}
            <Panel title="Market regime">
              <div className="between" style={{ marginBottom: 12 }}>
                <span className="mono strong" style={{ fontSize: 18 }}>{regime?.current ?? '—'}</span>
                <span className="mono muted" style={{ fontSize: 11 }}>HMM state</span>
              </div>
              {regimeBars(regime).length > 0 ? (
                <div className="stack" style={{ gap: 10 }}>
                  {regimeBars(regime).map((r) => (
                    <div key={r.label}>
                      <div className="between" style={{ fontSize: 11.5, marginBottom: 4 }}>
                        <span className="dim mono" style={{ fontSize: 11 }}>{r.label}</span>
                        <span className="mono">{r.value}%</span>
                      </div>
                      <div className="bar"><div className="bar-fill" style={{ width: `${r.value}%` }} /></div>
                    </div>
                  ))}
                </div>
              ) : <Empty title="Regime probabilities unavailable" />}
              <div className="empty" style={{ padding: '18px 10px 6px' }}>Transition probabilities are not provided by EA telemetry.</div>
            </Panel>

            {/* adapters */}
            <Panel title="AI adapters">
              <div className="grid cols-2" style={{ gap: 10 }}>
                {([['ONNX', state.ai.onnx], ['Ensemble', state.ai.ensemble], ['Transformer', state.ai.transformer]] as const).map(([key, d]) => (
                  <div key={key} style={{ padding: '10px 12px', border: '1px solid var(--border-faint)', borderRadius: 8, background: 'var(--surface-2)' }}>
                    <div className="between" style={{ marginBottom: 6 }}>
                      <span className="mono strong" style={{ fontSize: 12 }}>{key}</span>
                      <StatusBadge status={d.active ? 'online' : 'offline'} label={d.active ? 'on' : 'off'} showDot={false} />
                    </div>
                    <div className="mono muted" style={{ fontSize: 10.5 }}>
                      {d.votes !== undefined && <>V {d.votes} · </>}
                      {d.conf !== undefined && <>C {pct(d.conf)} · </>}
                      {d.accuracy !== undefined && <>A {pct(d.accuracy)}</>}
                    </div>
                  </div>
                ))}
              </div>
              <div className="empty" style={{ padding: '18px 10px 6px' }}>Stage-level pipeline gate outcomes are not exposed by the EA.</div>
            </Panel>
          </div>

          {/* ---------- detail grids ---------- */}
          <div className="grid cols-4">
            <Panel title="Neural net" flush>
              <div style={{ padding: '6px 16px 12px' }}>
                <KV k="Signal" v={nn?.signal ?? '—'} cls={nn?.signal === 'BUY' ? 'pos' : nn?.signal === 'SELL' ? 'neg' : 'dim'} />
                <KV k="Confidence" v={nn?.confidence !== undefined ? pct(nn.confidence) : '—'} />
                <KV k="Conformal α" v={nn?.conformal_alpha?.toFixed(3) ?? '—'} />
                <KV k="Asset class" v={nn?.asset_class?.toString() ?? '—'} />
                <KV k="Barrier k" v={nn?.barrier_k?.toFixed(2) ?? '—'} />
                <KV k="Vert bars" v={nn?.barrier_vert_bars?.toString() ?? '—'} />
                <KV k="Trade labels" v={nn?.trade_linked_labels?.toString() ?? '—'} />
                <KV k="Norm ready" v={nn?.normalization_ready ? 'YES' : 'NO'} cls={nn?.normalization_ready ? 'pos' : 'neg'} />
              </div>
            </Panel>
            <Panel title="Meta-labeler" flush>
              <div style={{ padding: '6px 16px 12px' }}>
                <KV k="Features" v={state.ai.meta_labeler?.features?.toString() ?? '—'} />
                <KV k="Cooldown" v={state.ai.meta_labeler?.cooldown?.toString() ?? '—'} />
                <KV k="Early stop" v={state.ai.meta_labeler?.early_stop_patience?.toString() ?? '—'} />
                <KV k="Win rate" v={state.ai.meta_labeler?.recent_win_rate !== undefined ? pct(state.ai.meta_labeler.recent_win_rate) : '—'} />
                <KV k="Avg conf" v={state.ai.meta_labeler?.recent_avg_confidence !== undefined ? pct(state.ai.meta_labeler.recent_avg_confidence) : '—'} />
                <KV k="Samples" v={state.ai.meta_labeler?.samples_since_train?.toString() ?? '—'} />
              </div>
            </Panel>
            <Panel title="Attention weights">
              <Empty title="Unavailable" hint="The EA does not publish transformer attention weights." />
            </Panel>
            <Panel title="Pipeline gates">
              <Empty title="Unavailable" hint="Stage-level gate outcomes are not exposed by the EA." />
            </Panel>
          </div>
        </div>
      )}
    </>
  );
}

function regimeBars(regime?: EAState['ai']['regime']): { label: string; value: number }[] {
  if (!regime) return [];
  return [
    { label: 'Trend', value: regime.trend_prob },
    { label: 'Range', value: regime.range_prob },
    { label: 'Volatile', value: regime.volatile_prob },
    { label: 'Spike', value: regime.spike_prob },
  ].filter((r): r is { label: string; value: number } =>
    r.value !== undefined && Number.isFinite(r.value) && r.value >= 0,
  ).map((r) => ({ label: r.label, value: Math.round(r.value * 100) }));
}
