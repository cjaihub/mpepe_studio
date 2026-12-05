import React, { useEffect, useState } from 'react';
import {
  call, dateText, money, signInEmail, signInGoogle, signOutSite, startPhoneSignIn, useAccount, watchIntent,
} from './siteClient';

const TABS = [
  { id: 'coins', label: 'Buy coins' },
  { id: 'premium', label: 'Premium' },
  { id: 'receipts', label: 'Receipts' },
];
const PLAN_NAME = { free: 'Free', plus: 'Plus', pro: 'Pro', biz: 'Biz' };
const errText = (e) => String(e?.message || 'Something went wrong. Try again.').replace(/^Firebase: /, '').replace(/\s*\(.*\)\.?$/, '');

/** oneova.site/account — sign in with the Oneova account, buy coins and Premium, see receipts. */
export default function AccountPage() {
  const { user, loading } = useAccount();
  const [tab, setTab] = useState(() => (TABS.some((t) => `#${t.id}` === window.location.hash) ? window.location.hash.slice(1) : 'coins'));
  useEffect(() => {
    const on = () => TABS.some((t) => `#${t.id}` === window.location.hash) && setTab(window.location.hash.slice(1));
    window.addEventListener('hashchange', on);
    return () => window.removeEventListener('hashchange', on);
  }, []);
  const params = new URLSearchParams(window.location.search);
  const returned = params.get('intent');

  if (loading) return <section className="ws-page"><p className="ws-muted">Loading…</p></section>;
  if (!user) return <SignIn />;

  return (
    <section className="ws-page">
      <header className="ws-acc-head">
        <div>
          <h1>My account</h1>
          <p className="ws-muted">Signed in as {user.displayName || user.email || user.phoneNumber}. Same account as the Oneova app.</p>
        </div>
        <button type="button" className="btn-secondary" onClick={signOutSite}>Sign out</button>
      </header>
      {returned && <PaymentStatus id={returned} />}
      <nav className="ws-tabs" aria-label="Account">
        {TABS.map((t) => (
          <a key={t.id} href={`#${t.id}`} className={tab === t.id ? 'on' : ''} aria-current={tab === t.id ? 'page' : undefined}>{t.label}</a>
        ))}
      </nav>
      {tab === 'coins' && <BuyCoins preselect={params.get('pack')} />}
      {tab === 'premium' && <BuyPremium preselect={params.get('plan')} />}
      {tab === 'receipts' && <Receipts />}
    </section>
  );
}

function SignIn() {
  const [mode, setMode] = useState('phone');
  const [phone, setPhone] = useState('+254');
  const [code, setCode] = useState('');
  const [confirm, setConfirm] = useState(null);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const run = async (fn) => {
    setBusy(true);
    setError('');
    try { await fn(); } catch (e) { setError(errText(e)); } finally { setBusy(false); }
  };
  return (
    <section className="ws-page ws-narrow">
      <h1>Sign in</h1>
      <p className="ws-muted">Use the same account you use in the Oneova app. New here? Create your account in the app first.</p>
      <div className="ws-card">
        <button type="button" className="btn-primary ws-wide" disabled={busy} onClick={() => run(signInGoogle)}>Continue with Google</button>
        <div className="ws-seg ws-wide" role="group" aria-label="Other ways">
          <button type="button" className={mode === 'phone' ? 'on' : ''} onClick={() => setMode('phone')}>Phone</button>
          <button type="button" className={mode === 'email' ? 'on' : ''} onClick={() => setMode('email')}>Email</button>
        </div>
        {mode === 'phone' ? (
          confirm ? (
            <form onSubmit={(e) => { e.preventDefault(); run(() => confirm.confirm(code.trim())); }}>
              <label className="ws-field"><span>Code from SMS</span>
                <input id="sms-code" inputMode="numeric" autoComplete="one-time-code" value={code} onChange={(e) => setCode(e.target.value)} />
              </label>
              <button type="submit" className="btn-primary ws-wide" disabled={busy || code.trim().length < 6}>Sign in</button>
            </form>
          ) : (
            <form onSubmit={(e) => { e.preventDefault(); run(async () => setConfirm(await startPhoneSignIn(phone.replace(/\s+/g, ''), 'phone-send'))); }}>
              <label className="ws-field"><span>Phone number with country code</span>
                <input id="phone" type="tel" autoComplete="tel" value={phone} onChange={(e) => setPhone(e.target.value)} />
              </label>
              <button id="phone-send" type="submit" className="btn-secondary ws-wide" disabled={busy || phone.replace(/\D/g, '').length < 9}>Send code</button>
            </form>
          )
        ) : (
          <form onSubmit={(e) => { e.preventDefault(); run(() => signInEmail(email.trim(), password)); }}>
            <label className="ws-field"><span>Email</span><input id="email" type="email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
            <label className="ws-field"><span>Password</span><input id="password" type="password" autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} /></label>
            <button type="submit" className="btn-secondary ws-wide" disabled={busy || !email || !password}>Sign in</button>
          </form>
        )}
        {error && <p className="ws-error" role="alert">{error}</p>}
      </div>
    </section>
  );
}

