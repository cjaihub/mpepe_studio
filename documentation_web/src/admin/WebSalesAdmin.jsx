import React, { useEffect, useMemo, useState } from 'react';
import { doc, onSnapshot, setDoc, serverTimestamp } from 'firebase/firestore';
import { cmsDb, cmsAuth } from '../services/platformCmsClient';
import { COIN_PACKS, fromMinor, toMinorUnits, webCoins } from '../site/siteClient';
import './dashboardMoney.css';

/**
 * Prices for buying on oneova.site: coin packs (`app_config/web_coins`) and
 * prepaid Premium (`app_config/web_premium`). Amounts are typed in normal money
 * (e.g. 150 for KES 150) and stored in minor units. The server re-checks every value.
 */
const PLAN_IDS = ['plus_1', 'plus_12', 'pro_1', 'pro_12', 'biz_1', 'biz_12'];
const PLAN_LABEL = { plus_1: 'Plus, 1 month', plus_12: 'Plus, 12 months', pro_1: 'Pro, 1 month', pro_12: 'Pro, 12 months', biz_1: 'Biz, 1 month', biz_12: 'Biz, 12 months' };
const DEFAULT_SELLER = 'Oneova, by Aboul Tuyizere';

function useConfig(id, empty) {
  const [live, setLive] = useState(undefined);
  const [draft, setDraft] = useState(null);
  useEffect(() => onSnapshot(doc(cmsDb, 'app_config', id), (s) => {
    const d = s.exists() ? s.data() : null;
    setLive(d);
    setDraft((x) => x ?? structuredClone(d ?? empty));
  }, () => { setLive(null); setDraft((x) => x ?? structuredClone(empty)); }), [id]); // eslint-disable-line react-hooks/exhaustive-deps
  return [live, draft, setDraft];
}

/** Text field for one price: shows normal money, stores minor units. */
function Price({ currency, value, onChange }) {
  const [text, setText] = useState(value ? String(fromMinor(value, currency)) : '');
  return (
    <input className="cms-input ws-price-in" inputMode="decimal" value={text} placeholder="Not sold"
      onChange={(e) => {
        setText(e.target.value);
        const n = Number(e.target.value.replace(/,/g, ''));
        onChange(e.target.value.trim() && Number.isFinite(n) && n > 0 ? toMinorUnits(n, currency) : null);
      }} />
  );
}

function Currencies({ list, onAdd, onRemove }) {
  const [c, setC] = useState('');
  return (
    <div className="dm-range">
      {list.map((x) => (
        <span key={x} className="po-tag">{x}<button type="button" aria-label={`Remove ${x}`} onClick={() => onRemove(x)}>×</button></span>
      ))}
      <input className="cms-input po-num" maxLength={3} placeholder="KES" value={c} onChange={(e) => setC(e.target.value.toUpperCase().replace(/[^A-Z]/g, ''))} />
      <button type="button" className="btn-secondary" disabled={c.length !== 3 || list.includes(c)} onClick={() => { onAdd(c); setC(''); }}>Add currency</button>
    </div>
  );
}

const setPrice = (prices, cur, id, minor) => {
  const row = { ...(prices[cur] ?? {}) };
  if (minor) row[id] = minor; else delete row[id];
  return { ...prices, [cur]: row };
};
const tidy = (prices) => Object.fromEntries(Object.entries(prices).filter(([, row]) => Object.keys(row).length));

