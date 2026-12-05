import React, { useEffect, useState } from 'react';
import { getApp } from 'firebase/app';
import { getFunctions, httpsCallable } from 'firebase/functions';
import './dashboardMoney.css';

const call = (name, data = {}) => httpsCallable(getFunctions(getApp()), name, { timeout: 60000 })(data).then((r) => r.data);
const ROLE_TEXT = {
  money: 'Money: website prices, payments and withdrawals',
  moderation: 'Moderation: reports and content',
  support: 'Support: tickets and feedback',
};
const when = (ms) => (ms ? new Date(ms).toLocaleString('en', { dateStyle: 'medium', timeStyle: 'short' }) : '');

/** Owners: who helps run Oneova and what each person can open. */
export function TeamAdmin() {
  const [data, setData] = useState(null);
  const [error, setError] = useState('');
  const [who, setWho] = useState('');
  const [roles, setRoles] = useState([]);
  const [busy, setBusy] = useState(false);
  const load = () => call('adminStaffList').then(setData).catch((e) => setError(e?.message || 'Could not load.'));
  useEffect(() => { load(); }, []);

  const save = async (target, nextRoles) => {
    setBusy(true);
    setError('');
    try {
      await call('adminSetStaff', { who: target, roles: nextRoles });
      setWho('');
      setRoles([]);
      await load();
    } catch (e) {
      setError(e?.message || 'Could not save.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="dm-wrap">
      <div className="dm-head">
        <div>
          <span className="wa-eyebrow">Company</span>
          <h2>Team &amp; roles</h2>
          <p className="wa-muted">Owners (admins) can open everything. Give helpers only the role they need. Every change is logged.</p>
        </div>
      </div>
      {error && <p className="wa-error">{error}</p>}
      <div className="wa-card">
        <h4>Add someone</h4>
        <div className="dm-lookup">
          <input className="cms-input" id="staff-who" placeholder="Their email or phone (+254…)" value={who} onChange={(e) => setWho(e.target.value)} />
          <div className="dm-range">
            {Object.keys(ROLE_TEXT).map((r) => (
              <label key={r} className="po-switch">
                <input type="checkbox" checked={roles.includes(r)} onChange={(e) => setRoles((l) => (e.target.checked ? [...l, r] : l.filter((x) => x !== r)))} /> {r}
              </label>
            ))}
          </div>
          <button type="button" className="btn-primary" disabled={busy || !who.trim() || !roles.length} onClick={() => save(who.trim(), roles)}>Give access</button>
        </div>
        <ul className="wa-muted">{Object.values(ROLE_TEXT).map((t) => <li key={t}>{t}</li>)}</ul>
      </div>
      <div className="wa-card">
        <h4>People with a role</h4>
        {!data ? <p className="wa-muted">Loading…</p> : !data.staff.length ? <p className="wa-muted">Only owners for now.</p> : (
          <table className="dm-table">
            <thead><tr><th>Name</th><th>Contact</th><th>Roles</th><th /></tr></thead>
            <tbody>
              {data.staff.map((s) => (
                <tr key={s.uid}>
                  <td>{s.name || s.uid}</td>
                  <td>{s.contact}</td>
                  <td>
                    {Object.keys(ROLE_TEXT).map((r) => (
                      <label key={r} className="po-switch" style={{ marginRight: 10 }}>
                        <input type="checkbox" disabled={busy} checked={s.roles.includes(r)}
                          onChange={(e) => save(s.uid, e.target.checked ? [...s.roles, r] : s.roles.filter((x) => x !== r))} /> {r}
                      </label>
                    ))}
                  </td>
                  <td><button type="button" className="wa-link" disabled={busy} onClick={() => save(s.uid, [])}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

/** Owners: the latest admin actions (lookups, role changes, price and list saves). */
export function AuditLogAdmin() {
  const [data, setData] = useState(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  useEffect(() => { call('adminAuditList', { limit: 200 }).then(setData).catch((e) => setError(e?.message || 'Could not load.')); }, []);
  const rows = (data?.entries ?? []).filter((e) => !q || `${e.actor} ${e.action} ${e.targetId} ${e.reason ?? ''}`.toLowerCase().includes(q.toLowerCase()));
  return (
    <div className="dm-wrap">
      <div className="dm-head">
        <div>
          <span className="wa-eyebrow">Company</span>
          <h2>Audit log</h2>
          <p className="wa-muted">Every admin action, newest first. Nobody can edit or delete it.</p>
        </div>
        <input className="cms-input dm-select" placeholder="Search" value={q} onChange={(e) => setQ(e.target.value)} />
      </div>
      {error && <p className="wa-error">{error}</p>}
      <div className="wa-card">
        {!data ? <p className="wa-muted">Loading…</p> : !rows.length ? <p className="wa-muted">Nothing yet.</p> : (
          <table className="dm-table">
            <thead><tr><th>When</th><th>Who</th><th>What</th><th>On</th><th>Details</th></tr></thead>
            <tbody>
              {rows.map((e) => (
                <tr key={e.id}>
                  <td style={{ whiteSpace: 'nowrap' }}>{when(e.atMs)}</td>
                  <td>{e.actor}</td>
                  <td>{e.action}</td>
                  <td><code>{e.targetId}</code></td>
                  <td className="wa-muted">{e.reason ? `${e.reason} · ` : ''}{e.details}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
