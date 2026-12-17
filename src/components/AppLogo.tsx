type AppLogoProps = {
  compact?: boolean;
  dark?: boolean;
  className?: string;
};

export default function AppLogo({ compact = false, className = '' }: AppLogoProps) {
  return (
    <img
      src={compact ? '/tripmates-symbol.svg' : '/tripmates-logo.svg'}
      alt="TripMates"
      className={compact ? `h-10 w-10 object-contain ${className}` : `h-12 w-auto object-contain ${className}`}
    />
  );
}
