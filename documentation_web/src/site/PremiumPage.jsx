import React, { useMemo, useState } from 'react';
import { PLANS, fromMinor, money, usePublicConfig } from './siteClient';

/** oneova.site/premium — the four plans side by side, with web prices when set. */
export default function PremiumPage({ onOpenDownload }) {
  const cfg = usePublicConfig('web_premium');
  const currencies = useMemo(() => Object.keys(cfg?.prices ?? {}).sort(), [cfg]);
  const [cur, setCur] = useState('');
  const currency = cur || (currencies.includes('KES') ? 'KES' : currencies[0] || '');
  const [term, setTerm] = useState(1);
  const priced = cfg?.enabled === true && !!currency;
  const price = (plan) => {
    const minor = cfg?.prices?.[currency]?.[`${plan}_${term}`];
    return minor ? money(fromMinor(minor, currency), currency) : null;
  };

  return (
    <section className="ws-page">
      <header className="ws-head">
        <h1>Oneova Premium</h1>
        <p>Pick the plan that fits how you create. Every plan keeps the free basics; paid plans add badges, longer insights, more Ova and tools for shops.</p>
        <div className="ws-controls">
          <div className="ws-seg" role="group" aria-label="Billing">
            <button type="button" className={term === 1 ? 'on' : ''} onClick={() => setTerm(1)}>1 month</button>
            <button type="button" className={term === 12 ? 'on' : ''} onClick={() => setTerm(12)}>12 months</button>
          </div>
          {currencies.length > 1 && (
            <label className="ws-select">
              <span>Currency</span>
              <select id="premium-currency" value={currency} onChange={(e) => setCur(e.target.value)}>
                {currencies.map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
          )}
        </div>
      </header>

      <div className="ws-plans">
        {PLANS.map((p) => {
          const pr = p.id === 'free' ? 'Free' : price(p.id);
          return (
            <article key={p.id} className={`ws-plan ${p.id === 'pro' ? 'is-main' : ''}`}>
              <h2>{p.name}</h2>
              <p className="ws-muted">{p.tagline}</p>
              <div className="ws-price">
                {pr ? <><strong>{pr}</strong>{p.id !== 'free' && <span>/{term === 12 ? '12 months' : 'month'}</span>}</> : <span className="ws-muted">In the app on Google Play</span>}
              </div>
              <ul>{p.perks.map((x) => <li key={x}>{x}</li>)}</ul>
              {p.id === 'free'
                ? <button type="button" className="btn-secondary ws-btn" onClick={onOpenDownload}>Get the app</button>
                : <a className={`ws-btn ${p.id === 'pro' ? 'btn-primary' : 'btn-secondary'}`} href={`/account?plan=${p.id}_${term}#premium`}>{priced && pr ? `Get ${p.name}` : 'Sign in to see your price'}</a>}
            </article>
          );
        })}
      </div>

      <div className="ws-notes">
        <div>
          <h3>Paying on the website</h3>
          <p>Pay with M-Pesa, mobile money or card. Web plans are prepaid: they don’t renew by themselves, and we remind you 3 days before the end. Buying the same plan again adds the time to the end.</p>
        </div>
        <div>
          <h3>Already subscribed in the app?</h3>
          <p>Google Play plans renew automatically and are managed in Google Play. If you have both, the one that lasts longer counts, so check before you pay twice.</p>
        </div>
        <div>
          <h3>Who you pay</h3>
          <p>Payments go through our payment partners; Oneova never sees your card number or PIN. Every payment has a receipt in My account.</p>
        </div>
      </div>
    </section>
  );
}
