import { useEffect, useState } from 'react';
import { Link, useParams } from 'react-router';
import ReviewsRatings from '../components/ReviewsRatings';
import { supabase } from '../lib/supabase';

type PublicAgency = {
  id: string;
  display_name: string;
  website: string | null;
  social_links: string[];
  created_at: string;
};

export default function AgencyProfile() {
  const { agencyId } = useParams();
  const [agency, setAgency] = useState<PublicAgency | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    let active = true;
    const load = async () => {
      if (!supabase || !agencyId) {
        setError('Agency profile is unavailable.');
        setLoading(false);
        return;
      }
      const { data, error: queryError } = await supabase.from('agency_public_profiles')
        .select('id, display_name, website, social_links, created_at')
        .eq('id', agencyId)
        .maybeSingle();
      if (!active) return;
      if (queryError) setError(`Could not load agency profile: ${queryError.message}`);
      else if (!data) setError('This agency profile is not public or has not been approved.');
      else setAgency(data as PublicAgency);
      setLoading(false);
    };
    void load();
    return () => { active = false; };
  }, [agencyId]);

  return (
    <main className="min-h-screen bg-slate-50 px-4 pb-24 pt-24 md:px-6 md:pb-10">
      <div className="mx-auto max-w-4xl">
        <Link to="/tripmates" className="text-sm font-semibold text-emerald-800 underline">← Back to TripMates</Link>
        {loading ? <p className="mt-6 rounded-2xl bg-white p-8 text-center text-sm text-slate-500">Loading agency profile…</p>
          : error ? <p role="alert" className="mt-6 rounded-2xl border border-rose-200 bg-rose-50 p-5 text-sm text-rose-800">{error}</p>
            : agency && <>
              <section className="mt-5 rounded-3xl bg-gradient-to-br from-[#07352F] to-[#08A990] p-6 text-white md:p-8">
                <span className="inline-flex rounded-full bg-white/15 px-3 py-1 text-xs font-bold">✓ Agency Verified</span>
                <h1 className="mt-4 text-3xl font-black">{agency.display_name}</h1>
                <p className="mt-2 text-sm text-white/80">TripMates agency profile · Approved business</p>
                <div className="mt-5 flex flex-wrap gap-3">
                  {agency.website && <a href={agency.website} target="_blank" rel="noreferrer" className="rounded-full bg-white px-4 py-2 text-sm font-semibold text-[#07352F]">Visit website ↗</a>}
                  {agency.social_links.map((url) => <a key={url} href={url} target="_blank" rel="noreferrer" className="rounded-full border border-white/40 px-4 py-2 text-sm font-semibold text-white">Social link ↗</a>)}
                </div>
              </section>
              <section className="mt-5 rounded-3xl border border-slate-200 bg-white p-5 md:p-7">
                <ReviewsRatings agencyId={agency.id} />
              </section>
            </>}
      </div>
    </main>
  );
}
