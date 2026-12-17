import { useEffect, useState } from 'react';
import type { User as SupabaseUser } from '@supabase/supabase-js';
import { normalizeRole, profileIdentityVerified, profileOnboardingComplete, type AppRole } from './authPolicy';
import { supabase } from './supabase';

export type { AppRole } from './authPolicy';

export type AppUser = {
  id: string;
  fullName: string;
  email: string;
  role: AppRole;
  onboardingComplete: boolean;
  avatar?: string;
  age?: number;
  city?: string;
  travelPersonality?: string;
  bio?: string;
  lifestyle?: Record<string, string>;
  interests?: string[];
  budget?: string;
  groupPreference?: string;
  upiId?: string;
  upiVerified?: boolean;
  profileVisibility?: 'PUBLIC' | 'FRIENDS_ONLY' | 'PRIVATE';
  identityVerified?: boolean;
  accountType?: 'USER' | 'AGENCY';
  travelPrompts?: Record<string, string>;
};

const AUTH_CHANGE_EVENT = 'tripmates-auth-change';
let currentUser: AppUser | null = null;
let authInitialized = !supabase;
let authListenerStarted = false;
let authRequestVersion = 0;

function notifyAuthChange() {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event(AUTH_CHANGE_EVENT));
}

function clearCurrentUser() {
  currentUser = null;
  notifyAuthChange();
}

function normalizeProfile(
  authUser: SupabaseUser,
  profile?: Record<string, unknown> | null,
): AppUser {
  const metadata = authUser.user_metadata ?? {};
  const email = authUser.email ?? '';
  const fullName = typeof profile?.full_name === 'string' && profile.full_name.trim()
    ? profile.full_name.trim()
    : typeof metadata.full_name === 'string' && metadata.full_name.trim()
      ? metadata.full_name.trim()
      : email.split('@')[0] || 'TripMate';

  const lifestyle = profile?.lifestyle && typeof profile.lifestyle === 'object' && !Array.isArray(profile.lifestyle)
    ? profile.lifestyle as Record<string, string>
    : {};

  return {
    id: authUser.id,
    fullName,
    email,
    role: normalizeRole(profile?.role),
    onboardingComplete: profileOnboardingComplete(profile),
    avatar: typeof profile?.avatar_url === 'string' ? profile.avatar_url : undefined,
    age: typeof profile?.age === 'number' ? profile.age : undefined,
    city: typeof profile?.city === 'string' ? profile.city : undefined,
    travelPersonality: typeof profile?.travel_personality === 'string' ? profile.travel_personality : undefined,
    bio: typeof profile?.bio === 'string' ? profile.bio : undefined,
    lifestyle,
    interests: Array.isArray(profile?.interests) ? profile.interests.filter((item): item is string => typeof item === 'string') : [],
    budget: typeof profile?.budget === 'string' ? profile.budget : undefined,
    groupPreference: typeof profile?.group_preference === 'string' ? profile.group_preference : undefined,
    upiId: typeof profile?.upi_id === 'string' ? profile.upi_id : undefined,
    upiVerified: profile?.upi_verified === true,
    profileVisibility: profile?.profile_visibility === 'PRIVATE' || profile?.profile_visibility === 'FRIENDS_ONLY'
      ? profile.profile_visibility
      : 'PUBLIC',
    identityVerified: profileIdentityVerified(profile),
    accountType: profile?.account_type === 'AGENCY' ? 'AGENCY' : 'USER',
    travelPrompts: profile?.travel_prompts && typeof profile.travel_prompts === 'object' && !Array.isArray(profile.travel_prompts)
      ? Object.fromEntries(Object.entries(profile.travel_prompts).filter((entry): entry is [string, string] => typeof entry[1] === 'string'))
      : {},
  };
}

async function loadAuthenticatedUser(authUser: SupabaseUser): Promise<AppUser> {
  if (!supabase) throw new Error('Supabase authentication is not configured.');

  const { data, error } = await supabase
    .from('profiles')
      .select('full_name, email, age, role, onboarding_complete, avatar_url, city, bio, travel_personality, interests, budget, group_preference, lifestyle, upi_id, upi_verified, profile_visibility, identity_verified, account_type, travel_prompts')
    .eq('id', authUser.id)
    .maybeSingle();

  if (error) throw error;
  return normalizeProfile(authUser, data);
}

function initializeAuthListener() {
  if (authListenerStarted) return;
  authListenerStarted = true;

  if (!supabase) {
    authInitialized = true;
    clearCurrentUser();
    return;
  }

  const syncUser = async (authUser: SupabaseUser | null) => {
    const requestVersion = ++authRequestVersion;
    if (!authUser) {
      clearCurrentUser();
      authInitialized = true;
      notifyAuthChange();
      return;
    }

    const requestId = authUser.id;
    if (currentUser?.id !== requestId) clearCurrentUser();
    try {
      const user = await loadAuthenticatedUser(authUser);
      if (requestVersion !== authRequestVersion) return;
      currentUser = user;
    } catch (error) {
      if (requestVersion !== authRequestVersion) return;
      console.error('Could not load the signed-in profile.', error instanceof Error ? error.message : 'Unknown error');
      currentUser = normalizeProfile(authUser);
    }
    authInitialized = true;
    notifyAuthChange();
  };

  const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
    window.setTimeout(() => {
      void syncUser(session?.user ?? null);
    }, 0);
  });

  void supabase.auth.getUser().then(({ data, error }) => {
    if (error) throw error;
    return syncUser(data.user);
  }).catch((error: unknown) => {
    console.error('Could not validate the current authentication session.', error instanceof Error ? error.message : 'Unknown error');
    authInitialized = true;
    clearCurrentUser();
  });

  window.addEventListener('beforeunload', () => subscription.unsubscribe(), { once: true });
}

