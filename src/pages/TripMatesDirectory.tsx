import { useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router';
import ReviewsRatings from '../components/ReviewsRatings';
import { useCurrentUser } from '../lib/auth';
import { supabase } from '../lib/supabase';
import { fetchFriendshipStates, respondToIncomingFriendRequest, sendFriendRequest, type FriendshipState, type PublicTraveler } from '../lib/supabaseData';

type ProfileTab = 'about' | 'reviews';

const promptLabels: Record<string, string> = {
  ideal_weekend: 'My ideal weekend trip is…',
  bucket_list: 'A destination on my bucket list…',
  travel_personality: 'My travel personality…',
  travel_companion: 'The kind of travel companion I am…',
  never_without: 'One thing I never travel without…',
};

function photo(person: PublicTraveler, className: string) {
  return person.avatar_url
    ? <img src={person.avatar_url} alt={`${person.full_name}'s profile`} className={className} />
    : <div aria-label={`${person.full_name}'s profile photo placeholder`} className={`${className} flex items-center justify-center bg-gradient-to-br from-emerald-100 to-teal-200 text-5xl font-black text-[#07352F]`}>{person.full_name.charAt(0).toUpperCase()}</div>;
}

export default function TripMatesDirectory() {
  const navigate = useNavigate();
  const currentUser = useCurrentUser();
  const [travelers, setTravelers] = useState<PublicTraveler[]>([]);
  const [friendships, setFriendships] = useState<Record<string, FriendshipState>>({});
  const [selected, setSelected] = useState<PublicTraveler | null>(null);
  const [activeTab, setActiveTab] = useState<ProfileTab>('about');
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [search, setSearch] = useState('');
  const [city, setCity] = useState('');
  const [travelStyle, setTravelStyle] = useState('');
  const [interest, setInterest] = useState('');
  const [minimumAge, setMinimumAge] = useState('');
  const [maximumAge, setMaximumAge] = useState('');
  const [identityVerifiedOnly, setIdentityVerifiedOnly] = useState(false);
  const [organizerOnly, setOrganizerOnly] = useState(false);
  const [blockedIds, setBlockedIds] = useState<Set<string>>(new Set());
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  useEffect(() => {
    let active = true;
    const load = async () => {
      if (!supabase || !currentUser) {
        setError('Sign in to discover FELLO travelers.');
        setLoading(false);
        return;
      }
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user) throw authError ?? new Error('Your session expired. Sign in again.');
      const [profilesResult, blockedResult] = await Promise.all([
        supabase.from('public_profiles')
          .select('id, full_name, age, city, bio, travel_personality, interests, avatar_url, lifestyle, identity_verified, role, account_type, account_classification, travel_prompts, completed_participant_trips, completed_organized_trips, community_rating, organizer_verified')
          .neq('id', authData.user.id)
          .order('full_name'),
        supabase.from('my_blocked_users').select('id'),
      ]);
      if (profilesResult.error) throw profilesResult.error;
      if (blockedResult.error) throw blockedResult.error;
      const blocked = new Set((blockedResult.data ?? []).map((row) => row.id as string));
      const people = ((profilesResult.data ?? []).filter((profile) => profile.account_type !== 'AGENCY') as PublicTraveler[])
        .map((profile) => ({
          ...profile,
          role: profile.account_classification === 'trip_organizer'
            ? 'TRIP_ORGANIZER' as const
            : profile.role,
        }))
        .filter((person) => !blocked.has(person.id));
      const states = await fetchFriendshipStates(people.map((person) => person.id));
      if (!active) return;
      setTravelers(people);
      setBlockedIds(blocked);
      setFriendships(states);
      setSelected((previous) => people.find((person) => person.id === previous?.id) ?? null);
      setLoading(false);
    };
    void load().catch((loadError: unknown) => {
      if (!active) return;
      setError(loadError instanceof Error ? loadError.message : 'Could not load FELLO travelers.');
      setLoading(false);
    });
    return () => { active = false; };
  }, [currentUser]);

  useEffect(() => {
    if (!selected) return;
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setSelected(null);
    };
    document.addEventListener('keydown', closeOnEscape);
    return () => document.removeEventListener('keydown', closeOnEscape);
  }, [selected]);

  const filtered = useMemo(() => {
    const query = search.trim().toLocaleLowerCase();
    const min = Number(minimumAge);
    const max = Number(maximumAge);
    return travelers.filter((person) => {
      const interests = person.interests ?? [];
      if (city && !(person.city ?? '').toLocaleLowerCase().includes(city.toLocaleLowerCase())) return false;
      if (travelStyle && person.travel_personality !== travelStyle) return false;
      if (interest && !interests.includes(interest)) return false;
      if (identityVerifiedOnly && !person.identity_verified) return false;
      if (organizerOnly && person.role !== 'TRIP_ORGANIZER' && person.role !== 'TRAVEL_AGENT') return false;
      if (minimumAge && (person.age === null || person.age < min)) return false;
      if (maximumAge && (person.age === null || person.age > max)) return false;
      const promptText = Object.values(person.travel_prompts ?? {}).join(' ');
      const searchable = `${person.full_name} ${person.city ?? ''} ${person.travel_personality ?? ''} ${person.bio ?? ''} ${interests.join(' ')} ${promptText}`.toLocaleLowerCase();
      return !query || searchable.includes(query);
    });
  }, [travelers, search, city, travelStyle, interest, minimumAge, maximumAge, identityVerifiedOnly, organizerOnly]);

  const styles = [...new Set(travelers.map((person) => person.travel_personality).filter((value): value is string => Boolean(value)))].sort();
  const interests = [...new Set(travelers.flatMap((person) => person.interests ?? []))].sort();
  const sharedInterests = selected?.interests?.filter((item) => currentUser?.interests?.includes(item)) ?? [];
  const prompt = selected && Object.entries(selected.travel_prompts ?? {}).find(([, answer]) => answer.trim());

  const actOnRequest = async (person: PublicTraveler, accept = true) => {
    if (busy) return;
    setBusy(true);
    setError('');
    setNotice('');
    const state = friendships[person.id] ?? 'NONE';
    const result = state === 'RECEIVED'
      ? await respondToIncomingFriendRequest(person.id, accept)
      : await sendFriendRequest(person.id);
    setBusy(false);
    if (result.error) {
      setError(result.error.message || 'Could not update the travel connection request.');
      return;
    }
    setFriendships((previous) => ({ ...previous, [person.id]: state === 'RECEIVED' ? (accept ? 'FRIENDS' : 'NONE') : 'SENT' }));
    setNotice(state === 'RECEIVED' ? (accept ? `You and ${person.full_name} are connected.` : 'Request declined.') : 'Travel connection request sent.');
  };

  const blockPerson = async (person: PublicTraveler) => {
    if (!supabase || busy) return;
    setBusy(true);
    setError('');
    const { error: blockError } = await supabase.rpc('block_user', { p_user_id: person.id });
    setBusy(false);
    if (blockError) {
      setError(`Could not block traveler: ${blockError.message}`);
      return;
    }
    setTravelers((current) => current.filter((candidate) => candidate.id !== person.id));
    setBlockedIds((current) => new Set(current).add(person.id));
    setSelected(null);
    setNotice('Traveler blocked. They will no longer appear in this discovery list.');
  };

  const travelerPreferences = selected?.lifestyle && typeof selected.lifestyle === 'object'
    ? Object.entries(selected.lifestyle).filter(([, value]) => typeof value === 'string' && value.trim())
    : [];
  const friendshipState = selected ? friendships[selected.id] ?? 'NONE' : 'NONE';

  return (
    <main className="min-h-screen bg-[#FAFAFA] pb-24 pt-20 md:pb-10">
      <div className="mx-auto max-w-7xl px-4 py-8 md:px-6">
        <header className="mb-7 flex flex-wrap items-end justify-between gap-4">
          <div>
            <p className="tag mb-2">Meet the community</p>
            <h1 className="text-3xl font-black tracking-tight text-[#07352F] md:text-4xl">Find your kind of traveler</h1>
            <p className="mt-2 max-w-2xl text-sm text-slate-600">Get a feel for someone’s travel style, interests, and personality before you plan a trip together.</p>
          </div>
          <button type="button" className="btn-outline px-4 py-2.5 text-sm" onClick={() => navigate('/messages')}>Open messages</button>
        </header>

        <section aria-label="Search and filter travelers" className="mb-7 rounded-3xl border border-slate-200 bg-white p-4 shadow-sm md:p-5">
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-6">
            <label className="text-xs font-semibold text-slate-600 lg:col-span-2">Search
              <input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Name, city, interests, or prompt" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm font-normal text-slate-900" />
            </label>
            <label className="text-xs font-semibold text-slate-600">City
              <input value={city} onChange={(event) => setCity(event.target.value)} placeholder="Any city" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm font-normal text-slate-900" />
            </label>
            <label className="text-xs font-semibold text-slate-600">Travel style
              <select value={travelStyle} onChange={(event) => setTravelStyle(event.target.value)} className="mt-1.5 w-full rounded-xl border border-slate-200 bg-white px-3 py-2.5 text-sm font-normal text-slate-900">
                <option value="">All styles</option>{styles.map((value) => <option key={value}>{value}</option>)}
              </select>
            </label>
            <label className="text-xs font-semibold text-slate-600">Interest
              <select value={interest} onChange={(event) => setInterest(event.target.value)} className="mt-1.5 w-full rounded-xl border border-slate-200 bg-white px-3 py-2.5 text-sm font-normal text-slate-900">
                <option value="">All interests</option>{interests.map((value) => <option key={value}>{value}</option>)}
              </select>
            </label>
            <div className="grid grid-cols-2 gap-2">
              <label className="text-xs font-semibold text-slate-600">Min age
                <input type="number" min="18" max="120" value={minimumAge} onChange={(event) => setMinimumAge(event.target.value)} className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
              </label>
              <label className="text-xs font-semibold text-slate-600">Max age
                <input type="number" min="18" max="120" value={maximumAge} onChange={(event) => setMaximumAge(event.target.value)} className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
              </label>
            </div>
          </div>
          <div className="mt-4 flex flex-wrap gap-4">
            <label className="flex items-center gap-2 text-sm text-slate-700"><input type="checkbox" checked={identityVerifiedOnly} onChange={(event) => setIdentityVerifiedOnly(event.target.checked)} className="accent-emerald-700" />Identity verified</label>
            <label className="flex items-center gap-2 text-sm text-slate-700"><input type="checkbox" checked={organizerOnly} onChange={(event) => setOrganizerOnly(event.target.checked)} className="accent-emerald-700" />Verified organizers</label>
            <span className="ml-auto self-center text-xs text-slate-500">{filtered.length} {filtered.length === 1 ? 'traveler' : 'travelers'}</span>
          </div>
        </section>

        {error && <p role="alert" className="mb-4 rounded-xl border border-rose-200 bg-rose-50 p-3 text-sm text-rose-800">{error}</p>}
        {notice && <p role="status" className="mb-4 rounded-xl border border-emerald-200 bg-emerald-50 p-3 text-sm text-emerald-800">{notice}</p>}
        {blockedIds.size > 0 && <p className="mb-4 text-xs text-slate-500">Blocked travelers are hidden from discovery ({blockedIds.size}). Manage blocks in Safety settings.</p>}

        {loading ? <div className="rounded-3xl border border-slate-200 bg-white p-10 text-center text-sm text-slate-500">Loading FELLO travelers…</div>
          : error && travelers.length === 0 ? <div className="rounded-3xl border border-rose-200 bg-rose-50 p-8 text-sm text-rose-800">Traveler discovery could not be loaded.</div>
            : filtered.length === 0 ? <div className="rounded-3xl border border-dashed border-slate-300 bg-white p-12 text-center"><h2 className="text-xl font-bold text-slate-900">No travelers match these filters</h2><p className="mt-2 text-sm text-slate-500">Adjust your search or check back as more travelers complete their profiles.</p></div>
              : (
                <div className="grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
                  {filtered.map((person) => {
                    const firstPrompt = Object.entries(person.travel_prompts ?? {}).find(([, answer]) => answer.trim());
                    const state = friendships[person.id] ?? 'NONE';
                    return (
                      <article key={person.id} className="group overflow-hidden rounded-[1.75rem] border border-slate-200 bg-white shadow-sm transition hover:-translate-y-1 hover:shadow-lg">
                        <button type="button" onClick={() => { setSelected(person); setActiveTab('about'); }} className="block w-full text-left" aria-label={`View ${person.full_name}'s profile`}>
                          <div className="relative h-72 overflow-hidden bg-gradient-to-br from-emerald-100 to-teal-200">
                            {photo(person, 'h-full w-full object-cover transition duration-500 group-hover:scale-105')}
                            <div className="absolute inset-0 bg-gradient-to-t from-black/75 via-transparent to-black/10" />
                            <div className="absolute left-4 top-4 flex flex-wrap gap-2">
                              {person.identity_verified && <span className="rounded-full bg-white/95 px-2.5 py-1 text-[10px] font-bold text-[#07352F]">✓ Identity verified</span>}
                              {person.organizer_verified && <span className="rounded-full bg-[#08A990] px-2.5 py-1 text-[10px] font-bold text-white">Verified organizer</span>}
                            </div>
                            <div className="absolute bottom-4 left-4 right-4 text-white">
                              <h2 className="text-2xl font-black">{person.full_name || 'Traveler'}{person.age ? `, ${person.age}` : ''}</h2>
                              <p className="mt-1 text-sm text-white/90">{person.city || 'City not set'}{person.travel_personality ? ` · ${person.travel_personality}` : ''}</p>
                            </div>
                          </div>
                          <div className="space-y-4 p-5">
                            {firstPrompt && <blockquote className="rounded-2xl bg-emerald-50 p-4"><p className="text-[10px] font-bold uppercase tracking-wide text-emerald-900">{promptLabels[firstPrompt[0]] ?? 'A little about me'}</p><p className="mt-2 line-clamp-2 text-sm font-medium leading-relaxed text-slate-800">{firstPrompt[1]}</p></blockquote>}
                            {person.bio && <p className="line-clamp-3 text-sm leading-relaxed text-slate-600">{person.bio}</p>}
                            <p className="text-xs font-medium text-slate-600">{person.completed_participant_trips} trips completed{person.organizer_verified ? ` · ${person.completed_organized_trips} successfully organized` : ''}</p>
                            <div className="flex flex-wrap gap-2">
                              {(person.interests ?? []).slice(0, 5).map((tag) => <span key={tag} className="rounded-full border border-slate-200 px-2.5 py-1 text-xs text-slate-600">{tag}</span>)}
                            </div>
                            <div className="flex items-center justify-between border-t border-slate-100 pt-3">
                              <span className="text-xs font-semibold text-[#087B6B]">View profile</span>
                              <span className="text-xs text-slate-500">{state === 'FRIENDS' ? 'Connected' : state === 'SENT' ? 'Request pending' : state === 'RECEIVED' ? 'Request received' : 'Connect to travel'}</span>
                            </div>
                          </div>
                        </button>
                      </article>
                    );
                  })}
                </div>
              )}
      </div>

      {selected && (
        <div className="fixed inset-0 z-[80] flex items-end justify-center bg-slate-950/60 p-0 backdrop-blur-sm sm:items-center sm:p-5" onMouseDown={(event) => { if (event.target === event.currentTarget) setSelected(null); }}>
          <section role="dialog" aria-modal="true" aria-labelledby="traveler-profile-name" className="max-h-[94vh] w-full max-w-3xl overflow-y-auto rounded-t-[2rem] bg-white shadow-2xl sm:rounded-[2rem]">
            <div className="relative h-64 bg-gradient-to-br from-emerald-100 to-teal-200 sm:h-80">
              {photo(selected, 'h-full w-full object-cover')}
              <div className="absolute inset-0 bg-gradient-to-t from-black/80 via-transparent to-black/20" />
              <button type="button" onClick={() => setSelected(null)} aria-label="Close profile" className="absolute right-4 top-4 rounded-full bg-white/90 px-3 py-1.5 text-lg text-slate-800">×</button>
              <div className="absolute bottom-5 left-5 right-5 text-white">
                <div className="mb-2 flex flex-wrap gap-2">
                  {selected.identity_verified && <span className="rounded-full bg-white px-2.5 py-1 text-[10px] font-bold text-[#07352F]">✓ Identity verified</span>}
                  {selected.organizer_verified && <span className="rounded-full bg-[#08A990] px-2.5 py-1 text-[10px] font-bold text-white">Verified organizer</span>}
                </div>
                <h2 id="traveler-profile-name" className="text-3xl font-black">{selected.full_name}{selected.age ? `, ${selected.age}` : ''}</h2>
                <p className="mt-1 text-sm text-white/90">{selected.city || 'City not set'}{selected.travel_personality ? ` · ${selected.travel_personality}` : ''}</p>
              </div>
            </div>
            <div className="p-5 sm:p-7">
              <div role="tablist" aria-label="Traveler profile sections" className="mb-5 flex gap-2 border-b border-slate-200">
                <button type="button" role="tab" aria-selected={activeTab === 'about'} onClick={() => setActiveTab('about')} className={`border-b-2 px-4 py-3 text-sm font-semibold ${activeTab === 'about' ? 'border-[#08A990] text-[#07352F]' : 'border-transparent text-slate-500'}`}>About</button>
                {(selected.role === 'TRIP_ORGANIZER' || selected.role === 'TRAVEL_AGENT') && <button type="button" role="tab" aria-selected={activeTab === 'reviews'} onClick={() => setActiveTab('reviews')} className={`border-b-2 px-4 py-3 text-sm font-semibold ${activeTab === 'reviews' ? 'border-[#08A990] text-[#07352F]' : 'border-transparent text-slate-500'}`}>Reviews &amp; Ratings</button>}
              </div>
              {activeTab === 'reviews' && (selected.role === 'TRIP_ORGANIZER' || selected.role === 'TRAVEL_AGENT') ? <ReviewsRatings organizerId={selected.id} /> : (
                <div className="space-y-5">
                  {selected.bio && <section><h3 className="mb-2 font-bold text-slate-900">About me</h3><p className="text-sm leading-relaxed text-slate-700">{selected.bio}</p></section>}
                  <section className="grid gap-3 sm:grid-cols-2">
                    <div className="rounded-xl bg-slate-50 p-4"><p className="text-xs text-slate-500">Trips completed as participant</p><p className="mt-1 text-lg font-bold text-slate-900">{selected.completed_participant_trips}</p></div>
                    {selected.organizer_verified && <div className="rounded-xl bg-slate-50 p-4"><p className="text-xs text-slate-500">Trips successfully organized</p><p className="mt-1 text-lg font-bold text-slate-900">{selected.completed_organized_trips}</p></div>}
                    {selected.community_rating !== null && <div className="rounded-xl bg-slate-50 p-4"><p className="text-xs text-slate-500">Community rating</p><p className="mt-1 text-lg font-bold text-slate-900">{selected.community_rating.toFixed(1)} / 5</p></div>}
                  </section>
                  {prompt && <blockquote className="rounded-2xl bg-emerald-50 p-4"><p className="text-xs font-bold uppercase tracking-wide text-emerald-900">{promptLabels[prompt[0]] ?? 'A little about me'}</p><p className="mt-2 text-sm leading-relaxed text-slate-800">{prompt[1]}</p></blockquote>}
                  <section>
                    <h3 className="mb-2 font-bold text-slate-900">Travel interests</h3>
                    <div className="flex flex-wrap gap-2">{(selected.interests ?? []).length ? selected.interests?.map((item) => <span key={item} className={`rounded-full px-3 py-1.5 text-xs font-medium ${sharedInterests.includes(item) ? 'bg-emerald-100 text-emerald-900' : 'bg-slate-100 text-slate-700'}`}>{item}{sharedInterests.includes(item) ? ' · shared' : ''}</span>) : <p className="text-sm text-slate-500">No interests added yet.</p>}</div>
                  </section>
                  {travelerPreferences.length > 0 && <section><h3 className="mb-2 font-bold text-slate-900">Travel preferences</h3><dl className="grid gap-3 sm:grid-cols-2">{travelerPreferences.map(([key, value]) => <div key={key} className="rounded-xl bg-slate-50 p-3"><dt className="text-xs capitalize text-slate-500">{key.replace(/_/g, ' ')}</dt><dd className="mt-1 text-sm font-semibold text-slate-800">{value}</dd></div>)}</dl></section>}
                  {(selected.travel_prompts && Object.entries(selected.travel_prompts).filter(([, answer]) => answer.trim()).length > 1) && <section><h3 className="mb-2 font-bold text-slate-900">More travel prompts</h3><div className="grid gap-3 sm:grid-cols-2">{Object.entries(selected.travel_prompts).filter(([, answer]) => answer.trim() && answer !== prompt?.[1]).map(([key, answer]) => <blockquote key={key} className="rounded-xl border border-slate-200 p-4"><p className="text-[10px] font-bold uppercase tracking-wide text-slate-500">{promptLabels[key] ?? 'A little about me'}</p><p className="mt-2 text-sm text-slate-800">{answer}</p></blockquote>)}</div></section>}
                  <div className="flex flex-wrap gap-3 border-t border-slate-100 pt-5">
                    {friendshipState === 'FRIENDS'
                      ? <button type="button" className="btn-primary px-5 py-3" onClick={() => navigate(`/messages?user=${selected.id}`)}>Message</button>
                      : friendshipState === 'RECEIVED'
                        ? <><button type="button" disabled={busy} className="btn-primary px-5 py-3 disabled:opacity-50" onClick={() => void actOnRequest(selected, true)}>Accept travel request</button><button type="button" disabled={busy} className="btn-outline px-5 py-3 disabled:opacity-50" onClick={() => void actOnRequest(selected, false)}>Decline</button></>
                        : <button type="button" disabled={busy || friendshipState === 'SENT'} className="btn-primary px-5 py-3 disabled:opacity-50" onClick={() => void actOnRequest(selected)}>{friendshipState === 'SENT' ? 'Request pending' : busy ? 'Sending…' : 'Connect to travel'}</button>}
                    <button type="button" className="rounded-xl border border-rose-200 px-4 py-3 text-sm font-semibold text-rose-700" onClick={() => navigate(`/report?user=${encodeURIComponent(selected.id)}`)}>Report profile</button>
                    <button type="button" disabled={busy} className="rounded-xl border border-slate-200 px-4 py-3 text-sm font-semibold text-slate-600 disabled:opacity-50" onClick={() => void blockPerson(selected)}>Block</button>
                  </div>
                </div>
              )}
            </div>
          </section>
        </div>
      )}
    </main>
  );
}
