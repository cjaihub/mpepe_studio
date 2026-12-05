import React, { useMemo, useState } from 'react';
import { COIN_PACKS, fromMinor, money, usePublicConfig, webCoins } from './siteClient';

/** oneova.site/coins — what coins are for, and the packs with the web bonus. */
export default function CoinsPage() {
  const cfg = usePublicConfig('web_coins');
  const bonus = Number.isFinite(cfg?.bonusPct) ? cfg.bonusPct : 10;
  const currencies = useMemo(() => Object.keys(cfg?.prices ?? {}).sort(), [cfg]);
  const [cur, setCur] = useState('');
  const currency = cur || (currencies.includes('KES') ? 'KES' : currencies[0] || '');
  const open = cfg?.enabled === true && !!currency;
  const packs = Object.keys(COIN_PACKS).filter((id) => !open || cfg.prices[currency]?.[id]);

  return (
    <section className="ws-page">
      <header className="ws-head">
        <h1>Coins</h1>
        <p>Coins are how you send gifts to creators during lives and on their clips. Creators turn the gifts they receive into money they can withdraw.</p>
        {bonus > 0 && <p className="ws-badge">+{bonus}% extra coins when you buy on oneova.site</p>}
        {currencies.length > 1 && (
          <div className="ws-controls">
            <label className="ws-select">
              <span>Currency</span>
              <select id="coins-currency" value={currency} onChange={(e) => setCur(e.target.value)}>
                {currencies.map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
          </div>
        )}
      </header>

      <div className="ws-packs">
        {packs.map((id) => {
          const minor = open ? cfg.prices[currency][id] : null;
          const coins = webCoins(id, bonus);
          return (
            <a key={id} className="ws-pack" href={`/account?pack=${id}#coins`}>
              <span className="ws-coin" aria-hidden="true" />
              <strong>{coins.toLocaleString('en')}</strong>
              <span className="ws-muted">coins{coins > COIN_PACKS[id] ? ` (${COIN_PACKS[id].toLocaleString('en')} + ${(coins - COIN_PACKS[id]).toLocaleString('en')} extra)` : ''}</span>
              <span className="ws-pack-price">{minor ? money(fromMinor(minor, currency), currency) : 'Price after sign in'}</span>
            </a>
          );
        })}
      </div>
      {!open && <p className="ws-muted ws-center">Buying coins on the website is opening soon. You can always buy them in the app.</p>}

      <div className="ws-notes">
        <div>
          <h3>How it works</h3>
          <p>Sign in with your Oneova account, pick a pack, and pay with M-Pesa, mobile money or card. The coins show up in the app as soon as the payment is confirmed.</p>
        </div>
        <div>
          <h3>Who can buy</h3>
          <p>Coins are for people 18 and over. Your birthday in the app decides it. There is a daily limit to keep accounts safe.</p>
        </div>
        <div>
          <h3>Refunds</h3>
          <p>If a payment is refunded, the coins from it come back out of your balance. Coins you already gifted are taken from your next purchase.</p>
        </div>
      </div>
    </section>
  );
}
