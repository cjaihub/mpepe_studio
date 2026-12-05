import React, { useState, useRef, useEffect, Suspense, lazy } from 'react';
import Navbar from './components/Navbar';
import Hero from './components/Hero';
import HelpCenterHub from './components/HelpCenterHub';
import DocsPortal from './components/DocsPortal';
import FeaturesGrid from './components/FeaturesGrid';
import DesktopDownloads from './components/DesktopDownloads';
import AboutUs from './components/AboutUs';
import FloatingVideoWidget from './components/FloatingVideoWidget';
import OvaAssistantWidget from './components/OvaAssistantWidget';
import WaveBackground from './components/WaveBackground';
import Footer from './components/Footer';
import PremiumPage from './site/PremiumPage';
import CoinsPage from './site/CoinsPage';
import { pageFromPath } from './site/siteClient';
import './site/site.css';
import {
  useLiveShowcaseData,
  usePublicPlatformDocs,
} from './services/publicDocsClient';

const DownloadModal = lazy(() => import('./components/DownloadModal'));
const PolicyModal = lazy(() => import('./components/PolicyModal'));
const AccountPage = lazy(() => import('./site/AccountPage'));

const TITLES = {
  home: 'Oneova',
  features: 'Features · Oneova',
  premium: 'Premium · Oneova',
  coins: 'Coins · Oneova',
  account: 'My account · Oneova',
  help: 'Help · Oneova',
  desktop: 'Desktop · Oneova',
  company: 'Company · Oneova',
};

