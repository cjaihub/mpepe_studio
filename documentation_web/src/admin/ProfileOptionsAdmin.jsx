import React, { useEffect, useMemo, useState } from 'react';
import { doc, onSnapshot, setDoc, serverTimestamp } from 'firebase/firestore';
import { cmsDb, cmsAuth } from '../services/platformCmsClient';
import { DEFAULT_PROFILE_OPTIONS, ICON_KEYS } from './profileOptionsDefaults';
import './dashboardMoney.css';

/**
 * Admin editor for `app_config/profile_options`: the categories, niches and pronouns
 * people pick in the app's profile editor. Saving updates every phone right away
 * (the app listens live). Until the first save, the app uses its built-in lists,
 * which are what this page starts from.
 */
const slug = (s) => s.toLowerCase().trim().replace(/&/g, 'and').replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40);

function Tags({ values, onChange, placeholder }) {
  const [text, setText] = useState('');
  const add = () => {
    const parts = text.split(',').map((t) => t.trim()).filter(Boolean);
    const next = [...values];
    parts.forEach((p) => {
      if (!next.some((v) => v.toLowerCase() === p.toLowerCase())) next.push(p.slice(0, 40));
    });
    onChange(next);
    setText('');
  };
  return (
    <div className="po-tags">
      {values.map((v) => (
        <span key={v} className="po-tag">
          {v}
          <button type="button" aria-label={`Remove ${v}`} onClick={() => onChange(values.filter((x) => x !== v))}>×</button>
        </span>
      ))}
      <input
        className="po-tag-input"
        value={text}
        placeholder={placeholder}
        onChange={(e) => setText(e.target.value)}
        onKeyDown={(e) => {
          if (e.key === 'Enter' || e.key === ',') {
            e.preventDefault();
            add();
          }
        }}
        onBlur={() => text.trim() && add()}
      />
    </div>
  );
}

