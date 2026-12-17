import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router';
import { useCurrentUser } from '../lib/auth';
import { supabase } from '../lib/supabase';

type AgencyRecord = {
  id: string;
  legal_business_name: string;
  display_name: string;
  gstin: string;
  pan_or_business_id: string | null;
  business_registration_id: string | null;
  registered_address: string;
  representative_name: string;
  business_email: string;
  business_phone: string;
  website: string | null;
  social_links: string[];
  status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'NEEDS_INFORMATION' | 'SUSPENDED';
  reviewer_note: string | null;
  submitted_at: string;
};

type AgencyDocument = {
  file: File;
  documentType: 'BUSINESS_REGISTRATION' | 'GST_CERTIFICATE' | 'PAN' | 'OTHER';
};

type AgencyForm = {
  legalBusinessName: string;
  displayName: string;
  gstin: string;
  panOrBusinessId: string;
  businessRegistrationId: string;
  registeredAddress: string;
  representativeName: string;
  businessEmail: string;
  businessPhone: string;
  website: string;
  socialLinks: string;
};

const emptyForm: AgencyForm = {
  legalBusinessName: '',
  displayName: '',
  gstin: '',
  panOrBusinessId: '',
  businessRegistrationId: '',
  registeredAddress: '',
  representativeName: '',
  businessEmail: '',
  businessPhone: '',
  website: '',
  socialLinks: '',
};

const acceptedMimeTypes = new Set(['application/pdf', 'image/jpeg', 'image/png', 'image/webp']);

