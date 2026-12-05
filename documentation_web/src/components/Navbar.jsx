import React from 'react';

const LINKS = [
  { href: '/features', page: 'features', label: 'Features' },
  { href: '/premium', page: 'premium', label: 'Premium' },
  { href: '/coins', page: 'coins', label: 'Coins' },
  { href: '/help', page: 'help', label: 'Help' },
  { href: '/desktop', page: 'desktop', label: 'Desktop' },
  { href: '/company', page: 'company', label: 'Company' },
];

/** Site header: one row of page links, theme, support, account and the app download. */
export default function Navbar({ page = 'home', theme = 'dark', onToggleTheme, onOpenDownload, onOpenOvaAssistant }) {
  const [open, setOpen] = React.useState(false);

  return (
    <header className="site-header ws-header" id="site-header">
      <div className="header-container">
        <a href="/" className="brand-identity" aria-label="Oneova home">
          <img src="/assets/images/oneova_logo.jpg" alt="" className="brand-logo-img" />
          <span className="brand-title">ONEOVA</span>
        </a>

        <nav className="nav-menu" aria-label="Main">
          {LINKS.map((l) => (
            <a key={l.href} href={l.href} className={`nav-link ${page === l.page ? 'is-active' : ''}`} aria-current={page === l.page ? 'page' : undefined}>
              <span>{l.label}</span>
            </a>
          ))}
        </nav>

        <div className="header-actions">
          <button
            type="button"
            className="theme-toggle-btn"
            onClick={onToggleTheme}
            aria-label={`Switch to ${theme === 'dark' ? 'light' : 'dark'} mode`}
            title={`Switch to ${theme === 'dark' ? 'light' : 'dark'} mode`}
          >
            {theme === 'dark' ? (
              <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" aria-hidden="true">
                <circle cx="12" cy="12" r="5" />
                <path d="M12 1v2M12 21v2M4.22 4.22l1.42 1.42M18.36 18.36l1.42 1.42M1 12h2M21 12h2M4.22 19.78l1.42-1.42M18.36 5.64l1.42-1.42" />
              </svg>
            ) : (
              <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" aria-hidden="true">
                <path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z" />
              </svg>
            )}
          </button>

          {onOpenOvaAssistant && (
            <button type="button" className="header-ova-ai-btn" onClick={onOpenOvaAssistant} aria-label="Open Oneova support">
              <span className="ova-btn-text">Support</span>
            </button>
          )}

          <a href="/account" className={`btn-secondary ws-account-btn ${page === 'account' ? 'is-active' : ''}`}>My account</a>

          <button type="button" className="btn-primary header-cta-btn" onClick={onOpenDownload}>
            <span className="cta-full-label">Get the app</span>
            <span className="cta-short-label">App</span>
          </button>

          <button type="button" className="mobile-menu-toggle" onClick={() => setOpen(!open)} aria-label="Menu" aria-expanded={open}>
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" aria-hidden="true">
              {open ? <path d="M18 6 6 18M6 6l12 12" /> : <path d="M3 6h18M3 12h18M3 18h18" />}
            </svg>
          </button>
        </div>
      </div>

      {open && (
        <div className="mobile-nav-drawer ws-drawer">
          {[{ href: '/', page: 'home', label: 'Home' }, ...LINKS, { href: '/account', page: 'account', label: 'My account' }].map((l) => (
            <a key={l.href} href={l.href} className={`ws-drawer-link ${page === l.page ? 'is-active' : ''}`}>{l.label}</a>
          ))}
          <button type="button" className="mobile-theme-pill" onClick={onToggleTheme}>{theme === 'dark' ? 'Light mode' : 'Dark mode'}</button>
          <button type="button" className="btn-primary mobile-drawer-btn" onClick={() => { setOpen(false); onOpenDownload?.(); }}>Get the app</button>
        </div>
      )}
    </header>
  );
}
