import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import { useCurrentUser } from '../lib/auth';

type LegacyVerification = {
  status: string;
  submitted_at: string;
  reviewer_note: string | null;
};

export default function Verification() {
  const user = useCurrentUser();
  const [record, setRecord] = useState<LegacyVerification | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    let active = true;
    const load = async () => {
      if (!supabase || !user) {
        setLoading(false);
        return;
      }
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user || authData.user.id !== user.id) {
        throw authError ?? new Error('Sign in again to check verification history.');
      }
      const { data, error: queryError } = await supabase.from('identity_verifications')
        .select('status, submitted_at, reviewer_note')
        .eq('user_id', authData.user.id)
        .maybeSingle();
      if (queryError) throw queryError;
      if (active) setRecord(data as LegacyVerification | null);
    };
    void load().catch((loadError: unknown) => {
      if (active) setError(loadError instanceof Error ? loadError.message : 'Could not load identity verification status.');
    }).finally(() => {
      if (active) setLoading(false);
    });
    return () => { active = false; };
  }, [user]);

  return (
    <main className="min-h-screen bg-slate-50 px-4 pb-24 pt-24 md:px-6 md:pb-10">
      <div className="mx-auto max-w-3xl">
        <span className="tag">Trust &amp; safety</span>
        <h1 className="mt-3 text-3xl font-bold tracking-tight text-slate-900 md:text-4xl">Identity verification</h1>
        <p className="mt-2 max-w-2xl text-sm leading-relaxed text-slate-600">
          Identity checks will be performed through an authorized verification provider. That integration is not configured, so FELLO is not collecting Aadhaar or PAN numbers, identity documents, or selfies here.
        </p>
        {error && <p role="alert" className="mt-5 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">{error}</p>}
        {loading ? <p className="mt-6 rounded-2xl border border-slate-200 bg-white p-6 text-sm text-slate-500">Loading verification history…</p> : (
          <section className="mt-6 rounded-2xl border border-amber-200 bg-amber-50 p-5">
            <h2 className="font-semibold text-amber-950">Provider verification is not available yet</h2>
            <p className="mt-2 text-sm leading-relaxed text-amber-900">
              No new verification can be submitted until an approved provider is configured. Existing manual-review records are retained for audit history only and do not count as provider verification.
            </p>
            {record && <div className="mt-4 border-t border-amber-200 pt-4 text-sm text-amber-950">
              <p className="font-semibold">Legacy manual review: {record.status}</p>
              <p className="mt-1 text-xs">Submitted {new Date(record.submitted_at).toLocaleDateString()}</p>
              {record.reviewer_note && <p className="mt-2">{record.reviewer_note}</p>}
            </div>}
          </section>
        )}
      </div>
    </main>
  );
}