export default function AgencyApplication() {
  const user = useCurrentUser();
  const [agency, setAgency] = useState<AgencyRecord | null>(null);
  const [form, setForm] = useState(emptyForm);
  const [documents, setDocuments] = useState<AgencyDocument[]>([]);
  const [termsAccepted, setTermsAccepted] = useState(false);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const loadAgency = useCallback(async () => {
    if (!supabase || !user) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setError('');
    const { data: authData, error: authError } = await supabase.auth.getUser();
    if (authError || !authData.user) {
      setError(authError?.message ?? 'Sign in again to check your agency application.');
      setLoading(false);
      return;
    }
    const { data, error: queryError } = await supabase
      .from('agency_profiles')
      .select('id, legal_business_name, display_name, gstin, pan_or_business_id, business_registration_id, registered_address, representative_name, business_email, business_phone, website, social_links, status, reviewer_note, submitted_at')
      .eq('owner_user_id', authData.user.id)
      .maybeSingle();
    if (queryError) {
      setError(`Could not load agency profile: ${queryError.message}`);
      setLoading(false);
      return;
    }
    if (data) {
      const record = data as AgencyRecord;
      setAgency(record);
      setForm({
        legalBusinessName: record.legal_business_name,
        displayName: record.display_name,
        gstin: record.gstin,
        panOrBusinessId: record.pan_or_business_id ?? '',
        businessRegistrationId: record.business_registration_id ?? '',
        registeredAddress: record.registered_address,
        representativeName: record.representative_name,
        businessEmail: record.business_email,
        businessPhone: record.business_phone,
        website: record.website ?? '',
        socialLinks: (record.social_links ?? []).join('\n'),
      });
    } else {
      setAgency(null);
    }
    setLoading(false);
  }, [user]);

  useEffect(() => { void loadAgency(); }, [loadAgency]);

  const registrationProofCount = useMemo(
    () => documents.filter((document) => document.documentType === 'BUSINESS_REGISTRATION').length,
    [documents],
  );
  const totalFileSize = useMemo(
    () => documents.reduce((total, document) => total + document.file.size, 0),
    [documents],
  );

  const setField = (field: keyof AgencyForm, value: string) => {
    setForm((current) => ({ ...current, [field]: value }));
  };

  const addFiles = (files: FileList | null, documentType: AgencyDocument['documentType']) => {
    if (!files) return;
    setError('');
    const next = Array.from(files).map((file) => ({ file, documentType }));
    if (documents.length + next.length > 10) {
      setError('Upload no more than 10 documents.');
      return;
    }
    if (next.some(({ file }) => !acceptedMimeTypes.has(file.type) || file.size > 10 * 1024 * 1024)) {
      setError('Documents must be PDF, JPEG, PNG, or WebP files no larger than 10 MB each.');
      return;
    }
    if (totalFileSize + next.reduce((total, document) => total + document.file.size, 0) > 30 * 1024 * 1024) {
      setError('The combined upload size cannot exceed 30 MB.');
      return;
    }
    setDocuments((current) => [...current, ...next]);
  };

  const submit = async () => {
    setError('');
    setNotice('');
    if (!supabase || !user) {
      setError('Sign in before submitting an agency application.');
      return;
    }
    const gstin = form.gstin.trim().toUpperCase();
    if (form.legalBusinessName.trim().length < 2 || form.displayName.trim().length < 2
      || !/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/.test(gstin)
      || form.registeredAddress.trim().length < 10
      || form.representativeName.trim().length < 2
      || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(form.businessEmail.trim())
      || form.businessPhone.trim().length < 7
      || (form.website.trim() && !/^https?:\/\//i.test(form.website.trim()))) {
      setError('Check the required business details and enter a valid GSTIN, business email, and website URL.');
      return;
    }
    if (!termsAccepted) {
      setError('Accept the agency terms before submitting.');
      return;
    }
    if (registrationProofCount < 1) {
      setError('Upload at least one business registration proof document.');
      return;
    }

    setSubmitting(true);
    const uploadedPaths: string[] = [];
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user || authData.user.id !== user.id) {
        throw authError ?? new Error('Your session expired. Sign in again.');
      }
      const agencyId = agency?.id ?? crypto.randomUUID();
      const uploadedDocuments: Array<{
        document_type: AgencyDocument['documentType'];
        storage_path: string;
        original_file_name: string;
      }> = [];
      for (const document of documents) {
        const safeName = document.file.name.replace(/[^\w.-]/g, '_').slice(-140) || 'document';
        const path = `${authData.user.id}/${agencyId}/${crypto.randomUUID()}-${safeName}`;
        const { error: uploadError } = await supabase.storage
          .from('agency-verification')
          .upload(path, document.file, { contentType: document.file.type, upsert: false });
        if (uploadError) throw uploadError;
        uploadedPaths.push(path);
        uploadedDocuments.push({
          document_type: document.documentType,
          storage_path: path,
          original_file_name: document.file.name.slice(0, 200),
        });
      }

      const { error: submitError } = await supabase.rpc('submit_agency_application', {
        p_agency_id: agencyId,
        p_legal_business_name: form.legalBusinessName.trim(),
        p_display_name: form.displayName.trim(),
        p_gstin: gstin,
        p_pan_or_business_id: form.panOrBusinessId.trim() || null,
        p_business_registration_id: form.businessRegistrationId.trim() || null,
        p_registered_address: form.registeredAddress.trim(),
        p_representative_name: form.representativeName.trim(),
        p_business_email: form.businessEmail.trim().toLowerCase(),
        p_business_phone: form.businessPhone.trim(),
        p_website: form.website.trim() || null,
        p_social_links: form.socialLinks.split(/\r?\n/).map((link) => link.trim()).filter(Boolean),
        p_terms_accepted: termsAccepted,
        p_documents: uploadedDocuments,
      });
      if (submitError) {
        const { error: cleanupError } = await supabase.storage.from('agency-verification').remove(uploadedPaths);
        if (cleanupError) {
          throw new Error(`${submitError.message} Uploaded private files could not be cleaned up: ${cleanupError.message}`);
        }
        throw submitError;
      }
      setDocuments([]);
      setTermsAccepted(false);
      setNotice('Your agency application and private documents have been submitted for manual review.');
      await loadAgency();
    } catch (submitError) {
      const message = submitError instanceof Error ? submitError.message : 'Could not submit the agency application.';
      if (uploadedPaths.length && !message.includes('Uploaded private files could not be cleaned up')) {
        const { error: cleanupError } = await supabase.storage.from('agency-verification').remove(uploadedPaths);
        setError(cleanupError
          ? `${message} Uploaded private files could not be cleaned up: ${cleanupError.message}`
          : message);
      } else {
        setError(message);
      }
    } finally {
      setSubmitting(false);
    }
  };

  const canApply = !agency || agency.status === 'REJECTED' || agency.status === 'NEEDS_INFORMATION';
  const statusClass = agency?.status === 'APPROVED'
    ? 'bg-emerald-100 text-emerald-800'
    : agency?.status === 'REJECTED' || agency?.status === 'SUSPENDED'
      ? 'bg-rose-100 text-rose-800'
      : agency?.status === 'NEEDS_INFORMATION'
        ? 'bg-sky-100 text-sky-800'
      : 'bg-amber-100 text-amber-800';

  return (
    <main className="min-h-screen bg-slate-50 px-4 pb-24 pt-24 md:px-6 md:pb-10">
      <div className="mx-auto max-w-4xl">
        <p className="tag">Travel agency</p>
        <h1 className="mt-3 text-3xl font-bold text-slate-900">Register an agency</h1>
        <p className="mt-2 max-w-3xl text-sm leading-relaxed text-slate-600">
          Agencies are separate business profiles. TripMates manually reviews business details and private documents; no identity or business verification is claimed until review is completed.
        </p>
        {!supabase && <Notice tone="error">Supabase is not configured. Agency applications are unavailable.</Notice>}
        {error && <Notice tone="error">{error}</Notice>}
        {notice && <Notice tone="success">{notice}</Notice>}

        {loading ? <div className="mt-6 rounded-2xl bg-white p-8 text-center text-sm text-slate-500">Checking agency status…</div> : (
          <>
            {agency && (
              <section className="mt-6 rounded-2xl border border-slate-200 bg-white p-5 md:p-6">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div>
                    <p className="text-xs font-semibold uppercase tracking-wide text-slate-500">Agency profile</p>
                    <h2 className="mt-1 text-xl font-bold text-slate-900">{agency.display_name}</h2>
                    <p className="mt-1 text-sm text-slate-600">{agency.legal_business_name}</p>
                  </div>
                  <span className={`rounded-full px-3 py-1.5 text-xs font-bold ${statusClass}`}>{agency.status}</span>
                </div>
                <dl className="mt-4 grid gap-3 text-sm sm:grid-cols-2">
                  <Detail label="GSTIN" value={agency.gstin} />
                  <Detail label="Representative" value={agency.representative_name} />
                  <Detail label="Business email" value={agency.business_email} />
                  <Detail label="Business phone" value={agency.business_phone} />
                </dl>
                <p className="mt-4 text-xs text-slate-500">Application submitted {new Date(agency.submitted_at).toLocaleString()}</p>
                {agency.reviewer_note && <p className="mt-3 rounded-xl bg-rose-50 p-3 text-sm text-rose-800">Administrator note: {agency.reviewer_note}</p>}
                {agency.status === 'PENDING' && <p className="mt-3 text-sm text-slate-600">Your documents are private and waiting for manual administrator review.</p>}
                {agency.status === 'NEEDS_INFORMATION' && <p className="mt-3 text-sm text-sky-800">Please update the information requested by the administrator and resubmit below.</p>}
                {agency.status === 'APPROVED' && <div className="mt-3 space-y-2"><p className="text-sm text-emerald-800">Agency publishing is enabled within the beta allowance. No subscription payments are collected.</p><Link to={`/agencies/${agency.id}`} className="inline-flex rounded-full border border-emerald-200 px-4 py-2 text-sm font-semibold text-emerald-800 hover:bg-emerald-50">View public agency profile &amp; reviews</Link></div>}
                {agency.status === 'SUSPENDED' && <p className="mt-3 text-sm text-rose-800">Agency publishing is paused. Contact support if you believe this is an error.</p>}
              </section>
            )}

            {canApply && (
              <section className="mt-6 rounded-3xl border border-slate-200 bg-white p-5 shadow-sm md:p-7">
                {(agency?.status === 'REJECTED' || agency?.status === 'NEEDS_INFORMATION') && <p className="mb-5 rounded-xl bg-amber-50 p-3 text-sm text-amber-900">Update the requested information and submit a new application. Your previous decision remains in the audit history.</p>}
                <div className="grid gap-5 md:grid-cols-2">
                  <Field label="Legal business name" value={form.legalBusinessName} onChange={(value) => setField('legalBusinessName', value)} maxLength={200} required />
                  <Field label="Agency display name" value={form.displayName} onChange={(value) => setField('displayName', value)} maxLength={120} required />
                  <Field label="GSTIN" value={form.gstin} onChange={(value) => setField('gstin', value.toUpperCase())} maxLength={15} required />
                  <Field label="PAN or business identification (if applicable)" value={form.panOrBusinessId} onChange={(value) => setField('panOrBusinessId', value.toUpperCase())} maxLength={40} />
                  <Field label="Business registration number (optional)" value={form.businessRegistrationId} onChange={(value) => setField('businessRegistrationId', value)} maxLength={100} />
                  <Field label="Authorised representative" value={form.representativeName} onChange={(value) => setField('representativeName', value)} maxLength={160} required />
                  <Field label="Business email" type="email" value={form.businessEmail} onChange={(value) => setField('businessEmail', value)} maxLength={254} required />
                  <Field label="Business phone" type="tel" value={form.businessPhone} onChange={(value) => setField('businessPhone', value)} maxLength={32} required />
                  <Field label="Website (optional)" type="url" value={form.website} onChange={(value) => setField('website', value)} maxLength={2048} />
                  <label className="text-sm font-medium text-slate-700">
                    Registered business address
                    <textarea value={form.registeredAddress} onChange={(event) => setField('registeredAddress', event.target.value)} maxLength={1000} rows={3} required className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500" />
                  </label>
                  <label className="text-sm font-medium text-slate-700">
                    Website/social links (optional, one URL per line)
                    <textarea value={form.socialLinks} onChange={(event) => setField('socialLinks', event.target.value)} maxLength={3000} rows={3} placeholder="https://…" className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500" />
                  </label>
                </div>

                <div className="mt-6 grid gap-5 md:grid-cols-2">
                  <FilePicker label="Business registration proof (required)" onChange={(files) => addFiles(files, 'BUSINESS_REGISTRATION')} />
                  <FilePicker label="GST certificate (optional)" onChange={(files) => addFiles(files, 'GST_CERTIFICATE')} />
                  <FilePicker label="PAN/business ID proof (optional)" onChange={(files) => addFiles(files, 'PAN')} />
                  <FilePicker label="Other supporting documents (optional)" onChange={(files) => addFiles(files, 'OTHER')} />
                </div>
                {documents.length > 0 && (
                  <ul className="mt-4 space-y-2 rounded-xl bg-slate-50 p-4 text-sm">
                    {documents.map((document, index) => (
                      <li key={`${document.file.name}-${index}`} className="flex items-center justify-between gap-3">
                        <span className="truncate">{document.file.name} <span className="text-xs text-slate-500">({document.documentType.replace(/_/g, ' ')})</span></span>
                        <button type="button" disabled={submitting} onClick={() => setDocuments((current) => current.filter((_, itemIndex) => itemIndex !== index))} className="shrink-0 text-xs font-semibold text-rose-700 underline">Remove</button>
                      </li>
                    ))}
                    <li className="text-xs text-slate-500">{(totalFileSize / (1024 * 1024)).toFixed(1)} MB total · private uploads</li>
                  </ul>
                )}
                <label className="mt-5 flex items-start gap-3 rounded-xl border border-slate-200 p-4 text-sm text-slate-700">
                  <input type="checkbox" checked={termsAccepted} onChange={(event) => setTermsAccepted(event.target.checked)} className="mt-1 accent-emerald-600" />
                  <span>I confirm that I am authorised to submit this application and accept the TripMates agency terms for manual review and beta publishing.</span>
                </label>
                <p className="mt-4 text-xs leading-relaxed text-slate-500">Documents are stored in a private bucket. Access is limited to this agency's representatives and authorised administrators through short-lived signed links. Never upload documents you are not authorised to share.</p>
                <div className="mt-6 flex flex-wrap items-center justify-between gap-3">
                  <Link to="/support" className="text-sm font-semibold text-slate-600 underline">Questions? Contact support</Link>
                  <button type="button" onClick={() => void submit()} disabled={submitting || !supabase} className="btn-primary px-6 py-3 disabled:opacity-50">
                    {submitting ? 'Submitting securely…' : agency?.status === 'REJECTED' || agency?.status === 'NEEDS_INFORMATION' ? 'Resubmit agency application' : 'Submit for manual review'}
                  </button>
                </div>
              </section>
            )}
          </>
        )}
      </div>
    </main>
  );
}

