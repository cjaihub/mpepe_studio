import React, { useCallback, useEffect, useState } from 'react';
import { getFunctions, httpsCallable } from 'firebase/functions';
import { getApp } from 'firebase/app';
import './dashboardMoney.css';

/**
 * Admin "Dashboard & money" (docs/plans/DASHBOARD_PLAN.md §3), read-only first version.
 * Platform totals, money held, withdrawals waiting, top creators, and account lookup.
 * All numbers come from the adminPlatformSummary / adminAccountLookup functions (real data,
 * admins only). Every summary and lookup is logged in admin_audit.
 */
const call = (name, timeout = 130000) => httpsCallable(getFunctions(getApp()), name, { timeout });
const n = (v) => (typeof v === 'number' ? v.toLocaleString('en-US') : '—');
const usd = (v) => (typeof v === 'number' ? `$${v.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}` : '—');
const hours = (ms) => (typeof ms === 'number' ? `${Math.round(ms / 3600000).toLocaleString('en-US')} h` : '—');
const when = (ms) => (ms ? new Date(ms).toLocaleString() : '—');

function Tile({ label, value, hint }) {
  return (
    <div className="dm-tile">
      <span className="dm-tile-label">{label}</span>
      <strong className="dm-tile-value">{value}</strong>
      {hint && <span className="dm-tile-hint">{hint}</span>}
    </div>
  );
}

function Bars({ series, field }) {
  const max = Math.max(1, ...series.map((d) => d[field] || 0));
  if (!series.length) return <p className="wa-muted">Not enough data yet.</p>;
  return (
    <div className="dm-bars" role="img" aria-label={`${field} per day`}>
      {series.map((d) => (
        <div key={d.day} className="dm-bar" title={`${d.day}: ${n(d[field] || 0)}`}>
          <span style={{ height: `${Math.max(2, ((d[field] || 0) / max) * 100)}%` }} />
        </div>
      ))}
    </div>
  );
}

