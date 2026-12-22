import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { hydrateCurrentUser, useCurrentUser } from '../lib/auth';
import { validateOrganizerApplication } from '../lib/organizerApplication';
import { supabase } from '../lib/supabase';

type OrganizerApplicationRecord = {
  id: string;
  applicant_name: string;
  experience: string | null;
  has_previous_experience: boolean;
  driving_relevant: boolean;
  status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'NEEDS_INFORMATION' | 'SUSPENDED';
  reviewer_note: string | null;
  submitted_at: string;
};
type PrivateDetails = {
  legal_name: string;
  residential_address: string;
  registered_email: string;
  primary_mobile: string;
  alternate_mobile: string | null;
  driving_relevant: boolean;
  driving_verification_status: string;
  has_previous_experience: boolean;
  previous_trip_details: string | null;
  aadhaar_verification_status: string;
  pan_verification_status: string;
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
  const [details, setDetails] = useState<PrivateDetails>({
    legal_name: user?.fullName ?? '',
    residential_address: '',
    registered_email: user?.email ?? '',
    primary_mobile: '',
    alternate_mobile: '',
    driving_relevant: false,
    driving_verification_status: 'NOT_REQUIRED',
    has_previous_experience: false,
    previous_trip_details: null,
    aadhaar_verification_status: 'PENDING',
    pan_verification_status: 'PENDING',
  });
  const [declarationAccepted, setDeclarationAccepted] = useState(false);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [evidenceFiles, setEvidenceFiles] = useState<File[]>([]);
  const [evidence, setEvidence] = useState<ExperienceEvidenceRecord[]>([]);
  const [uploadingEvidence, setUploadingEvidence] = useState(false);

  const loadApplication = async (active: () => boolean) => {
    if (!supabase || !user) return;
    const { data: authData, error: authError } = await supabase.auth.getUser();
    if (authError || !authData.user || authData.user.id !== user.id) {
      throw authError ?? new Error('Sign in again to check organizer application status.');
    }
    const { data, error: queryError } = await supabase.from('organizer_applications')
      .select('id, applicant_name, experience, has_previous_experience, driving_relevant, status, reviewer_note, submitted_at')
      .eq('user_id', authData.user.id)
      .maybeSingle();
    if (queryError) throw queryError;
    if (!active()) return;
    const application = data as OrganizerApplicationRecord | null;
    setRecord(application);
    if (!application) {
      setDetails((current) => ({ ...current, legal_name: user.fullName, registered_email: user.email }));
      return;
    }

    const [detailsResult, evidenceResult] = await Promise.all([
      supabase.from('organizer_private_details')
        .select('legal_name, residential_address, registered_email, primary_mobile, alternate_mobile, driving_relevant, driving_verification_status, has_previous_experience, previous_trip_details, aadhaar_verification_status, pan_verification_status')
        .eq('application_id', application.id)
        .maybeSingle(),
      supabase.from('organizer_experience_evidence')
        .select('id, file_name, status, reviewer_note, created_at')
        .eq('application_id', application.id)
        .order('created_at', { ascending: false }),
    ]);
    if (!active()) return;
    if (detailsResult.error) throw detailsResult.error;
    if (evidenceResult.error) throw new Error(`Could not load private experience evidence: ${evidenceResult.error.message}`);
    if (detailsResult.data) setDetails(detailsResult.data as PrivateDetails);
    setEvidence((evidenceResult.data ?? []) as ExperienceEvidenceRecord[]);
    if (application.status === 'APPROVED' && user.role === 'USER') await hydrateCurrentUser(user);
  };

  useEffect(() => {
    let active = true;
    if (!supabase || !user) {
      setLoading(false);
      return () => { active = false; };
    }
    void loadApplication(() => active).catch((loadError: unknown) => {
      if (!active) return;
      setError(loadError instanceof Error ? loadError.message : 'Could not load organizer application status.');
    }).finally(() => {
      if (active) setLoading(false);
    });
    return () => { active = false; };
  }, [user]);

  const setDetail = <Key extends keyof PrivateDetails>(key: Key, value: PrivateDetails[Key]) => {
    setDetails((current) => ({ ...current, [key]: value }));
  };

  const submit = async () => {
    setError('');
    setNotice('');
    if (!supabase || !user) {
      setError('Sign in before applying for organizer access.');
      return;
    }
    const validationMessage = validateOrganizerApplication({
      legalName: details.legal_name,
      residentialAddress: details.residential_address,
      registeredEmail: details.registered_email,
      accountEmail: user.email,
      primaryMobile: details.primary_mobile,
      alternateMobile: details.alternate_mobile ?? '',
      drivingRelevant: details.driving_relevant,
      hasPreviousExperience: details.has_previous_experience,
      previousTripDetails: details.previous_trip_details ?? '',
      declarationAccepted,
    });
    if (validationMessage) {
      setError(validationMessage);
      return;
    }

    setSubmitting(true);
    try {
      const { error: submitError } = await supabase.rpc('submit_trip_organizer_application', {
        p_details: {
          legal_name: details.legal_name.trim(),
          residential_address: details.residential_address.trim(),
          registered_email: details.registered_email.trim(),
          primary_mobile: details.primary_mobile.trim(),
          alternate_mobile: details.alternate_mobile?.trim() || null,
          driving_relevant: details.driving_relevant,
          has_previous_experience: details.has_previous_experience,
          previous_trip_details: details.has_previous_experience ? details.previous_trip_details?.trim() || null : null,
          declaration_accepted: declarationAccepted,
        },
      });
      if (submitError) throw submitError;
      await loadApplication(() => true);
      setNotice('Your individual Trip Organizer application has been submitted for review.');
      setDeclarationAccepted(false);
    } catch (submitError) {
      setError(submitError instanceof Error ? submitError.message : 'Could not submit your application.');
    } finally {
      setSubmitting(false);
    }
  };

  const refreshApplicationStatus = async () => {
    setError('');
    try {
      await loadApplication(() => true);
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
      await loadApplication(() => true);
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

  const canApply = user?.role === 'USER' && user.accountType === 'USER'
    && (!record || record.status === 'REJECTED' || record.status === 'NEEDS_INFORMATION');
  const statusClass = record?.status === 'APPROVED'
    ? 'bg-emerald-100 text-emerald-800'
    : record?.status === 'REJECTED' || record?.status === 'SUSPENDED'
      ? 'bg-rose-100 text-rose-800'
      : record?.status === 'NEEDS_INFORMATION'
        ? 'bg-sky-100 text-sky-800'
        : 'bg-amber-100 text-amber-800';

  return (
    <main className="min-h-screen bg-slate-50 px-4 pb-24 pt-24 md:px-6 md:pb-10">
      <div className="mx-auto max-w-3xl">
        <p className="tag">Individual organizer access</p>
        <h1 className="mt-3 text-3xl font-bold text-slate-900">Apply to organize trips</h1>
        <p className="mt-2 text-sm leading-relaxed text-slate-600">
          This application is for an individual traveler, not a travel agency. Previous organizing experience is welcome but not required; every application is reviewed before publishing access is granted.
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
                <span className={`rounded-full px-3 py-1.5 text-xs font-bold ${statusClass}`}>{record.status.replace(/_/g, ' ')}</span>
              </div>
              {record.reviewer_note && <p className="mt-3 text-sm text-slate-600">Administrator note: {record.reviewer_note}</p>}
              {record.status === 'APPROVED' && (user?.role === 'TRIP_ORGANIZER' || user?.role === 'TRAVEL_AGENT' || user?.role === 'ADMIN')
                ? <p className="mt-3 text-sm text-emerald-800">Organizer access is active. You can now <Link className="font-semibold underline" to="/create-trip">create a trip</Link>.</p>
                : record.status === 'APPROVED' && <div className="mt-3"><p className="text-sm text-emerald-800">Your application is approved. Refresh your account role to activate organizer tools.</p><button type="button" onClick={() => void refreshApplicationStatus()} className="mt-2 text-sm font-semibold text-emerald-700 underline">Refresh account access</button></div>}
              {record.status === 'PENDING' && <div className="mt-3 flex flex-wrap items-center justify-between gap-2"><p className="text-sm text-slate-600">Your application is being reviewed. Publishing remains disabled until review and required identity verification are complete.</p><button type="button" onClick={() => void refreshApplicationStatus()} className="text-sm font-semibold text-emerald-700 underline">Refresh status</button></div>}
              {record.status === 'NEEDS_INFORMATION' && <p className="mt-3 text-sm text-sky-800">Please update the information requested by the administrator and resubmit below.</p>}
              {record.status === 'SUSPENDED' && <p className="mt-3 text-sm text-rose-800">Organizer publishing is suspended. Contact support if you believe this is an error.</p>}

              <div className="mt-5 rounded-xl border border-amber-200 bg-amber-50 p-4">
                <h3 className="text-sm font-semibold text-amber-950">Identity verification</h3>
                <p className="mt-1 text-sm leading-relaxed text-amber-900">
                  Aadhaar: {details.aadhaar_verification_status} · PAN: {details.pan_verification_status} · Driving permit: {details.driving_relevant ? details.driving_verification_status : 'Not required'}. Authorized provider verification is not configured yet, so we are not collecting identity numbers or documents and approval cannot be granted until that integration is available.
                </p>
              </div>

              <div className="mt-5 border-t border-slate-100 pt-4">
                <h3 className="font-semibold text-slate-900">Previous trip evidence</h3>
                <p className="mt-1 text-xs leading-relaxed text-slate-600">Supporting evidence is optional. Files remain private and receive no trust-score credit unless an administrator independently verifies them.</p>
                {evidence.length > 0 && <ul className="mt-3 space-y-2">{evidence.map((item) => <li key={item.id} className="flex flex-wrap items-center justify-between gap-2 rounded-xl bg-slate-50 p-3 text-xs"><span className="truncate font-medium text-slate-700">{item.file_name}</span><span className={`rounded-full px-2.5 py-1 font-bold ${item.status === 'VERIFIED' ? 'bg-emerald-100 text-emerald-800' : item.status === 'REJECTED' ? 'bg-rose-100 text-rose-800' : 'bg-amber-100 text-amber-800'}`}>{item.status}</span>{item.reviewer_note && <span className="w-full text-slate-600">{item.reviewer_note}</span>}</li>)}</ul>}
                {(record.status === 'PENDING' || record.status === 'APPROVED' || record.status === 'NEEDS_INFORMATION') && <>
                  <input type="file" accept="application/pdf,image/jpeg,image/png,image/webp" multiple disabled={uploadingEvidence} onChange={(event) => {
                    setEvidenceFiles(Array.from(event.target.files ?? []));
                    setError('');
                  }} className="mt-3 block w-full text-sm text-slate-600 file:mr-3 file:rounded-lg file:border-0 file:bg-emerald-50 file:px-3 file:py-2 file:text-xs file:font-semibold file:text-emerald-800" />
                  {evidenceFiles.length > 0 && <div className="mt-2 flex items-center justify-between gap-3"><span className="text-xs text-slate-500">{evidenceFiles.length} file(s) selected</span><button type="button" disabled={uploadingEvidence} onClick={() => void uploadExperienceEvidence()} className="rounded-full bg-emerald-700 px-4 py-2 text-xs font-semibold text-white disabled:opacity-50">{uploadingEvidence ? 'Uploading privately…' : 'Upload evidence'}</button></div>}
                </>}
              </div>
            </section>}

            {user?.role !== 'USER' && user?.role !== 'TRIP_ORGANIZER' && user?.role !== 'TRAVEL_AGENT' && user?.role !== 'ADMIN' && (
              <p role="alert" className="mt-6 rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">Your account is not ready to apply. Complete sign-in and profile setup, then try again.</p>
            )}
            {canApply && <section className="mt-6 space-y-5 rounded-3xl border border-slate-200 bg-white p-5 shadow-sm md:p-7">
              <h2 className="text-lg font-semibold text-slate-900">Applicant details</h2>
              <label className="block text-sm font-medium text-slate-700">Full legal name
                <input value={details.legal_name} onChange={(event) => setDetail('legal_name', event.target.value)} maxLength={160} disabled={submitting} autoComplete="name" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
              </label>
              <label className="block text-sm font-medium text-slate-700">Residential address
                <textarea value={details.residential_address} onChange={(event) => setDetail('residential_address', event.target.value)} maxLength={1000} rows={3} disabled={submitting} autoComplete="street-address" className="mt-2 w-full resize-y rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
              </label>
              <div className="grid gap-5 md:grid-cols-2">
                <label className="block text-sm font-medium text-slate-700">Registered email
                  <input type="email" value={details.registered_email} onChange={(event) => setDetail('registered_email', event.target.value)} maxLength={254} disabled={submitting} autoComplete="email" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
                </label>
                <label className="block text-sm font-medium text-slate-700">Primary mobile
                  <input type="tel" value={details.primary_mobile} onChange={(event) => setDetail('primary_mobile', event.target.value)} maxLength={32} disabled={submitting} autoComplete="tel" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
                </label>
                <label className="block text-sm font-medium text-slate-700">Alternate mobile (optional)
                  <input type="tel" value={details.alternate_mobile ?? ''} onChange={(event) => setDetail('alternate_mobile', event.target.value)} maxLength={32} disabled={submitting} className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
                </label>
              </div>

              <fieldset className="space-y-3 rounded-xl border border-slate-200 p-4">
                <legend className="px-1 text-sm font-semibold text-slate-800">Trip organizer information</legend>
                <label className="flex items-start gap-3 text-sm text-slate-700">
                  <input type="checkbox" checked={details.driving_relevant} onChange={(event) => setDetail('driving_relevant', event.target.checked)} disabled={submitting} className="mt-1 h-4 w-4 accent-emerald-600" />
                  <span>Driving is relevant to the trips I intend to organize. If required for a trip, I agree to complete driving-permit verification before publishing it.</span>
                </label>
                <label className="flex items-start gap-3 text-sm text-slate-700">
                  <input type="checkbox" checked={details.has_previous_experience} onChange={(event) => setDetail('has_previous_experience', event.target.checked)} disabled={submitting} className="mt-1 h-4 w-4 accent-emerald-600" />
                  <span>I have previous trip-organizing experience (optional).</span>
                </label>
                {details.has_previous_experience && <label className="block text-sm font-medium text-slate-700">Briefly describe your previous trips (optional)
                  <textarea value={details.previous_trip_details ?? ''} onChange={(event) => setDetail('previous_trip_details', event.target.value)} maxLength={2000} rows={4} disabled={submitting} placeholder="Share the trip type, your role, and approximate dates. Do not include identity numbers." className="mt-2 w-full resize-y rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500 disabled:bg-slate-100" />
                  <span className="mt-1 block text-right text-xs text-slate-500">{(details.previous_trip_details ?? '').length}/2000</span>
                </label>}
              </fieldset>

              <div className="rounded-xl bg-slate-50 p-4 text-xs leading-relaxed text-slate-600">
                Identity provider integration is not configured. Do not enter Aadhaar/PAN numbers or upload identity documents here. Identity verification will remain pending until an authorized provider returns verified results. This application does not create or alter any travel-agency account.
              </div>
              <label className="flex items-start gap-3 text-sm leading-relaxed text-slate-700">
                <input type="checkbox" checked={declarationAccepted} onChange={(event) => setDeclarationAccepted(event.target.checked)} disabled={submitting} className="mt-1 h-4 w-4 shrink-0 accent-emerald-600" />
                <span>I confirm these details are accurate, I am applying as an individual trip organizer, and I will follow platform safety requirements. I understand this application does not grant publishing access until all required checks are completed.</span>
              </label>
              <div className="flex justify-end">
                <button type="button" onClick={() => void submit()} disabled={submitting || !supabase || user?.role !== 'USER'} className="btn-primary px-6 py-3 disabled:opacity-50">{submitting ? 'Submitting…' : record ? 'Resubmit application' : 'Submit application'}</button>
              </div>
            </section>}
          </>
        )}
      </div>
    </main>
  );
}