function Field({ label, value, onChange, maxLength, type = 'text', required = false }: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  maxLength: number;
  type?: string;
  required?: boolean;
}) {
  return (
    <label className="text-sm font-medium text-slate-700">
      {label}
      <input type={type} value={value} onChange={(event) => onChange(event.target.value)} maxLength={maxLength} required={required} className="mt-2 w-full rounded-xl border border-slate-200 px-4 py-3 outline-none focus:border-emerald-500" />
    </label>
  );
}

function FilePicker({ label, onChange }: { label: string; onChange: (files: FileList | null) => void }) {
  return (
    <label className="rounded-xl border border-dashed border-slate-300 p-4 text-sm font-medium text-slate-700">
      {label}
      <input type="file" accept=".pdf,.jpg,.jpeg,.png,.webp" multiple onChange={(event) => { onChange(event.target.files); event.currentTarget.value = ''; }} className="mt-2 block w-full text-xs text-slate-500 file:mr-3 file:rounded-lg file:border-0 file:bg-emerald-50 file:px-3 file:py-2 file:text-xs file:font-semibold file:text-emerald-800" />
      <span className="mt-2 block text-xs text-slate-500">PDF, JPG, PNG, or WebP · up to 10 MB each</span>
    </label>
  );
}

function Detail({ label, value }: { label: string; value: string }) {
  return <div><dt className="text-xs text-slate-500">{label}</dt><dd className="mt-1 break-words font-medium text-slate-800">{value}</dd></div>;
}

function Notice({ tone, children }: { tone: 'error' | 'success'; children: string }) {
  return <p role={tone === 'error' ? 'alert' : 'status'} className={`mt-5 rounded-xl border p-4 text-sm ${tone === 'error' ? 'border-rose-200 bg-rose-50 text-rose-800' : 'border-emerald-200 bg-emerald-50 text-emerald-800'}`}>{children}</p>;
}
