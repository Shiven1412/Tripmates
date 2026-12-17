import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { hydrateCurrentUser, useCurrentUser } from '../lib/auth';
import { supabase } from '../lib/supabase';

type OrganizerApplicationRecord = {
  id: string;
  organization_name: string;
  experience: string;
  website: string | null;
  status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'NEEDS_INFORMATION' | 'SUSPENDED';
  reviewer_note: string | null;
  submitted_at: string;
};
type ExperienceEvidenceRecord = {
  id: string;
  file_name: string;
  status: 'PENDING' | 'VERIFIED' | 'REJECTED';
  reviewer_note: string | null;
  created_at: string;
};

const evidenceMimeTypes = new Set(['application/pdf', 'image/jpeg', 'image/png', 'image/webp']);

export default function OrganizerApplication() {
  const user = useCurrentUser();
  const [record, setRecord] = useState<OrganizerApplicationRecord | null>(null);
  const [organizationName, setOrganizationName] = useState('');
  const [experience, setExperience] = useState('');
  const [website, setWebsite] = useState('');
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [evidenceFiles, setEvidenceFiles] = useState<File[]>([]);
  const [evidence, setEvidence] = useState<ExperienceEvidenceRecord[]>([]);
  const [uploadingEvidence, setUploadingEvidence] = useState(false);

  useEffect(() => {
    let active = true;
    const load = async () => {
      if (!supabase || !user) {
        setLoading(false);
        return;
      }
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user) {
        if (active) {
          setError(authError?.message || 'Sign in again to check organizer application status.');
          setLoading(false);
        }
        return;
      }

      const { data, error: queryError } = await supabase
        .from('organizer_applications')
        .select('id, organization_name, experience, website, status, reviewer_note, submitted_at')
        .eq('user_id', authData.user.id)
        .maybeSingle();
      if (!active) return;
      if (queryError) setError(queryError.message);
      if (data) {
        const application = data as OrganizerApplicationRecord;
        setRecord(application);
        setOrganizationName(application.organization_name);
        setExperience(application.experience);
        setWebsite(application.website ?? '');
        const { data: evidenceRows, error: evidenceError } = await supabase
          .from('organizer_experience_evidence')
          .select('id, file_name, status, reviewer_note, created_at')
          .eq('application_id', application.id)
          .order('created_at', { ascending: false });
        if (evidenceError) {
          setError(`Could not load private experience evidence: ${evidenceError.message}`);
        } else {
          setEvidence((evidenceRows ?? []) as ExperienceEvidenceRecord[]);
        }
        if (application.status === 'APPROVED' && user.role === 'USER') {
          await hydrateCurrentUser(user);
        }
      }
      setLoading(false);
    };
    void load().catch((loadError: unknown) => {
      if (!active) return;
      setError(loadError instanceof Error ? loadError.message : 'Could not load organizer application status.');
      setLoading(false);
    });
    return () => { active = false; };
  }, [user]);

  const submit = async () => {
    setError('');
    setNotice('');
    if (!supabase || !user) {
      setError('Sign in before applying for organizer access.');
      return;
    }
    if (organizationName.trim().length < 2 || experience.trim().length < 50 || experience.trim().length > 2000) {
      setError('Provide an organization name and 50–2,000 characters describing your travel-organizing experience.');
      return;
    }
    const normalizedWebsite = website.trim();
    if (normalizedWebsite && (!/^https?:\/\//i.test(normalizedWebsite) || normalizedWebsite.length > 2048)) {
      setError('Enter a complete website URL beginning with http:// or https://.');
      return;
    }

    setSubmitting(true);
    try {
      const { error: submitError } = await supabase.rpc('submit_organizer_application', {
        p_organization_name: organizationName.trim(),
        p_experience: experience.trim(),
        p_website: normalizedWebsite || null,
      });
      if (submitError) throw submitError;

      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user) throw authError ?? new Error('Your session expired. Sign in again.');
      const { data, error: queryError } = await supabase
        .from('organizer_applications')
        .select('id, organization_name, experience, website, status, reviewer_note, submitted_at')
        .eq('user_id', authData.user.id)
        .single();
      if (queryError) throw queryError;
      setRecord(data as OrganizerApplicationRecord);
      setNotice('Your application has been submitted for administrator review.');
    } catch (submitError) {
      setError(submitError instanceof Error ? submitError.message : 'Could not submit your application.');
    } finally {
      setSubmitting(false);
    }
  };

  const refreshApplicationStatus = async () => {
    if (!user || !supabase) return;
    setError('');
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user) throw authError ?? new Error('Your session expired. Sign in again.');
      const { data, error: queryError } = await supabase
        .from('organizer_applications')
        .select('id, organization_name, experience, website, status, reviewer_note, submitted_at')
        .eq('user_id', authData.user.id)
        .maybeSingle();
      if (queryError) throw queryError;
      const application = data as OrganizerApplicationRecord | null;
      setRecord(application);
      if (application?.status === 'APPROVED') await hydrateCurrentUser(user);
    } catch (refreshError) {
      setError(refreshError instanceof Error ? refreshError.message : 'Could not refresh organizer application status.');
    }
  };

  const uploadExperienceEvidence = async () => {
    if (!supabase || !user || !record || !evidenceFiles.length) return;
    if (evidenceFiles.some((file) => !evidenceMimeTypes.has(file.type) || file.size > 10 * 1024 * 1024)) {
      setError('Evidence must be a PDF, JPEG, PNG, or WebP file no larger than 10 MB.');
      return;
    }
    if (evidence.length + evidenceFiles.length > 10) {
      setError('Upload no more than 10 pieces of supporting evidence.');
      return;
    }

    setUploadingEvidence(true);
    setError('');
    setNotice('');
    const uploadedPaths: string[] = [];
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user || authData.user.id !== user.id) throw authError ?? new Error('Your session expired. Sign in again.');
      const records = [];
      for (const file of evidenceFiles) {
        const safeName = file.name.replace(/[^\w.-]/g, '_').slice(-140) || 'evidence';
        const path = `${authData.user.id}/${record.id}/${crypto.randomUUID()}-${safeName}`;
        const { error: uploadError } = await supabase.storage.from('organizer-experience-evidence')
          .upload(path, file, { contentType: file.type, cacheControl: '0', upsert: false });
        if (uploadError) throw uploadError;
        uploadedPaths.push(path);
        records.push({
          application_id: record.id,
          user_id: authData.user.id,
          storage_path: path,
          file_name: file.name.slice(0, 200),
          mime_type: file.type,
        });
      }
      const { error: insertError } = await supabase.from('organizer_experience_evidence').insert(records);
      if (insertError) throw insertError;
      setEvidenceFiles([]);
      const { data, error: loadError } = await supabase.from('organizer_experience_evidence')
        .select('id, file_name, status, reviewer_note, created_at')
        .eq('application_id', record.id)
        .order('created_at', { ascending: false });
      if (loadError) throw loadError;
      setEvidence((data ?? []) as ExperienceEvidenceRecord[]);
      setNotice('Supporting evidence uploaded privately for reviewer assessment.');
    } catch (uploadError) {
      const message = uploadError instanceof Error ? uploadError.message : 'Could not upload supporting evidence.';
      if (uploadedPaths.length) {
        const { error: cleanupError } = await supabase.storage.from('organizer-experience-evidence').remove(uploadedPaths);
        setError(cleanupError ? `${message} Uploaded private files could not be cleaned up: ${cleanupError.message}` : message);
      } else {
        setError(message);
      }
    } finally {
      setUploadingEvidence(false);
    }
  };

  const canApply = user?.role === 'USER' && (!record || record.status === 'REJECTED' || record.status === 'NEEDS_INFORMATION');
  const statusClass = record?.status === 'APPROVED'
    ? 'bg-emerald-100 text-emerald-800'
    : record?.status === 'REJECTED'
      ? 'bg-rose-100 text-rose-800'
      : record?.status === 'SUSPENDED'
        ? 'bg-rose-100 text-rose-800'
        : record?.status === 'NEEDS_INFORMATION'
          ? 'bg-sky-100 text-sky-800'
      : 'bg-amber-100 text-amber-800';

  return (
    <main className="min-h-screen bg-slate-50 px-4 pb-24 pt-24 md:px-6 md:pb-10">
      <div className="mx-auto max-w-3xl">
        <p className="tag">Organizer access</p>
        <h1 className="mt-3 text-3xl font-bold text-slate-900">Apply to organize trips</h1>
        <p className="mt-2 text-sm leading-relaxed text-slate-600">
          Tell our administrators about your organization and relevant trip-planning experience. Organizer access is granted only after manual review.
        </p>

        {!supabase && <p role="alert" className="mt-5 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">Supabase is not configured. Applications are unavailable.</p>}
        {error && <p role="alert" className="mt-5 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">{error}</p>}
        {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-200 bg-emerald-50 p-4 text-sm text-emerald-800">{notice}</p>}

        {loading ? <div className="mt-6 rounded-2xl bg-white p-8 text-center text-sm text-slate-500">Checking application status…</div> : (
          <>
            {record && <section className="mt-6 rounded-2xl border border-slate-200 bg-white p-5">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <p className="text-xs font-semibold uppercase tracking-wide text-slate-500">Application status</p>
                  <p className="mt-1 text-sm text-slate-700">Submitted {new Date(record.submitted_at).toLocaleDateString()}</p>
                </div>
                <span className={`rounded-full px-3 py-1.5 text-xs font-bold ${statusClass}`}>{record.status}</span>
              </div>
              {record.reviewer_note && <p className="mt-3 text-sm text-slate-600">Administrator note: {record.reviewer_note}</p>}
              {record.status === 'APPROVED' && (user?.role === 'TRAVEL_AGENT' || user?.role === 'ADMIN')
                ? <p className="mt-3 text-sm text-emerald-800">Organizer access is active. You can now <Link className="font-semibold underline" to="/create-trip">create a trip</Link>.</p>
                : record.status === 'APPROVED' && <div className="mt-3"><p className="text-sm text-emerald-800">Your application is approved. Refresh your account role to activate organizer tools.</p><button type="button" onClick={() => void refreshApplicationStatus()} className="mt-2 text-sm font-semibold text-emerald-700 underline">Refresh account access</button></div>}
              {record.status === 'PENDING' && <div className="mt-3 flex flex-wrap items-center justify-between gap-2"><p className="text-sm text-slate-600">Your application is being reviewed. You will be able to create trips after approval.</p><button type="button" onClick={() => void refreshApplicationStatus()} className="text-sm font-semibold text-emerald-700 underline">Refresh status</button></div>}
              {record.status === 'NEEDS_INFORMATION' && <p className="mt-3 text-sm text-sky-800">Please update the information requested by the administrator and resubmit below.</p>}
              {record.status === 'SUSPENDED' && <p className="mt-3 text-sm text-rose-800">Organizer publishing is suspended. Contact support if you believe this is an error.</p>}
              <div className="mt-5 border-t border-slate-100 pt-4">
                <h3 className="font-semibold text-slate-900">Previous trip evidence</h3>
                <p className="mt-1 text-xs leading-relaxed text-slate-600">Upload relevant trip listings, event pages, testimonials, or supporting documents. Files are private and earn no trust-score credit unless an administrator independently verifies them.</p>
                {evidence.length > 0 && <ul className="mt-3 space-y-2">{evidence.map((item) => <li key={item.id} className="flex flex-wrap items-center justify-between gap-2 rounded-xl bg-slate-50 p-3 text-xs"><span className="truncate font-medium text-slate-700">{item.file_name}</span><span className={`rounded-full px-2.5 py-1 font-bold ${item.status === 'VERIFIED' ? 'bg-emerald-100 text-emerald-800' : item.status === 'REJECTED' ? 'bg-rose-100 text-rose-800' : 'bg-amber-100 text-amber-800'}`}>{item.status}</span>{item.reviewer_note && <span className="w-full text-slate-600">{item.reviewer_note}</span>}</li>)}</ul>}
                {(record.status === 'PENDING' || record.status === 'APPROVED') && <>
                  <input type="file" accept="application/pdf,image/jpeg,image/png,image/webp" multiple disabled={uploadingEvidence} onChange={(event) => {
                    const selected = Array.from(event.target.files ?? []);
                    setEvidenceFiles(selected);
                    setError('');
                  }} className="mt-3 block w-full text-sm text-slate-600 file:mr-3 file:rounded-lg file:border-0 file:bg-emerald-50 file:px-3 file:py-2 file:text-xs file:font-semibold file:text-emerald-800" />
                  {evidenceFiles.length > 0 && <div className="mt-2 flex items-center justify-between gap-3"><span className="text-xs text-slate-500">{evidenceFiles.length} file(s) selected</span><button type="button" disabled={uploadingEvidence} onClick={() => void uploadExperienceEvidence()} className="rounded-full bg-emerald-700 px-4 py-2 text-xs font-semibold text-white disabled:opacity-50">{uploadingEvidence ? 'Uploading privately…' : 'Upload evidence'}</button></div>}
                </>}
              </div>
            </section>}

            {user?.role !== 'USER' && user?.role !== 'TRAVEL_AGENT' && user?.role !== 'ADMIN' && (
              <p role="alert" className="mt-6 rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">Your account is not ready to apply. Complete sign-in and profile setup, then try again.</p>
            )}
            {canApply && <section className="mt-6 space-y-5 rounded-3xl border border-slate-200 bg-white p-5 shadow-sm md:p-7">
              <label className="block text-sm font-medium text-slate-700">
                Organization or organizer name
                <input value={organizationName} onChange={(event) => setOrganizationName(event.target.value)} maxLength={160} disabled={submitting} className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
              </label>
              <label className="block text-sm font-medium text-slate-700">
                Organizing experience and planned trips
                <textarea value={experience} onChange={(event) => setExperience(event.target.value)} minLength={50} maxLength={2000} rows={6} disabled={submitting} placeholder="Describe relevant experience, the types of trips you plan, and how you will support participants." className="mt-2 w-full resize-y rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
                <span className="mt-1 block text-right text-xs text-slate-500">{experience.trim().length}/2000 (minimum 50)</span>
              </label>
              <label className="block text-sm font-medium text-slate-700">
                Website (optional)
                <input type="url" value={website} onChange={(event) => setWebsite(event.target.value)} maxLength={2048} disabled={submitting} placeholder="https://example.com" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
              </label>
              <p className="rounded-xl bg-slate-50 p-4 text-xs leading-relaxed text-slate-600">Applications are reviewed by platform administrators. Do not include identity documents or other sensitive personal information in the description.</p>
              <div className="flex justify-end">
                <button type="button" onClick={() => void submit()} disabled={submitting || !supabase || user?.role !== 'USER'} className="btn-primary px-6 py-3 disabled:opacity-50">{submitting ? 'Submitting…' : record?.status === 'REJECTED' || record?.status === 'NEEDS_INFORMATION' ? 'Resubmit application' : 'Submit application'}</button>
              </div>
            </section>}
          </>
        )}
      </div>
    </main>
  );
}