function useCall(name) {
  const [state, setState] = useState({ data: null, error: '', loading: true });
  const load = () => {
    setState((s) => ({ ...s, loading: true }));
    call(name).then((data) => setState({ data, error: '', loading: false })).catch((e) => setState({ data: null, error: errText(e), loading: false }));
  };
  useEffect(load, [name]);
  return { ...state, reload: load };
}

function AgeNote({ age }) {
  if (age === 'needs_birthday') return <p className="ws-warn">Add your birthday in the Oneova app first (Settings → Account). It decides what you can buy.</p>;
  if (age === 'not_allowed') return <p className="ws-warn">Buying coins and Premium is for people 18 and over.</p>;
  return null;
}

function BuyCoins({ preselect }) {
  const { data, error, loading, reload } = useCall('webCoinShop');
  const [pick, setPick] = useState(null);
  useEffect(() => {
    if (data?.packs?.length && !pick) setPick(data.packs.find((p) => p.packId === preselect) ?? data.packs[1] ?? data.packs[0]);
  }, [data]); // eslint-disable-line react-hooks/exhaustive-deps
  if (loading) return <p className="ws-muted">Loading packs…</p>;
  if (error) return <p className="ws-error">{error}</p>;
  return (
    <div className="ws-buy">
      <div>
        <p className="ws-balance"><strong>{data.balanceCoins.toLocaleString('en')}</strong> coins in your wallet</p>
        <AgeNote age={data.age} />
        {!data.open ? (
          <p className="ws-muted">Buying coins on the website isn’t open in {data.countryName || data.country} yet. You can buy them in the app.</p>
        ) : (
          <div className="ws-packs ws-packs-pick" role="radiogroup" aria-label="Coin packs">
            {data.packs.map((p) => (
              <button key={p.packId} type="button" role="radio" aria-checked={pick?.packId === p.packId}
                className={`ws-pack ${pick?.packId === p.packId ? 'on' : ''}`} onClick={() => setPick(p)}>
                <span className="ws-coin" aria-hidden="true" />
                <strong>{p.coins.toLocaleString('en')}</strong>
                <span className="ws-muted">coins{p.coins > p.baseCoins ? `, ${(p.coins - p.baseCoins).toLocaleString('en')} extra` : ''}</span>
                <span className="ws-pack-price">{money(p.amount, data.currency)}</span>
              </button>
            ))}
          </div>
        )}
      </div>
      {data.open && data.age === 'ok' && pick && (
        <PaySheet
          key={pick.packId}
          title={`${pick.coins.toLocaleString('en')} coins`}
          price={money(pick.amount, data.currency)}
          methods={data.methods}
          request={{ purpose: 'coins', refId: pick.packId }}
          seller={data.seller}
          onDone={reload}
        />
      )}
    </div>
  );
}

