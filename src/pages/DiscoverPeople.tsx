import { useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router';
import { useCurrentUser } from '../lib/auth';
import { supabase } from '../lib/supabase';
import { fetchFriendshipStates, sendFriendRequest } from '../lib/supabaseData';
import { calculateCompatibility } from '../lib/travelLogic';

type Person = {
  id: string;
  name: string;
  city: string;
  personality: string;
  compatibility: number | null;
  img?: string;
  interests: string[];
  bio: string;
  age?: number;
  identityVerified: boolean;
  role: 'USER' | 'TRIP_ORGANIZER' | 'TRAVEL_AGENT' | 'ADMIN';
  accountType: 'USER' | 'AGENCY';
};

export default function DiscoverPeople() {
  const navigate = useNavigate();
  const currentUser = useCurrentUser();
  const [people, setPeople] = useState<Person[]>([]);
  const [currentIdx, setCurrentIdx] = useState(0);
  const [viewMode, setViewMode] = useState<'swipe' | 'grid'>('grid');
  const [connected, setConnected] = useState<Set<string>>(new Set());
  const [blockedPeople, setBlockedPeople] = useState<Array<{ id: string; full_name: string | null }>>([]);
  const [pendingActions, setPendingActions] = useState<Set<string>>(new Set());
  const [feedback, setFeedback] = useState('');
  const [loading, setLoading] = useState(true);
  const [search, setSearch] = useState('');
  const [cityFilter, setCityFilter] = useState('');
  const [styleFilter, setStyleFilter] = useState('');
  const [interestFilter, setInterestFilter] = useState('');
  const [verifiedOnly, setVerifiedOnly] = useState(false);
  const [organizerOnly, setOrganizerOnly] = useState(false);
  const [minAge, setMinAge] = useState('');
  const [maxAge, setMaxAge] = useState('');

  useEffect(() => {
    let active = true;
    const loadProfiles = async () => {
      if (!supabase || !currentUser) {
        if (active) { setPeople([]); setLoading(false); }
        return;
      }
      const { data, error } = await supabase
        .from('public_profiles')
        .select('id, full_name, city, travel_personality, interests, budget, lifestyle, bio, avatar_url, age, identity_verified, role, account_type, account_classification')
        .neq('id', currentUser.id);
      if (error) {
        console.error('Could not load traveler profiles', error);
        if (active) { setPeople([]); setLoading(false); }
        return;
      }
      const { data: blockedData, error: blockedError } = await supabase
        .from('my_blocked_users')
        .select('id, full_name')
        .order('blocked_at', { ascending: false });
      if (blockedError) {
        console.error('Could not load blocked travelers', blockedError);
        if (active) setFeedback('Blocked travelers could not be loaded.');
      } else if (active) {
        setBlockedPeople(blockedData ?? []);
      }
      const viewer = {
        budget: currentUser.budget,
        travelStyle: currentUser.travelPersonality,
        lifestyle: currentUser.lifestyle,
        interests: currentUser.interests,
      };
      const nextPeople = (data ?? []).map((profile) => {
        const interests = profile.interests ?? [];
        const role: Person['role'] = profile.account_classification === 'trip_organizer'
          ? 'TRIP_ORGANIZER'
          : profile.role === 'TRAVEL_AGENT'
            ? 'TRAVEL_AGENT'
            : profile.role === 'ADMIN'
              ? 'ADMIN'
              : 'USER';
        const accountType: Person['accountType'] = profile.account_type === 'AGENCY' ? 'AGENCY' : 'USER';
        return {
          id: profile.id,
          name: profile.full_name || 'Traveler',
          city: profile.city || 'Location not set',
          personality: profile.travel_personality || 'Travel style not set',
          compatibility: calculateCompatibility(viewer, {
            budget: profile.budget,
            travelStyle: profile.travel_personality,
            lifestyle: profile.lifestyle,
            interests,
          }),
          img: profile.avatar_url || undefined,
          interests,
          bio: profile.bio || 'This traveler has not added a bio yet.',
          age: typeof profile.age === 'number' ? profile.age : undefined,
          identityVerified: profile.identity_verified === true,
          role,
          accountType,
        };
      }).sort((a, b) => (b.compatibility ?? -1) - (a.compatibility ?? -1));
      const friendshipStates = await fetchFriendshipStates(nextPeople.map((candidate) => candidate.id));
      if (active) {
        setPeople(nextPeople);
        setConnected(new Set(Object.entries(friendshipStates).filter(([, state]) => state !== 'NONE').map(([id]) => id)));
        setLoading(false);
      }
    };
    void loadProfiles();
    return () => { active = false; };
  }, [currentUser]);

  const handleConnect = async (id: string) => {
    if (connected.has(id) || pendingActions.has(id)) return;
    setPendingActions((previous) => new Set([...previous, id]));
    setFeedback('');
    const { error } = await sendFriendRequest(id);
    if (error) {
      setFeedback(error.message || 'The connection request could not be sent.');
    } else {
      setConnected((previous) => new Set([...previous, id]));
      setFeedback('Connection request sent.');
    }
    setPendingActions((previous) => {
      const next = new Set(previous);
      next.delete(id);
      return next;
    });
  };
  const handleBlock = async (id: string) => {
    if (!supabase || pendingActions.has(id)) return;
    setPendingActions((previous) => new Set([...previous, id]));
    setFeedback('');
    const { error } = await supabase.rpc('block_user', { p_user_id: id });
    if (error) {
      setFeedback(error.message || 'This traveler could not be blocked.');
    } else {
      const blocked = people.find((candidate) => candidate.id === id);
      setPeople((previous) => previous.filter((candidate) => candidate.id !== id));
      setBlockedPeople((previous) => [...previous, { id, full_name: blocked?.name ?? 'Traveler' }]);
      setFeedback('Traveler blocked. They will no longer appear in discovery or direct requests.');
    }
    setPendingActions((previous) => {
      const next = new Set(previous);
      next.delete(id);
      return next;
    });
  };
  const handleUnblock = async (id: string) => {
    if (!supabase || pendingActions.has(id)) return;
    setPendingActions((previous) => new Set([...previous, id]));
    setFeedback('');
    const { error } = await supabase.rpc('unblock_user', { p_user_id: id });
    if (error) {
      setFeedback(error.message || 'This traveler could not be unblocked.');
    } else {
      setBlockedPeople((previous) => previous.filter((candidate) => candidate.id !== id));
      setFeedback('Traveler unblocked. They may appear in discovery again.');
    }
    setPendingActions((previous) => {
      const next = new Set(previous);
      next.delete(id);
      return next;
    });
  };
  const changePerson = () => setCurrentIdx((index) => (index + 1) % Math.max(filteredPeople.length, 1));
  const filteredPeople = useMemo(() => {
    const query = search.trim().toLowerCase();
    const min = Number(minAge);
    const max = Number(maxAge);
    return people.filter((candidate) => {
      if (cityFilter && candidate.city !== cityFilter) return false;
      if (styleFilter && candidate.personality !== styleFilter) return false;
      if (interestFilter && !candidate.interests.includes(interestFilter)) return false;
      if (verifiedOnly && !candidate.identityVerified) return false;
      if (organizerOnly && candidate.role !== 'TRIP_ORGANIZER' && candidate.role !== 'TRAVEL_AGENT') return false;
      if (minAge && (!candidate.age || candidate.age < min)) return false;
      if (maxAge && (!candidate.age || candidate.age > max)) return false;
      if (query && !`${candidate.name} ${candidate.city} ${candidate.personality} ${candidate.bio} ${candidate.interests.join(' ')}`.toLowerCase().includes(query)) return false;
      return true;
    });
  }, [people, search, cityFilter, styleFilter, interestFilter, verifiedOnly, organizerOnly, minAge, maxAge]);
  const visiblePerson = filteredPeople[currentIdx % Math.max(filteredPeople.length, 1)];
  const person = visiblePerson;
  const photo = (profile: Person, className: string) => profile.img
    ? <img src={profile.img} alt={profile.name} className={className} />
    : <div className={`${className} flex items-center justify-center bg-emerald-100 text-4xl font-bold text-emerald-800`}>{profile.name.charAt(0).toUpperCase()}</div>;

  return (
    <div className="landing-shell pt-16 pb-24 md:pb-8 min-h-screen" style={{ background: '#FAFAFA' }}>
      <div className="max-w-7xl mx-auto px-4 md:px-6 py-8">
        {feedback && <div role="status" className="mb-5 rounded-xl border border-slate-200 bg-white px-4 py-3 text-sm text-slate-700">{feedback}</div>}
        {blockedPeople.length > 0 && (
          <section className="mb-8 rounded-2xl border border-slate-200 bg-white p-5">
            <h2 className="mb-3 text-lg font-bold">Blocked travelers</h2>
            <ul className="space-y-2">
              {blockedPeople.map((blocked) => (
                <li key={blocked.id} className="flex items-center justify-between gap-3 text-sm">
                  <span>{blocked.full_name || 'Traveler'}</span>
                  <button type="button" className="rounded-lg border px-3 py-1.5 font-medium" disabled={pendingActions.has(blocked.id)} onClick={() => void handleUnblock(blocked.id)}>
                    {pendingActions.has(blocked.id) ? 'Please wait…' : 'Unblock'}
                  </button>
                </li>
              ))}
            </ul>
          </section>
        )}
        <div className="mb-6 flex items-center justify-between">
          <div>
            <h1 className="font-bold text-3xl mb-2" style={{ letterSpacing: '-0.02em' }}>People You Should Travel With</h1>
            <p style={{ color: '#6B7280' }}>Chemistry is calculated from profile preferences saved in your database.</p>
          </div>
          <div className="flex gap-2">
            <button className="px-4 py-2 rounded-xl text-sm font-medium transition-all" style={viewMode === 'grid' ? { background: '#111111', color: 'white' } : { background: 'white', border: '1px solid #E5E7EB' }} onClick={() => setViewMode('grid')}>⊞ Grid</button>
            <button className="px-4 py-2 rounded-xl text-sm font-medium transition-all" style={viewMode === 'swipe' ? { background: '#111111', color: 'white' } : { background: 'white', border: '1px solid #E5E7EB' }} onClick={() => setViewMode('swipe')}>❤️ Match</button>
          </div>
        </div>

        <section className="mb-7 rounded-3xl border border-slate-200 bg-white p-4 shadow-sm">
          <div className="grid gap-3 md:grid-cols-3 lg:grid-cols-6">
            <input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search profiles" className="rounded-xl border border-slate-200 px-3 py-2.5 text-sm md:col-span-2" />
            <input value={cityFilter} onChange={(event) => setCityFilter(event.target.value)} placeholder="City" className="rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
            <input value={styleFilter} onChange={(event) => setStyleFilter(event.target.value)} placeholder="Travel style" className="rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
            <input value={interestFilter} onChange={(event) => setInterestFilter(event.target.value)} placeholder="Interest" className="rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
            <div className="flex gap-2">
              <input type="number" value={minAge} onChange={(event) => setMinAge(event.target.value)} placeholder="Min age" className="min-w-0 w-1/2 rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
              <input type="number" value={maxAge} onChange={(event) => setMaxAge(event.target.value)} placeholder="Max age" className="min-w-0 w-1/2 rounded-xl border border-slate-200 px-3 py-2.5 text-sm" />
            </div>
          </div>
          <div className="mt-3 flex flex-wrap gap-2">
            <label className="flex items-center gap-2 rounded-full border border-slate-200 px-3 py-2 text-xs font-semibold"><input type="checkbox" checked={verifiedOnly} onChange={(event) => setVerifiedOnly(event.target.checked)} />Verified travelers</label>
            <label className="flex items-center gap-2 rounded-full border border-slate-200 px-3 py-2 text-xs font-semibold"><input type="checkbox" checked={organizerOnly} onChange={(event) => setOrganizerOnly(event.target.checked)} />Verified organizers</label>
          </div>
        </section>

        {loading ? <div className="rounded-2xl border bg-white p-8 text-center text-sm text-slate-600">Loading traveler profiles…</div> : !people.length ? (
          <div className="rounded-2xl border bg-white p-10 text-center">
            <h2 className="mb-2 text-xl font-bold">No public traveler profiles yet</h2>
            <p className="text-sm text-slate-600">Once other travelers complete their profiles, they will appear here with preference-based chemistry scores.</p>
          </div>
        ) : !filteredPeople.length ? (
          <div className="rounded-3xl border border-dashed border-slate-300 bg-white p-10 text-center">
            <h2 className="mb-2 text-xl font-bold">No matching travelers</h2>
            <p className="text-sm text-slate-600">Try clearing one or more filters.</p>
          </div>
        ) : viewMode === 'swipe' && person ? (
          <div className="flex flex-col items-center">
            <div className="relative w-full max-w-sm">
              <div className="relative overflow-hidden rounded-3xl border bg-white shadow-xl" style={{ borderColor: '#F3F4F6' }}>
                <div className="relative">
                  {photo(person, 'h-96 w-full object-cover')}
                  <div className="absolute inset-0 bg-gradient-to-t from-black/70 to-transparent" />
                  <div className="absolute bottom-4 left-4 text-white">
                    <h3 className="text-2xl font-bold">{person.name}</h3>
                    <div className="mt-1 flex gap-1">
                      {person.identityVerified && <span className="rounded-full bg-white/90 px-2 py-0.5 text-[10px] font-bold text-[#07352F]">✓ Identity Verified</span>}
                      {(person.role === 'TRIP_ORGANIZER' || person.role === 'TRAVEL_AGENT') && <span className="rounded-full bg-[#08A990] px-2 py-0.5 text-[10px] font-bold text-white">Verified Organizer</span>}
                    </div>
                    <p className="text-sm text-white/80">{person.city} · {person.personality}</p>
                  </div>
                  <div className="absolute bottom-4 right-4 rounded-xl bg-white/90 px-3 py-1.5 text-center">
                    <div className="text-lg font-bold text-emerald-600">{person.compatibility === null ? '—' : `${person.compatibility}%`}</div><div className="text-[10px] text-gray-600">{person.compatibility === null ? 'add preferences' : 'match'}</div>
                  </div>
                </div>
                <div className="p-5">
                  <p className="mb-4 text-sm leading-relaxed text-gray-700">{person.bio}</p>
                  <div className="mb-4 flex flex-wrap gap-2">{person.interests.map((interest) => <span key={interest} className="tag text-xs">{interest}</span>)}</div>
                  <button className="btn-primary w-full justify-center py-3" disabled={pendingActions.has(person.id)} onClick={() => void handleConnect(person.id)}>{pendingActions.has(person.id) ? 'Sending…' : connected.has(person.id) ? '✓ Connection requested' : 'Connect'}</button>
                  <button type="button" className="mt-3 w-full rounded-xl border border-rose-200 px-4 py-2 text-sm font-semibold text-rose-700 hover:bg-rose-50" onClick={() => navigate(`/report?user=${encodeURIComponent(person.id)}`)}>Report profile</button>
                  <button type="button" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700 hover:bg-slate-50" disabled={pendingActions.has(person.id)} onClick={() => void handleBlock(person.id)}>Block traveler</button>
                </div>
              </div>
            </div>
            <div className="mt-5 flex gap-4"><button className="h-12 w-12 rounded-full border bg-white text-xl" onClick={changePerson} aria-label="Skip traveler">×</button><button className="h-12 w-12 rounded-full bg-emerald-600 text-xl text-white" onClick={() => { void handleConnect(person.id); changePerson(); }} aria-label="Connect with traveler">♥</button></div>
          </div>
        ) : (
          <div className="grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
            {filteredPeople.map((candidate) => (
              <div key={candidate.id} className="card-hover overflow-hidden rounded-3xl border bg-white" style={{ borderColor: '#F3F4F6' }}>
                <div className="relative">
                  {photo(candidate, 'h-56 w-full object-cover')}
                  <div className="absolute bottom-3 left-3 text-white drop-shadow"><div className="font-bold">{candidate.name}</div><div className="text-sm">{candidate.city}{candidate.age ? ` · ${candidate.age}` : ''}</div></div>
                  <div className="absolute right-3 top-3 rounded-xl bg-white px-2.5 py-1 text-center"><div className="text-sm font-bold text-emerald-600">{candidate.compatibility === null ? '—' : `${candidate.compatibility}%`}</div><div className="text-[9px] text-gray-600">{candidate.compatibility === null ? 'incomplete' : 'match'}</div></div>
                </div>
                <div className="p-4">
                  <div className="mb-3 flex flex-wrap items-center gap-2">
                    <span className="tag text-xs">{candidate.personality}</span>
                    {candidate.identityVerified && <span className="rounded-full bg-sky-50 px-2 py-1 text-[10px] font-bold text-sky-800">✓ Identity Verified</span>}
                    {(candidate.role === 'TRIP_ORGANIZER' || candidate.role === 'TRAVEL_AGENT') && <span className="rounded-full bg-emerald-50 px-2 py-1 text-[10px] font-bold text-emerald-800">Verified Organizer</span>}
                  </div>
                  <p className="mb-3 line-clamp-2 text-xs leading-relaxed text-gray-600">{candidate.bio}</p>
                  <div className="mb-4 flex flex-wrap gap-1.5">{candidate.interests.slice(0, 4).map((interest) => <span key={interest} className="rounded-full bg-gray-100 px-2 py-0.5 text-xs text-gray-700">{interest}</span>)}</div>
                  <button className="w-full rounded-xl py-2.5 text-sm font-semibold" disabled={pendingActions.has(candidate.id)} style={connected.has(candidate.id) ? { background: '#F0FDF4', color: '#059669', border: '1px solid #A7F3D0' } : { background: '#111111', color: 'white' }} onClick={() => void handleConnect(candidate.id)}>{pendingActions.has(candidate.id) ? 'Sending…' : connected.has(candidate.id) ? '✓ Connection requested' : 'Connect →'}</button>
                  <button type="button" className="mt-3 w-full rounded-xl border border-rose-200 px-4 py-2 text-sm font-semibold text-rose-700 hover:bg-rose-50" onClick={() => navigate(`/report?user=${encodeURIComponent(candidate.id)}`)}>Report profile</button>
                  <button type="button" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700 hover:bg-slate-50" disabled={pendingActions.has(candidate.id)} onClick={() => void handleBlock(candidate.id)}>Block traveler</button>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
