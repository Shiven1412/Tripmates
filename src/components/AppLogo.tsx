import { useEffect, useState } from 'react';

type AppLogoProps = {
  compact?: boolean;
  dark?: boolean;
  className?: string;
};

export default function AppLogo({ compact = false, dark, className = '' }: AppLogoProps) {
  const [isDarkTheme, setIsDarkTheme] = useState(() =>
    typeof document !== 'undefined' && document.documentElement.classList.contains('dark')
  );

  useEffect(() => {
    if (typeof document === 'undefined') return;
    const observer = new MutationObserver(() => {
      setIsDarkTheme(document.documentElement.classList.contains('dark'));
    });
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
    return () => observer.disconnect();
  }, []);

  const useDarkVariant = dark ?? isDarkTheme;
  const src = compact
    ? '/branding/alongo-symbol.svg?v=2'
    : useDarkVariant
      ? '/branding/alongo-logo-dark.svg?v=2'
      : '/branding/alongo-logo.svg?v=2';

  return (
    <img
      src={src}
      alt="ALONGO"
      className={compact ? `h-10 w-10 shrink-0 object-contain ${className}` : `h-12 w-auto shrink-0 object-contain ${className}`}
    />
  );
}