function BuyPremium({ preselect }) {
  const { data, error, loading, reload } = useCall('webPremiumShop');
  const [pick, setPick] = useState(null);
  useEffect(() => {
    if (data?.options?.length && !pick) setPick(data.options.find((o) => o.id === preselect) ?? data.options.find((o) => o.id === 'pro_1') ?? data.options[0]);
  }, [data]); // eslint-disable-line react-hooks/exhaustive-deps
  if (loading) return <p className="ws-muted">Loading plans…</p>;
  if (error) return <p className="ws-error">{error}</p>;
  const cur = data.current;
  const webRunning = data.web && data.web.expiresAtMs > Date.now();
  const blocked = pick && webRunning && data.web.plan !== pick.plan;
  return (
    <div className="ws-buy">
      <div>
        <p className="ws-balance">
          {cur.active ? <>You have <strong>{PLAN_NAME[cur.plan]}</strong> until {dateText(cur.expiresAtMs)}{cur.source === 'play' ? ' (Google Play)' : ''}.</> : <>You’re on the <strong>Free</strong> plan.</>}
        </p>
        <AgeNote age={data.age} />
        {data.play?.autoRenewing && <p className="ws-warn">You already pay for {PLAN_NAME[data.play.plan]} in Google Play and it renews by itself. Cancel it there first if you want to pay here instead.</p>}
        {!data.open ? (
          <p className="ws-muted">Premium on the website isn’t open in your country yet. You can get it in the app.</p>
        ) : (
          <div className="ws-options" role="radiogroup" aria-label="Plans">
            {data.options.map((o) => (
              <button key={o.id} type="button" role="radio" aria-checked={pick?.id === o.id}
                className={`ws-option ${pick?.id === o.id ? 'on' : ''}`} onClick={() => setPick(o)}>
                <strong>{PLAN_NAME[o.plan]}</strong>
                <span className="ws-muted">{o.months === 12 ? '12 months' : '1 month'}</span>
                <span className="ws-pack-price">{money(o.amount, data.currency)}</span>
              </button>
            ))}
          </div>
        )}
      </div>
      {data.open && data.age === 'ok' && pick && (blocked ? (
        <p className="ws-warn">Your web {PLAN_NAME[data.web.plan]} runs until {dateText(data.web.expiresAtMs)}. Add more {PLAN_NAME[data.web.plan]} time, or pick {PLAN_NAME[pick.plan]} after it ends.</p>
      ) : (
        <PaySheet
          key={pick.id}
          title={`${PLAN_NAME[pick.plan]}, ${pick.months === 12 ? '12 months' : '1 month'}`}
          note={webRunning ? `Added after your current time ends (${dateText(data.web.expiresAtMs)}).` : 'Starts as soon as you pay. Doesn’t renew by itself.'}
          price={money(pick.amount, data.currency)}
          methods={data.methods}
          request={{ purpose: 'premium', refId: pick.id }}
          onDone={reload}
        />
      ))}
    </div>
  );
}

function PaySheet({ title, note, price, methods, request, seller, onDone }) {
  const [methodId, setMethodId] = useState(methods[0]?.id ?? '');
  const method = methods.find((m) => m.id === methodId);
  const [phone, setPhone] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [intent, setIntent] = useState(null);
  const pay = async () => {
    setBusy(true);
    setError('');
    try {
      const r = await call('payCreate', { ...request, methodId, msisdn: method?.needsPhone ? phone : undefined, from: 'web' });
      if (r.redirectUrl) { window.location.assign(r.redirectUrl); return; }
      setIntent(r);
    } catch (e) {
      setError(errText(e));
    } finally {
      setBusy(false);
    }
  };
  if (intent) return <PaymentStatus id={intent.intentId} onSettled={onDone} />;
  return (
    <aside className="ws-card ws-pay">
      <h3>{title}</h3>
      <p className="ws-pay-price">{price}</p>
      {note && <p className="ws-muted">{note}</p>}
      {!methods.length ? <p className="ws-muted">No way to pay is open in your country yet.</p> : (
        <>
          <label className="ws-field"><span>Pay with</span>
            <select id="pay-method" value={methodId} onChange={(e) => setMethodId(e.target.value)}>
              {methods.map((m) => <option key={m.id} value={m.id}>{m.label}</option>)}
            </select>
          </label>
          {method?.needsPhone && (
            <label className="ws-field"><span>{method.label} number</span>
              <input id="pay-phone" type="tel" autoComplete="tel" placeholder={method.dial ? `+${method.dial}…` : ''} value={phone} onChange={(e) => setPhone(e.target.value)} />
            </label>
          )}
          <button type="button" className="btn-primary ws-wide" disabled={busy || (method?.needsPhone && phone.replace(/\D/g, '').length < 9)} onClick={pay}>
            {busy ? 'Starting…' : `Pay ${price}`}
          </button>
          <p className="ws-small">{method?.needsPhone ? 'You’ll get a prompt on your phone to approve.' : 'You’ll go to our payment partner’s secure page.'} Oneova never sees your PIN or card number.{seller ? ` Seller: ${seller}.` : ''}</p>
        </>
      )}
      {error && <p className="ws-error" role="alert">{error}</p>}
    </aside>
  );
}