export default function App() {
  const page = pageFromPath();
  useEffect(() => {
    document.title = TITLES[page] ?? 'Oneova';
  }, [page]);
  const { docs, isLiveConnected, liveOverrideCount } = usePublicPlatformDocs();
  const showcase = useLiveShowcaseData();

  const [currentDocId, setCurrentDocId] = useState(() => {
    try {
      return new URLSearchParams(window.location.search).get('doc') || 'wallet-biz-commerce';
    } catch {
      return 'wallet-biz-commerce';
    }
  });
  const [isDownloadOpen, setIsDownloadOpen] = useState(false);
  const [isPolicyOpen, setIsPolicyOpen] = useState(false);
  const [policyTab, setPolicyTab] = useState('guidelines');
  const [ticketTriggerCount, setTicketTriggerCount] = useState(0);
  const [isOvaAssistantOpen, setIsOvaAssistantOpen] = useState(() => {
    try {
      return new URLSearchParams(window.location.search).get('ask') === '1';
    } catch {
      return false;
    }
  });

  const [theme, setTheme] = useState(() => {
    try {
      return localStorage.getItem('oneova_theme') || 'dark';
    } catch {
      return 'dark';
    }
  });
  const searchInputRef = useRef(null);

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', theme);
    try {
      localStorage.setItem('oneova_theme', theme);
    } catch {}
  }, [theme]);

  const handleToggleTheme = () => {
    setTheme((prev) => (prev === 'dark' ? 'light' : 'dark'));
  };

  const handleOpenOvaAssistant = () => {
    setIsOvaAssistantOpen(true);
  };

  const handleOpenHelpCenter = () => {
    const el = document.getElementById('help');
    if (el) el.scrollIntoView({ behavior: 'smooth' });
    else window.location.assign('/help');
  };

  const handleOpenTickets = () => {
    if (!document.getElementById('help')) {
      window.location.assign('/help#help');
      return;
    }
    setTicketTriggerCount((c) => c + 1);
    const el = document.getElementById('help');
    if (el) el.scrollIntoView({ behavior: 'smooth' });
  };

  useEffect(() => {
    try {
      const hash = window.location.hash;
      const targetId = hash === '#desktop' ? 'desktop' : hash === '#help' ? 'help' : hash === '#docs' ? 'docs' : null;
      if (targetId) {
        setTimeout(() => {
          document.getElementById(targetId)?.scrollIntoView({ behavior: 'smooth' });
        }, 120);
      }
    } catch {}
  }, []);

  // Global Cmd/Ctrl + K quick search shortcut
  useEffect(() => {
    const handleKeyDown = (e) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        handleSearchFocus();
      }
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, []);

  const handleSearchFocus = () => {
    const docsSection = document.getElementById('docs');
    if (docsSection) {
      docsSection.scrollIntoView({ behavior: 'smooth' });
    }
    if (searchInputRef.current) {
      searchInputRef.current.focus();
    }
  };

  const handleSelectDoc = (docId) => {
    if (!document.getElementById('docs')) {
      window.location.assign(`/help?doc=${encodeURIComponent(docId)}#docs`);
      return;
    }
    setCurrentDocId(docId);
    const docsSection = document.getElementById('docs');
    if (docsSection) {
      docsSection.scrollIntoView({ behavior: 'smooth' });
    }
  };

  const handleOpenPolicy = (tab = 'guidelines') => {
    setPolicyTab(tab);
    setIsPolicyOpen(true);
  };

  return (
    <>
      <WaveBackground theme={theme} />
      <div className="ambient-glow" aria-hidden="true" />

      <Navbar
        page={page}
        theme={theme}
        onToggleTheme={handleToggleTheme}
        onOpenDownload={() => setIsDownloadOpen(true)}
        onOpenOvaAssistant={handleOpenOvaAssistant}
      />

      <main>
        {page === 'home' && (
          <>
            <Hero
              theme={theme}
              showcase={showcase}
              onOpenDownload={() => setIsDownloadOpen(true)}
              onOpenHelp={handleOpenHelpCenter}
              onOpenOvaAssistant={handleOpenOvaAssistant}
              onSelectDoc={handleSelectDoc}
            />
            <FeaturesGrid onSelectDoc={handleSelectDoc} />
            <section className="ws-page ws-home-band">
              <a className="ws-home-card" href="/premium">
                <h2>Premium</h2>
                <p>Plus, Pro and Biz: badges, longer insights, more Ova and shop tools.</p>
                <span>See plans</span>
              </a>
              <a className="ws-home-card" href="/coins">
                <h2>Coins</h2>
                <p>Send gifts to creators. Extra coins when you buy on the website.</p>
                <span>Get coins</span>
              </a>
              <a className="ws-home-card" href="/help">
                <h2>Help</h2>
                <p>Answers, guides and a ticket to our team when you need one.</p>
                <span>Get help</span>
              </a>
            </section>
          </>
        )}

        {page === 'features' && (
          <>
            <FeaturesGrid onSelectDoc={handleSelectDoc} />
            <DocsPortal
              docs={docs}
              currentDocId={currentDocId}
              onSelectDoc={handleSelectDoc}
              searchRef={searchInputRef}
              onOpenDownload={() => setIsDownloadOpen(true)}
              onOpenOvaAssistant={handleOpenOvaAssistant}
              onOpenTickets={handleOpenTickets}
              isLiveConnected={isLiveConnected}
              liveOverrideCount={liveOverrideCount}
            />
          </>
        )}

        {page === 'premium' && <PremiumPage onOpenDownload={() => setIsDownloadOpen(true)} />}
        {page === 'coins' && <CoinsPage />}
        {page === 'account' && (
          <Suspense fallback={<section className="ws-page"><p className="ws-muted">Loading…</p></section>}>
            <AccountPage />
          </Suspense>
        )}

        {page === 'help' && (
          <>
            <HelpCenterHub
              key={`hc-${ticketTriggerCount}`}
              docs={docs}
              onSelectDoc={handleSelectDoc}
              onOpenSupportDrawer={handleOpenOvaAssistant}
              initialTicketOpen={ticketTriggerCount > 0}
            />
            <DocsPortal
              docs={docs}
              currentDocId={currentDocId}
              onSelectDoc={handleSelectDoc}
              searchRef={searchInputRef}
              onOpenDownload={() => setIsDownloadOpen(true)}
              onOpenOvaAssistant={handleOpenOvaAssistant}
              onOpenTickets={handleOpenTickets}
              isLiveConnected={isLiveConnected}
              liveOverrideCount={liveOverrideCount}
            />
          </>
        )}

        {page === 'desktop' && <DesktopDownloads />}

        {page === 'company' && (
          <AboutUs onOpenDownload={() => setIsDownloadOpen(true)} onSelectDoc={handleSelectDoc} />
        )}
      </main>

      {page === 'home' && <FloatingVideoWidget />}

      <OvaAssistantWidget
        isOpen={isOvaAssistantOpen}
        onOpen={() => setIsOvaAssistantOpen(true)}
        onClose={() => setIsOvaAssistantOpen(false)}
        docs={docs}
        onSelectDoc={handleSelectDoc}
        onOpenTickets={handleOpenTickets}
        currentDocId={currentDocId}
      />

      <Footer
        onSelectDoc={handleSelectDoc}
        onOpenDownload={() => setIsDownloadOpen(true)}
        onOpenPolicy={handleOpenPolicy}
        onOpenOvaAssistant={handleOpenOvaAssistant}
        isLiveConnected={isLiveConnected}
      />

      <Suspense fallback={null}>
        {isDownloadOpen && (
          <DownloadModal
            isOpen={isDownloadOpen}
            onClose={() => setIsDownloadOpen(false)}
          />
        )}

        {isPolicyOpen && (
          <PolicyModal
            isOpen={isPolicyOpen}
            initialTab={policyTab}
            docs={docs}
            onClose={() => setIsPolicyOpen(false)}
          />
        )}
      </Suspense>
    </>
  );
}