export default function WebSalesAdmin() {
  const [coinsLive, coins, setCoins] = useConfig('web_coins', { enabled: false, bonusPct: 10, seller: DEFAULT_SELLER, prices: {}, dailyLimitMinor: {} });
  const [premLive, prem, setPrem] = useConfig('web_premium', { enabled: false, prices: {} });
  const [currencies, setCurrencies] = useState(null);
  const [saving, setSaving] = useState('');
  const [msg, setMsg] = useState('');
  const [error, setError] = useState('');

  useEffect(() => {
    if (!coins || !prem || currencies) return;
    const all = new Set([...Object.keys(coins.prices ?? {}), ...Object.keys(prem.prices ?? {}), ...Object.keys(coins.dailyLimitMinor ?? {})]);
    setCurrencies(all.size ? [...all].sort() : ['KES']);
  }, [coins, prem, currencies]);

  const coinsDirty = useMemo(() => coins && JSON.stringify({ ...coins, updatedAt: 0, updatedBy: 0 }) !== JSON.stringify({ ...(coinsLive ?? {}), updatedAt: 0, updatedBy: 0 }), [coins, coinsLive]);
  const premDirty = useMemo(() => prem && JSON.stringify({ ...prem, updatedAt: 0, updatedBy: 0 }) !== JSON.stringify({ ...(premLive ?? {}), updatedAt: 0, updatedBy: 0 }), [prem, premLive]);

  if (!coins || !prem || !currencies) return <p className="wa-muted">Loading prices…</p>;

  const save = async (which) => {
    setSaving(which);
    setError('');
    setMsg('');
    try {
      const by = cmsAuth.currentUser?.uid ?? '';
      if (which === 'coins') {
        await setDoc(doc(cmsDb, 'app_config', 'web_coins'), {
          enabled: coins.enabled === true,
          bonusPct: Math.min(50, Math.max(0, Math.floor(Number(coins.bonusPct) || 0))),
          seller: String(coins.seller || DEFAULT_SELLER).trim().slice(0, 80),
          prices: tidy(coins.prices ?? {}),
          dailyLimitMinor: Object.fromEntries(Object.entries(coins.dailyLimitMinor ?? {}).filter(([, v]) => v > 0)),
          updatedAt: serverTimestamp(), updatedBy: by,
        });
      } else {
        await setDoc(doc(cmsDb, 'app_config', 'web_premium'), {
          enabled: prem.enabled === true, prices: tidy(prem.prices ?? {}), updatedAt: serverTimestamp(), updatedBy: by,
        });
      }
      setMsg(`Saved. The website uses the new ${which === 'coins' ? 'coin' : 'Premium'} prices now.`);
    } catch (e) {
      setError(e?.message || 'Could not save.');
    } finally {
      setSaving('');
    }
  };

  const addCur = (c) => setCurrencies((l) => [...l, c].sort());
  const removeCur = (c) => {
    setCurrencies((l) => l.filter((x) => x !== c));
    setCoins((d) => { const p = { ...d.prices }; delete p[c]; const l = { ...d.dailyLimitMinor }; delete l[c]; return { ...d, prices: p, dailyLimitMinor: l }; });
    setPrem((d) => { const p = { ...d.prices }; delete p[c]; return { ...d, prices: p }; });
  };

  return (
    <div className="dm-wrap">
      <div className="dm-head">
        <div>
          <span className="wa-eyebrow">Money</span>
          <h2>Website prices</h2>
          <p className="wa-muted">What people pay on oneova.site/account. Leave a price empty to not sell it in that currency. Only countries open for real money can buy.</p>
        </div>
        <Currencies list={currencies} onAdd={addCur} onRemove={removeCur} />
      </div>
      {msg && <p className="wa-muted">{msg}</p>}
      {error && <p className="wa-error">{error}</p>}

      <div className="wa-card">
        <div className="dm-chart-head">
          <h4>Coins</h4>
          <div className="dm-range">
            {coinsDirty && <span className="wa-tag wa-tag-pink">Unsaved</span>}
            <button type="button" className="btn-primary" disabled={!coinsDirty || !!saving} onClick={() => save('coins')}>{saving === 'coins' ? 'Saving…' : 'Save coin prices'}</button>
          </div>
        </div>
        <label className="po-row"><span>Sell coins on the website</span>
          <input type="checkbox" checked={coins.enabled === true} onChange={(e) => setCoins((d) => ({ ...d, enabled: e.target.checked }))} /></label>
        <label className="po-row"><span>Extra coins on the website (%)</span>
          <input className="cms-input po-num" type="number" min={0} max={50} value={coins.bonusPct ?? 10} onChange={(e) => setCoins((d) => ({ ...d, bonusPct: Number(e.target.value) }))} /></label>
        <label className="po-row"><span>Seller name on receipts</span>
          <input className="cms-input" maxLength={80} value={coins.seller ?? ''} onChange={(e) => setCoins((d) => ({ ...d, seller: e.target.value }))} /></label>
        <div className="ws-scroll">
          <table className="dm-table">
            <thead><tr><th>Pack</th><th className="dm-num">Coins on web</th>{currencies.map((c) => <th key={c}>{c}</th>)}</tr></thead>
            <tbody>
              {Object.keys(COIN_PACKS).map((id) => (
                <tr key={id}>
                  <td>{COIN_PACKS[id].toLocaleString('en')}</td>
                  <td className="dm-num">{webCoins(id, coins.bonusPct ?? 10).toLocaleString('en')}</td>
                  {currencies.map((c) => (
                    <td key={c}><Price currency={c} value={coins.prices?.[c]?.[id]} onChange={(v) => setCoins((d) => ({ ...d, prices: setPrice(d.prices ?? {}, c, id, v) }))} /></td>
                  ))}
                </tr>
              ))}
              <tr>
                <td colSpan={2}><strong>Daily limit per person</strong></td>
                {currencies.map((c) => (
                  <td key={c}><Price currency={c} value={coins.dailyLimitMinor?.[c]} onChange={(v) => setCoins((d) => {
                    const l = { ...(d.dailyLimitMinor ?? {}) };
                    if (v) l[c] = v; else delete l[c];
                    return { ...d, dailyLimitMinor: l };
                  })} /></td>
                ))}
              </tr>
            </tbody>
          </table>
        </div>
        <p className="wa-muted">A currency with no daily limit sells nothing, to keep accounts safe.</p>
      </div>

      <div className="wa-card">
        <div className="dm-chart-head">
          <h4>Premium (prepaid)</h4>
          <div className="dm-range">
            {premDirty && <span className="wa-tag wa-tag-pink">Unsaved</span>}
            <button type="button" className="btn-primary" disabled={!premDirty || !!saving} onClick={() => save('premium')}>{saving === 'premium' ? 'Saving…' : 'Save Premium prices'}</button>
          </div>
        </div>
        <label className="po-row"><span>Sell Premium on the website</span>
          <input type="checkbox" checked={prem.enabled === true} onChange={(e) => setPrem((d) => ({ ...d, enabled: e.target.checked }))} /></label>
        <div className="ws-scroll">
          <table className="dm-table">
            <thead><tr><th>Plan</th>{currencies.map((c) => <th key={c}>{c}</th>)}</tr></thead>
            <tbody>
              {PLAN_IDS.map((id) => (
                <tr key={id}>
                  <td>{PLAN_LABEL[id]}</td>
                  {currencies.map((c) => (
                    <td key={c}><Price currency={c} value={prem.prices?.[c]?.[id]} onChange={(v) => setPrem((d) => ({ ...d, prices: setPrice(d.prices ?? {}, c, id, v) }))} /></td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="wa-muted">Tip: keep web prices the same as Google Play, so nobody feels they paid more in one place.</p>
      </div>
    </div>
  );
}