function PaymentStatus({ id, onSettled }) {
  const [i, setI] = useState(null);
  useEffect(() => watchIntent(id, setI), [id]);
  useEffect(() => {
    if (!i || !['created', 'pending_payer'].includes(i.status)) return undefined;
    const t = setInterval(() => call('payStatus', { intentId: id }).catch(() => {}), 6000);
    return () => clearInterval(t);
  }, [id, i?.status]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { if (i?.status === 'succeeded') onSettled?.(); }, [i?.status]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!i) return <div className="ws-card ws-status"><p className="ws-muted">Checking your payment…</p></div>;
  const what = i.purpose === 'coins' ? `${Number(i.coins ?? 0).toLocaleString('en')} coins` : 'Your plan';
  const s = i.status;
  return (
    <div className={`ws-card ws-status is-${s}`} role="status">
      {s === 'succeeded' && <><h3>Payment received</h3><p>{what} {i.purpose === 'coins' ? 'are in your wallet.' : 'is on. Open the app to use it.'}</p></>}
      {(s === 'created' || s === 'pending_payer') && <><h3>Waiting for your approval</h3><p>Approve the payment on your phone. This updates by itself.</p></>}
      {s === 'review' && <><h3>We’re checking this payment</h3><p>Something didn’t match. Our team will sort it out and let you know.</p></>}
      {(s === 'failed' || s === 'cancelled' || s === 'expired') && <><h3>Payment didn’t go through</h3><p>{i.failureReason || 'Nothing was charged. You can try again.'}</p></>}
      {s === 'refunded' && <><h3>Refunded</h3><p>This payment was sent back.</p></>}
    </div>
  );
}

function Receipts() {
  const { data, error, loading } = useCall('webReceipts');
  const [open, setOpen] = useState(null);
  if (loading) return <p className="ws-muted">Loading receipts…</p>;
  if (error) return <p className="ws-error">{error}</p>;
  if (!data.receipts.length) return <p className="ws-muted">No payments on the website yet.</p>;
  const r = data.receipts.find((x) => x.id === open);
  return (
    <div className="ws-receipts">
      <div className="ws-scroll">
        <table className="ws-table">
          <thead><tr><th>Date</th><th>What</th><th>Paid with</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
          <tbody>
            {data.receipts.map((x) => (
              <tr key={x.id}>
                <td>{dateText(x.paidAtMs)}</td>
                <td>{x.what}</td>
                <td>{x.method || ''}</td>
                <td className="num">{money(x.amount, x.currency)}</td>
                <td>{x.status === 'succeeded' ? 'Paid' : x.status === 'refunded' ? 'Refunded' : 'Being checked'}</td>
                <td><button type="button" className="wa-link" onClick={() => setOpen(x.id)}>View</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {r && (
        <div className="ws-card ws-receipt" id="receipt">
          <h3>Receipt</h3>
          <dl>
            <dt>Seller</dt><dd>{data.seller}</dd>
            <dt>Date</dt><dd>{dateText(r.paidAtMs)}</dd>
            <dt>Item</dt><dd>{r.what}</dd>
            <dt>Paid with</dt><dd>{r.method || '—'}</dd>
            <dt>Amount</dt><dd>{money(r.amount, r.currency)}</dd>
            <dt>Status</dt><dd>{r.status === 'succeeded' ? 'Paid' : r.status === 'refunded' ? 'Refunded' : 'Being checked'}</dd>
            <dt>Reference</dt><dd><code>{r.id}</code></dd>
          </dl>
          <div className="ws-row">
            <button type="button" className="btn-secondary" onClick={() => window.print()}>Print or save as PDF</button>
            <button type="button" className="wa-link" onClick={() => setOpen(null)}>Close</button>
          </div>
        </div>
      )}
    </div>
  );
}
