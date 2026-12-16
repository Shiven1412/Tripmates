/// <reference types="vite/client" />

interface ImportMetaEnv {
	readonly VITE_CREATOR_BILLING_ENABLED?: string;
	readonly VITE_ADMIN_APP_URL?: string;
	readonly VITE_API_URL?: string;
	readonly VITE_SUPABASE_URL?: string;
	readonly VITE_SUPABASE_ANON_KEY?: string;
	readonly VITE_GOOGLE_MAPS_API_KEY?: string;
}

interface ImportMeta {
	readonly env: ImportMetaEnv;
}