export default function ProfileOptionsAdmin() {
  const [live, setLive] = useState(null); // what is saved on the server (null = not created yet)
  const [draft, setDraft] = useState(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);
  const [savedAt, setSavedAt] = useState(null);
  const [query, setQuery] = useState('');
  const [open, setOpen] = useState(null);

  useEffect(
    () =>
      onSnapshot(
        doc(cmsDb, 'app_config', 'profile_options'),
        (snap) => {
          const data = snap.exists() ? snap.data() : null;
          setLive(data);
          setDraft((d) => d ?? structuredClone(data ?? DEFAULT_PROFILE_OPTIONS));
          setLoading(false);
        },
        (err) => {
          setError(err?.message || 'Could not load.');
          setDraft((d) => d ?? structuredClone(DEFAULT_PROFILE_OPTIONS));
          setLoading(false);
        }
      ),
    []
  );

  const dirty = useMemo(() => {
    if (!draft) return false;
    const strip = (o) => JSON.stringify({ ...o, updatedAt: null, updatedBy: null });
    return strip(draft) !== strip(live ?? DEFAULT_PROFILE_OPTIONS) || !live;
  }, [draft, live]);

  if (loading || !draft) return <p className="wa-muted">Loading the lists…</p>;

  const cats = [...draft.categories].sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
  const q = query.trim().toLowerCase();
  const shown = cats.filter((c) => !q || c.label.toLowerCase().includes(q) || (c.niches || []).some((n) => n.toLowerCase().includes(q)));

  const setCat = (id, patch) =>
    setDraft((d) => ({ ...d, categories: d.categories.map((c) => (c.id === id ? { ...c, ...patch } : c)) }));
  const move = (id, dir) => {
    const list = [...cats];
    const i = list.findIndex((c) => c.id === id);
    const j = i + dir;
    if (j < 0 || j >= list.length) return;
    [list[i], list[j]] = [list[j], list[i]];
    setDraft((d) => ({ ...d, categories: list.map((c, k) => ({ ...c, order: k + 1 })) }));
  };
  const addCategory = () => {
    const label = window.prompt('New category name (e.g. Farming & Agribusiness)');
    if (!label?.trim()) return;
    let id = slug(label);
    if (!id) return;
    while (draft.categories.some((c) => c.id === id)) id = `${id}-2`;
    setDraft((d) => ({
      ...d,
      categories: [...d.categories, { id, label: label.trim().slice(0, 40), icon: 'lifestyle', order: d.categories.length + 1, active: true, niches: [] }],
    }));
    setOpen(id);
  };

  const save = async () => {
    setSaving(true);
    setError('');
    try {
      const clean = {
        version: (live?.version ?? 0) + 1,
        maxNiches: Math.min(10, Math.max(1, Number(draft.maxNiches) || 3)),
        allowCustom: draft.allowCustom !== false,
        pronouns: draft.pronouns.slice(0, 30),
        categories: cats.map((c, i) => ({
          id: c.id,
          label: c.label.trim().slice(0, 40),
          icon: c.icon || 'lifestyle',
          order: i + 1,
          active: c.active !== false,
          niches: (c.niches || []).slice(0, 60),
        })),
        updatedAt: serverTimestamp(),
        updatedBy: cmsAuth.currentUser?.uid ?? '',
      };
      await setDoc(doc(cmsDb, 'app_config', 'profile_options'), clean);
      setDraft({ ...clean, updatedAt: null });
      setSavedAt(new Date());
    } catch (err) {
      setError(err?.message || 'Could not save.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="dm-wrap">
      <div className="dm-head">
        <div>
          <span className="wa-eyebrow">App lists</span>
          <h2>Profile categories &amp; niches</h2>
          <p className="wa-muted">
            What people search and pick in Edit profile. Saving updates every phone right away.
            {!live && ' Not saved yet: the app is using its built-in lists (shown here).'}
          </p>
        </div>
        <div className="dm-range">
          {savedAt && !dirty && <span className="wa-muted">Saved {savedAt.toLocaleTimeString()}</span>}
          {dirty && <span className="wa-tag wa-tag-pink">Unsaved changes</span>}
          <button type="button" className="btn-secondary" disabled={!dirty || saving}
            onClick={() => setDraft(structuredClone(live ?? DEFAULT_PROFILE_OPTIONS))}>Undo changes</button>
          <button type="button" className="btn-primary" disabled={!dirty || saving} onClick={save}>{saving ? 'Saving…' : 'Save'}</button>
        </div>
      </div>
      {error && <p className="wa-error">{error}</p>}

      <div className="dm-grid">
        <div className="wa-card">
          <h4>Rules</h4>
          <label className="po-row">
            <span>Niches each person can pick</span>
            <input className="cms-input po-num" type="number" min={1} max={10} value={draft.maxNiches}
              onChange={(e) => setDraft((d) => ({ ...d, maxNiches: e.target.value }))} />
          </label>
          <label className="po-row">
            <span>Let people add their own category, niche or pronouns</span>
            <input type="checkbox" checked={draft.allowCustom !== false}
              onChange={(e) => setDraft((d) => ({ ...d, allowCustom: e.target.checked }))} />
          </label>
        </div>
        <div className="wa-card">
          <h4>Pronouns</h4>
          <Tags values={draft.pronouns} onChange={(v) => setDraft((d) => ({ ...d, pronouns: v }))} placeholder="Add, then Enter" />
        </div>
      </div>

      <div className="wa-card">
        <div className="dm-chart-head">
          <h4>Categories ({cats.filter((c) => c.active !== false).length} shown in the app)</h4>
          <div className="dm-range">
            <input className="cms-input dm-select" placeholder="Search categories or niches" value={query} onChange={(e) => setQuery(e.target.value)} />
            <button type="button" className="btn-secondary" onClick={addCategory}>Add category</button>
          </div>
        </div>
        {shown.map((c) => {
          const isOpen = open === c.id || (q && shown.length <= 3);
          return (
            <div key={c.id} className={`po-cat ${c.active === false ? 'is-off' : ''}`}>
              <div className="po-cat-head">
                <button type="button" className="wa-link po-cat-title" onClick={() => setOpen(isOpen ? null : c.id)}>
                  {isOpen ? '▾' : '▸'} {c.label} <span className="wa-muted">· {(c.niches || []).length} niches · {c.icon}</span>
                </button>
                <div className="po-actions">
                  <button type="button" className="wa-small-btn" onClick={() => move(c.id, -1)} aria-label="Move up">↑</button>
                  <button type="button" className="wa-small-btn" onClick={() => move(c.id, 1)} aria-label="Move down">↓</button>
                  <label className="po-switch">
                    <input type="checkbox" checked={c.active !== false} onChange={(e) => setCat(c.id, { active: e.target.checked })} /> Shown
                  </label>
                </div>
              </div>
              {isOpen && (
                <div className="po-cat-body">
                  <label className="po-row">
                    <span>Name</span>
                    <input className="cms-input" value={c.label} maxLength={40} onChange={(e) => setCat(c.id, { label: e.target.value })} />
                  </label>
                  <label className="po-row">
                    <span>Icon</span>
                    <select className="cms-input" value={c.icon} onChange={(e) => setCat(c.id, { icon: e.target.value })}>
                      {ICON_KEYS.map((k) => <option key={k} value={k}>{k}</option>)}
                    </select>
                  </label>
                  <p className="wa-muted">ID <code>{c.id}</code> (stays the same so people keep their pick when you rename it)</p>
                  <h4>Niches</h4>
                  <Tags values={c.niches || []} onChange={(v) => setCat(c.id, { niches: v })} placeholder="Add niches, comma or Enter" />
                </div>
              )}
            </div>
          );
        })}
        {!shown.length && <p className="wa-muted">Nothing matches.</p>}
      </div>
    </div>
  );
}
