import { useEffect, useState } from 'react';
import { getApp } from 'firebase/app';
import { doc, getDoc, onSnapshot } from 'firebase/firestore';
import {
  onAuthStateChanged, signInWithPopup, GoogleAuthProvider, signInWithEmailAndPassword,
  RecaptchaVerifier, signInWithPhoneNumber, signOut,
} from 'firebase/auth';
import { getFunctions, httpsCallable } from 'firebase/functions';
import { cmsAuth, cmsDb } from '../services/platformCmsClient';

/** Pages of the public site. Hosting sends every path to index.html. */
export const PAGES = {
  '/': 'home',
  '/features': 'features',
  '/premium': 'premium',
  '/coins': 'coins',
  '/account': 'account',
  '/help': 'help',
  '/guide': 'help',
  '/desktop': 'desktop',
  '/download': 'desktop',
  '/company': 'company',
  '/about': 'company',
};

export function pageFromPath(path = window.location.pathname) {
  const p = path.toLowerCase().replace(/\/+$/, '') || '/';
  return PAGES[p] ?? 'home';
}

export const call = (name, data = {}, timeout = 60000) =>
  httpsCallable(getFunctions(getApp()), name, { timeout })(data).then((r) => r.data);

/** Signed-in Oneova account (same account as the app). */
export function useAccount() {
  const [state, setState] = useState({ user: null, loading: true });
  useEffect(() => onAuthStateChanged(cmsAuth, (u) => setState({ user: u && !u.isAnonymous ? u : null, loading: false })), []);
  return state;
}

export const signInGoogle = () => signInWithPopup(cmsAuth, new GoogleAuthProvider());
export const signInEmail = (email, password) => signInWithEmailAndPassword(cmsAuth, email, password);
export const signOutSite = () => signOut(cmsAuth);

let verifier = null;
/** Sends a code by SMS. Returns the confirmation to finish with `.confirm(code)`. */
export async function startPhoneSignIn(phone, buttonId) {
  if (!verifier) verifier = new RecaptchaVerifier(cmsAuth, buttonId, { size: 'invisible' });
  return signInWithPhoneNumber(cmsAuth, phone, verifier);
}

/** Live public settings doc (web coin / Premium prices). */
export function usePublicConfig(id) {
  const [data, setData] = useState(undefined);
  useEffect(() => {
    getDoc(doc(cmsDb, 'app_config', id)).then((s) => setData(s.exists() ? s.data() : null)).catch(() => setData(null));
  }, [id]);
  return data;
}

/** Follows one payment until it settles. */
export function watchIntent(id, onChange) {
  return onSnapshot(doc(cmsDb, 'pay_intents', id), (s) => s.exists() && onChange({ id, ...s.data() }), () => {});
}

export const money = (amount, currency) => {
  try {
    return new Intl.NumberFormat('en', { style: 'currency', currency, maximumFractionDigits: 2 }).format(amount);
  } catch {
    return `${currency} ${Number(amount).toLocaleString('en')}`;
  }
};

export const dateText = (ms) => (ms ? new Date(ms).toLocaleDateString('en', { day: 'numeric', month: 'short', year: 'numeric' }) : '');

/** Plans and perks, same as the app's Plans screen (lib/.../plans_screen.dart). */
export const PLANS = [
  { id: 'free', name: 'Free', tagline: 'Everything you need to start', perks: ['Post clips, go live, chat and call', 'Receive gifts and withdraw earnings', 'Basic insights for 28 days'] },
  { id: 'plus', name: 'Plus', tagline: 'For people who create every week', perks: ['Plus badge on your profile', '2× daily Ova AI requests', 'Insights for 90 days', 'Priority support'] },
  { id: 'pro', name: 'Pro', tagline: 'For creators growing an audience', perks: ['Everything in Plus', 'Pro badge and 5× Ova AI requests', 'Per-clip insights with tips', 'Early access to new Studio effects'] },
  { id: 'biz', name: 'Biz', tagline: 'For shops and brands on Oneova Biz', perks: ['Everything in Pro', 'Verified business badge', 'Biz storefront tools and order insights', 'Team access for your shop'] },
];

/** Coins per pack, same packs as Google Play (functions/src/coins/packs.ts). */
export const COIN_PACKS = { coins_10: 10, coins_70: 70, coins_350: 350, coins_700: 720, coins_1400: 1470, coins_3500: 3750, coins_7000: 7700, coins_17500: 19600 };
export const webCoins = (packId, bonusPct = 10) => {
  const base = COIN_PACKS[packId] ?? 0;
  return base + Math.floor((base * Math.max(0, Math.min(50, bonusPct))) / 100);
};

/** Minor units → amount, same exponents as the server (functions/src/payments/provider.ts). */
const ZERO_DECIMAL = new Set(['UGX', 'RWF', 'XAF', 'XOF', 'BIF', 'GNF', 'KMF', 'DJF', 'JPY', 'KRW', 'VND', 'CLP', 'PYG']);
export const exponentOf = (currency) => (ZERO_DECIMAL.has(String(currency).toUpperCase()) ? 0 : 2);
export const fromMinor = (minor, currency) => Number(minor) / 10 ** exponentOf(currency);
export const toMinorUnits = (amount, currency) => Math.round(Number(amount) * 10 ** exponentOf(currency));