export function getCurrentUser(): AppUser | null {
  return currentUser;
}

export function isAuthenticated() {
  return Boolean(currentUser && supabase);
}

export function shouldRedirectToOnboarding(user: AppUser | null) {
  return Boolean(user && !user.onboardingComplete);
}

function setCurrentUser(user: AppUser | null) {
  currentUser = user;
  notifyAuthChange();
}

export async function hydrateCurrentUser(user: AppUser): Promise<AppUser> {
  if (!supabase) throw new Error('Supabase authentication is not configured.');
  const { data, error } = await supabase.auth.getUser();
  if (error) throw error;
  if (!data.user || data.user.id !== user.id) {
    clearCurrentUser();
    throw new Error('Your session has expired. Sign in again.');
  }

  const hydrated = await loadAuthenticatedUser(data.user);
  setCurrentUser(hydrated);
  return hydrated;
}

export async function logout() {
  if (!supabase) {
    clearCurrentUser();
    return;
  }

  const { error } = await supabase.auth.signOut();
  if (error) throw error;
  clearCurrentUser();
}

export function useCurrentUser() {
  const [user, setUser] = useState<AppUser | null>(() => getCurrentUser());

  useEffect(() => {
    const syncUser = () => setUser(getCurrentUser());
    window.addEventListener(AUTH_CHANGE_EVENT, syncUser);
    initializeAuthListener();
    syncUser();
    return () => window.removeEventListener(AUTH_CHANGE_EVENT, syncUser);
  }, []);

  return user;
}

export function useAuthInitialized() {
  const [initialized, setInitialized] = useState(authInitialized);

  useEffect(() => {
    const syncStatus = () => setInitialized(authInitialized);
    window.addEventListener(AUTH_CHANGE_EVENT, syncStatus);
    initializeAuthListener();
    syncStatus();
    return () => window.removeEventListener(AUTH_CHANGE_EVENT, syncStatus);
  }, []);

  return initialized;
}

export async function updateCurrentUserProfile(profile: Partial<AppUser>) {
  if (!supabase) throw new Error('Supabase authentication is not configured.');

  const { data: authData, error: authError } = await supabase.auth.getUser();
  if (authError) throw authError;
  if (!authData.user) throw new Error('Sign in before updating your profile.');

  const current = currentUser?.id === authData.user.id ? currentUser : normalizeProfile(authData.user);
  const payload = {
    full_name: profile.fullName?.trim() || current.fullName,
    age: profile.age ?? current.age ?? null,
    avatar_url: profile.avatar ?? current.avatar ?? null,
    city: profile.city?.trim() ?? current.city ?? null,
    bio: profile.bio?.trim() ?? current.bio ?? null,
    travel_personality: profile.travelPersonality?.trim() ?? current.travelPersonality ?? null,
    interests: profile.interests ?? current.interests ?? [],
    budget: profile.budget ?? current.budget ?? null,
    group_preference: profile.groupPreference ?? current.groupPreference ?? null,
    lifestyle: profile.lifestyle ?? current.lifestyle ?? {},
    travel_prompts: profile.travelPrompts ?? current.travelPrompts ?? {},
    profile_visibility: profile.profileVisibility ?? current.profileVisibility ?? 'PUBLIC',
    onboarding_complete: profile.onboardingComplete ?? current.onboardingComplete,
    updated_at: new Date().toISOString(),
  };

  const { data, error } = await supabase
    .from('profiles')
    .upsert({ id: authData.user.id, email: authData.user.email ?? '', ...payload }, { onConflict: 'id' })
    .select('full_name, email, age, role, onboarding_complete, avatar_url, city, bio, travel_personality, interests, budget, group_preference, lifestyle, upi_id, upi_verified, profile_visibility, identity_verified, account_type, travel_prompts')
    .single();

  if (error) throw error;

  const updated = normalizeProfile(authData.user, data);
  setCurrentUser(updated);
  return updated;
}

export async function signUpWithEmail({
  fullName,
  email,
  password,
  accountType = 'USER',
}: {
  fullName: string;
  email: string;
  password: string;
  accountType?: 'USER' | 'AGENCY';
}) {
  if (!email.trim() || !password.trim()) {
    return { user: null, error: new Error('Email and password are required.'), needsEmailConfirmation: false };
  }
  if (!supabase) {
    return { user: null, error: new Error('Authentication is unavailable because Supabase is not configured.'), needsEmailConfirmation: false };
  }

  const { data, error } = await supabase.auth.signUp({
    email: email.trim(),
    password,
    options: {
      data: { full_name: fullName.trim() || email.split('@')[0], account_type: accountType },
    },
  });

  if (error) return { user: null, error, needsEmailConfirmation: false };
  if (!data.user) return { user: null, error: new Error('Account creation did not return an authenticated user.'), needsEmailConfirmation: false };

  if (!data.session) {
    return { user: null, error: null, needsEmailConfirmation: true };
  }

  const user = await loadAuthenticatedUser(data.user);
  setCurrentUser(user);
  return { user, error: null, needsEmailConfirmation: false };
}

export async function signInWithEmail({
  email,
  password,
}: {
  email: string;
  password: string;
}) {
  if (!email.trim() || !password.trim()) {
    return { user: null, error: new Error('Email and password are required.') };
  }
  if (!supabase) {
    return { user: null, error: new Error('Authentication is unavailable because Supabase is not configured.') };
  }

  const { data, error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
  if (error) return { user: null, error };
  if (!data.user) return { user: null, error: new Error('Sign-in did not return an authenticated user.') };

  const user = await loadAuthenticatedUser(data.user);
  setCurrentUser(user);
  return { user, error: null };
}
