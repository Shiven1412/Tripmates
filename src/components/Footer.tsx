import { Link } from 'react-router';
import { useCurrentUser } from '../lib/auth';
import AppLogo from './AppLogo';

const footerLinks = [
  { label: 'Explore', to: '/discover' },
  { label: 'Trips', to: '/trips' },
  { label: 'Travelers', to: '/tripmates' },
  { label: 'Safety', to: '/safety' },
  { label: 'Profile', to: '/profile' },
];

export default function Footer() {
  const user = useCurrentUser();
  return (
    <footer className="mt-6 border-t border-slate-200 bg-white/90 backdrop-blur-sm dark:border-slate-700 dark:bg-slate-900/80">
      <div className="mx-auto flex max-w-7xl flex-col gap-8 px-6 py-10 lg:flex-row lg:items-end lg:justify-between">
        <div className="max-w-md space-y-4">
          <div className="flex items-center gap-3">
            <AppLogo className="max-w-[190px]" />
          </div>
          <p className="text-sm leading-relaxed text-slate-600 dark:text-slate-300">
            Discover compatible travelers, build smarter itineraries, and create travel memories with a trusted community.
          </p>
        </div>

        <div className="grid gap-6 sm:grid-cols-2 lg:w-[520px] lg:grid-cols-3">
          <div>
            <h3 className="mb-3 text-xs font-bold uppercase tracking-[0.2em] text-slate-500 dark:text-slate-300">Navigate</h3>
            <nav className="space-y-2 text-sm text-slate-600 dark:text-slate-300">
              {footerLinks.map((item) => (
                <div key={item.to}>
                  <Link to={item.to} className="transition-colors hover:text-slate-900 dark:hover:text-white">
                    {item.label}
                  </Link>
                </div>
              ))}
            </nav>
          </div>

          <div>
            <h3 className="mb-3 text-xs font-bold uppercase tracking-[0.2em] text-slate-500 dark:text-slate-300">Support</h3>
            <nav className="space-y-2 text-sm text-slate-600 dark:text-slate-300">
              <div><Link to="/ai-assistant" className="transition-colors hover:text-slate-900 dark:hover:text-white">AI assistant</Link></div>
              <div><Link to="/verification" className="transition-colors hover:text-slate-900 dark:hover:text-white">Verification</Link></div>
              <div><Link to="/wallet" className="transition-colors hover:text-slate-900 dark:hover:text-white">Wallet</Link></div>
              <div><Link to="/support" className="transition-colors hover:text-slate-900 dark:hover:text-white">Contact support</Link></div>
              <div><Link to="/report" className="transition-colors hover:text-slate-900 dark:hover:text-white">Report a concern</Link></div>
              <div><Link to="/creator-subscription" className="transition-colors hover:text-slate-900 dark:hover:text-white">Creator plans &amp; billing</Link></div>
            </nav>
          </div>

          <div>
            <h3 className="mb-3 text-xs font-bold uppercase tracking-[0.2em] text-slate-500 dark:text-slate-300">Community</h3>
            <nav className="space-y-2 text-sm text-slate-600 dark:text-slate-300">
              <div><Link to="/community" className="transition-colors hover:text-slate-900 dark:hover:text-white">Community</Link></div>
              <div><Link to="/messages" className="transition-colors hover:text-slate-900 dark:hover:text-white">Messages</Link></div>
              {user
                ? <div><Link to="/profile" className="transition-colors hover:text-slate-900 dark:hover:text-white">My profile</Link></div>
                : <>
                    <div><Link to="/auth" className="transition-colors hover:text-slate-900 dark:hover:text-white">Login</Link></div>
                    <div><Link to="/auth?mode=signup" className="transition-colors hover:text-slate-900 dark:hover:text-white">Sign up</Link></div>
                  </>}
            </nav>
          </div>
        </div>
      </div>

      <div className="border-t border-slate-200 bg-slate-50 dark:border-slate-700 dark:bg-slate-950">
        <div className="mx-auto flex max-w-7xl flex-col items-center justify-between gap-2 px-6 py-4 text-sm text-slate-500 dark:text-slate-300 sm:flex-row">
          <span>© 2026 TripMates. Built for every journey.</span>
          <div className="flex items-center gap-4">
            <span>Privacy-first</span>
            <span>Verified travelers</span>
            <span>App-ready</span>
          </div>
        </div>
      </div>
    </footer>
  );
}