function TopList({ title, rows, field, format }) {
  return (
    <div className="wa-card">
      <h4>{title}</h4>
      {!rows?.length ? (
        <p className="wa-muted">Not enough data yet.</p>
      ) : (
        <table className="dm-table">
          <tbody>
            {rows.map((r, i) => (
              <tr key={r.uid}>
                <td className="dm-rank">{i + 1}</td>
                <td>
                  {r.name || 'No name'} <span className="wa-muted">{r.username ? `@${r.username}` : r.uid.slice(0, 8)}</span>
                </td>
                <td className="dm-num">{format(r[field])}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function AccountLookup() {
  const [query, setQuery] = useState('');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [acc, setAcc] = useState(null);

  const submit = async (e) => {
    e.preventDefault();
    setBusy(true);
    setError('');
    setAcc(null);
    try {
      const res = await call('adminAccountLookup', 60000)({ query, reason });
      setAcc(res.data);
    } catch (err) {
      setError(err?.message || 'Lookup failed.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="wa-card">
      <h4>Look up an account</h4>
      <p className="wa-muted">Every lookup is saved with your name and reason.</p>
      <form className="dm-lookup" onSubmit={submit}>
        <input className="cms-input" required placeholder="Username, email or account ID" value={query} onChange={(e) => setQuery(e.target.value)} />
        <input className="cms-input" required minLength={5} placeholder="Why? (e.g. payout question, ticket #123)" value={reason} onChange={(e) => setReason(e.target.value)} />
        <button className="btn-primary" type="submit" disabled={busy}>{busy ? 'Looking…' : 'Look up'}</button>
      </form>
      {error && <p className="wa-error">{error}</p>}
      {acc && (
        <div className="dm-account">
          <p>
            <strong>{acc.profile.name || 'No name'}</strong>{' '}
            <span className="wa-muted">@{acc.profile.username || '—'} · {acc.profile.accountType} · {acc.profile.country || 'country unknown'} · joined {when(acc.profile.createdAt)}</span>
            {acc.profile.verified && <span className="wa-tag">Verified</span>}
            {acc.profile.suspended && <span className="wa-tag wa-tag-pink">Suspended</span>}
          </p>
          <div className="dm-tiles">
            <Tile label="Followers" value={n(acc.profile.followers)} />
            <Tile label="Views, 28 days" value={n(acc.last28.views)} />
            <Tile label="Gifts, 28 days" value={usd(acc.last28.giftUsd)} />
            <Tile label="Ready to withdraw" value={usd(acc.wallet.availableUsd)} />
            <Tile label="On hold (7 days)" value={usd(acc.wallet.pendingUsd)} />
            <Tile label="Paid out" value={usd(acc.wallet.withdrawnUsd)} />
          </div>
          <p className="wa-muted">ID check: {acc.kyc} · Coins: {n(acc.wallet.coins)} · ID {acc.uid}</p>
          <h4>Withdrawals</h4>
          {!acc.withdrawals.length ? (
            <p className="wa-muted">None.</p>
          ) : (
            <table className="dm-table">
              <tbody>
                {acc.withdrawals.map((w) => (
                  <tr key={w.id}>
                    <td>{when(w.createdAt)}</td>
                    <td>{w.rail}</td>
                    <td><span className="wa-pill">{w.status}</span></td>
                    <td className="dm-num">{usd(w.amountUsd)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}
    </div>
  );
}

export default function DashboardMoneyAdmin() {
  const [days, setDays] = useState(28);
  const [field, setField] = useState('views');
  const [state, setState] = useState({ loading: true, error: '', data: null });

  const load = useCallback(async () => {
    setState((s) => ({ ...s, loading: true, error: '' }));
    try {
      const res = await call('adminPlatformSummary')({ days });
      setState({ loading: false, error: '', data: res.data });
    } catch (err) {
      setState({ loading: false, error: err?.message || 'Could not load.', data: null });
    }
  }, [days]);

  useEffect(() => {
    load();
  }, [load]);

  const d = state.data;
  return (
    <div className="dm-wrap">
      <div className="dm-head">
        <div>
          <span className="wa-eyebrow">Dashboard &amp; money</span>
          <h2>Platform overview</h2>
          {d && <p className="wa-muted">{d.from} to {d.to} · real data only</p>}
        </div>
        <div className="dm-range">
          {[7, 28, 90].map((x) => (
            <button key={x} type="button" className={`wa-nav-item ${days === x ? 'is-active' : ''}`} onClick={() => setDays(x)}>
              {x} days
            </button>
          ))}
          <button type="button" className="btn-secondary" onClick={load} disabled={state.loading}>Refresh</button>
        </div>
      </div>

      {state.loading && <p className="wa-muted">Adding up the numbers…</p>}
      {state.error && <p className="wa-error">{state.error}</p>}

      {d && (
        <>
          <div className="dm-tiles">
            <Tile label="Views" value={n(d.totals.views)} />
            <Tile label="Watch time" value={hours(d.totals.watchMs)} />
            <Tile label="New accounts" value={d.totals.newAccounts == null ? 'Not available' : n(d.totals.newAccounts)} />
            <Tile label="New posts" value={d.totals.newPosts == null ? 'Not available' : n(d.totals.newPosts)} />
            <Tile label="Creators with views" value={n(d.totals.activeCreators)} />
            <Tile label="New follows" value={n(d.totals.followsGained)} hint={`${n(d.totals.followsLost)} unfollows`} />
            <Tile label="Reactions" value={n(d.totals.likes + d.totals.comments + d.totals.shares)} hint={`${n(d.totals.likes)} likes · ${n(d.totals.comments)} comments · ${n(d.totals.shares)} shares`} />
            <Tile label="Gifts to creators" value={usd(d.totals.giftUsd)} hint={`${n(d.totals.giftDiamonds)} Diamonds`} />
          </div>

          <div className="wa-card">
            <div className="dm-chart-head">
              <h4>Each day</h4>
              <select className="cms-input dm-select" value={field} onChange={(e) => setField(e.target.value)}>
                <option value="views">Views</option>
                <option value="plays">Plays</option>
                <option value="likes">Likes</option>
                <option value="comments">Comments</option>
                <option value="followsGained">New follows</option>
                <option value="giftDiamonds">Gift Diamonds</option>
              </select>
            </div>
            <Bars series={d.series} field={field} />
          </div>

          <div className="dm-grid">
            <div className="wa-card">
              <h4>Money in creator wallets</h4>
              <div className="dm-tiles dm-tiles-2">
                <Tile label="Ready to withdraw" value={usd(d.held.availableUsd)} />
                <Tile label="On hold (7 days)" value={usd(d.held.pendingUsd)} />
                <Tile label="Locked for payouts" value={usd(d.held.lockedUsd)} />
                <Tile label="Paid out, all time" value={usd(d.held.withdrawnUsd)} />
              </div>
              <p className="wa-muted">{n(d.held.wallets)} wallets counted.</p>
            </div>
            <div className="wa-card">
              <h4>Withdrawals in this period</h4>
              {!Object.keys(d.withdrawals.byStatus).length ? (
                <p className="wa-muted">None yet.</p>
              ) : (
                <table className="dm-table">
                  <tbody>
                    {Object.entries(d.withdrawals.byStatus).map(([s, v]) => (
                      <tr key={s}>
                        <td><span className="wa-pill">{s}</span></td>
                        <td>{n(v.count)}</td>
                        <td className="dm-num">{usd(v.usd)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </div>
          </div>

          <div className="wa-card">
            <h4>Withdrawals waiting ({d.withdrawals.waiting.length})</h4>
            {!d.withdrawals.waiting.length ? (
              <p className="wa-muted">Nothing waiting.</p>
            ) : (
              <table className="dm-table">
                <thead>
                  <tr><th>Asked</th><th>Account</th><th>Way</th><th>Status</th><th className="dm-num">Amount</th></tr>
                </thead>
                <tbody>
                  {d.withdrawals.waiting.map((w) => (
                    <tr key={w.id}>
                      <td>{when(w.createdAt)}</td>
                      <td className="wa-muted">{w.uid.slice(0, 10)}…</td>
                      <td>{w.rail} {w.country}</td>
                      <td><span className={`wa-pill ${w.review ? 'wa-pill-urgent' : ''}`}>{w.review ? 'needs review' : w.status}</span></td>
                      <td className="dm-num">{usd(w.amountUsd)}{w.currency && w.currency !== 'USD' ? ` · ${w.currency} ${n(w.localAmount)}` : ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          <div className="dm-grid">
            <TopList title="Top creators by views" rows={d.topByViews} field="views" format={n} />
            <TopList title="Top creators by gifts" rows={d.topByGifts} field="giftDiamonds" format={(v) => usd(v * 0.01)} />
          </div>
        </>
      )}

      <AccountLookup />
    </div>
  );
}
