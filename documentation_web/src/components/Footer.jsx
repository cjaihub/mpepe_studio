import React from 'react';

/** Site footer: four plain columns (product, help, safety & legal, company) and a short bottom line. */
export default function Footer({ onOpenDownload, onOpenPolicy, onOpenOvaAssistant }) {
  const policy = (tab, url) => (onOpenPolicy ? onOpenPolicy(tab) : window.location.assign(url));

  const cols = [
    {
      title: 'Oneova',
      items: [
        { label: 'Features', href: '/features' },
        { label: 'Premium', href: '/premium' },
        { label: 'Coins', href: '/coins' },
        { label: 'Desktop app', href: '/desktop' },
        { label: 'Get the app', onClick: onOpenDownload },
      ],
    },
    {
      title: 'Help',
      items: [
        { label: 'Help centre', href: '/help' },
        { label: 'User guide', href: '/help#docs' },
        { label: 'Ask support', onClick: onOpenOvaAssistant },
        { label: 'My account', href: '/account' },
        { label: 'Receipts', href: '/account#receipts' },
      ],
    },
    {
      title: 'Safety & legal',
      items: [
        { label: 'Community rules', onClick: () => policy('guidelines', '/guidelines.html') },
        { label: 'Child & teen safety', onClick: () => policy('safety', '/child-safety.html') },
        { label: 'Privacy', onClick: () => policy('privacy', '/privacy.html') },
        { label: 'Terms', onClick: () => policy('terms', '/terms.html') },
        { label: 'Shops & money rules', onClick: () => policy('biz', '/biz-policy.html') },
        { label: 'Delete your account', onClick: () => policy('deletion', '/deletion.html') },
        { label: 'Law enforcement', onClick: () => policy('law_enforcement', '/law-enforcement.html') },
      ],
    },
    {
      title: 'Company',
      items: [
        { label: 'About Oneova', href: '/company' },
        { label: 'Laws we follow', href: '/legal.html' },
      ],
    },
  ];

  return (
    <footer className="site-footer ws-footer">
      <div className="ws-footer-grid">
        <div className="ws-footer-brand">
          <a href="/" className="brand-identity" aria-label="Oneova home">
            <img src="/assets/images/oneova_logo.jpg" alt="" className="brand-logo-img" />
            <span className="brand-title">ONEOVA</span>
          </a>
          <p>Reels, chat, live, shops and a wallet in one app, made in Africa.</p>
          <button type="button" className="btn-primary" onClick={onOpenDownload}>Get the app</button>
        </div>
        {cols.map((c) => (
          <nav key={c.title} className="ws-footer-col" aria-label={c.title}>
            <h4>{c.title}</h4>
            <ul>
              {c.items.filter((i) => i.href || i.onClick).map((i) => (
                <li key={i.label}>
                  {i.href ? <a href={i.href}>{i.label}</a> : <button type="button" onClick={i.onClick}>{i.label}</button>}
                </li>
              ))}
            </ul>
          </nav>
        ))}
      </div>
      <div className="ws-footer-bottom">
        <span>© {new Date().getFullYear()} Oneova. Built by CJ Josh.</span>
        <span>We never sell your personal data.</span>
      </div>
    </footer>
  );
}
