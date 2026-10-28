import { useCallback, useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';

type VerificationSubmission = {
  id: string;
  user_id: string;
  legal_name: string;
  aadhaar_last4: string;
  aadhaar_image_path: string;
  selfie_image_path: string;
  submitted_at: string;
};

type ReviewSubmission = VerificationSubmission & { aadhaarUrl: string; selfieUrl: string };
type OrganizerApplication = {
  id: string;
  user_id: string;
  applicant_name: string;
  contact_email: string;
  organization_name: string;
  experience: string;
  website: string | null;
  submitted_at: string;
};
type ReviewAudit = {
  id: string;
  review_type: 'IDENTITY' | 'ORGANIZER';
  subject_id: string;
  actor_id: string;
  previous_status: string;
  new_status: string;
  reviewer_note: string | null;
  created_at: string;
};

export default function AdminDashboard() {
  const [verificationQueue, setVerificationQueue] = useState<ReviewSubmission[]>([]);
  const [verificationLoading, setVerificationLoading] = useState(true);
  const [verificationError, setVerificationError] = useState('');
  const [reviewingId, setReviewingId] = useState('');
  const [reviewNote, setReviewNote] = useState<Record<string, string>>({});
  const [organizerQueue, setOrganizerQueue] = useState<OrganizerApplication[]>([]);
  const [organizerLoading, setOrganizerLoading] = useState(true);
  const [organizerError, setOrganizerError] = useState('');
  const [auditRows, setAuditRows] = useState<ReviewAudit[]>([]);
  const [auditError, setAuditError] = useState('');

  const loadOrganizerQueue = useCallback(async () => {
    if (!supabase) {
      setOrganizerError('Supabase is not configured.');
      setOrganizerLoading(false);
      return;
    }
    setOrganizerLoading(true);
    const { data, error } = await supabase
      .from('organizer_applications')
      .select('id, user_id, applicant_name, contact_email, organization_name, experience, website, submitted_at')
      .eq('status', 'PENDING')
      .order('submitted_at', { ascending: true });
    if (error) {
      setOrganizerError(error.message);
      setOrganizerQueue([]);
    } else {
      setOrganizerError('');
      setOrganizerQueue((data ?? []) as OrganizerApplication[]);
    }
    setOrganizerLoading(false);
  }, []);

  const loadAudit = useCallback(async () => {
    if (!supabase) return;
    const { data, error } = await supabase
      .from('admin_review_audit')
      .select('id, review_type, subject_id, actor_id, previous_status, new_status, reviewer_note, created_at')
      .order('created_at', { ascending: false })
      .limit(20);
    if (error) {
      setAuditError(error.message);
      return;
    }
    setAuditError('');
    setAuditRows((data ?? []) as ReviewAudit[]);
  }, []);

  const loadVerificationQueue = useCallback(async () => {
    const client = supabase;
    if (!client) {
      setVerificationError('Supabase is not configured.');
      setVerificationLoading(false);
      return;
    }
    setVerificationLoading(true);
    const { data, error } = await client
      .from('identity_verifications')
      .select('id, user_id, legal_name, aadhaar_last4, aadhaar_image_path, selfie_image_path, submitted_at')
      .eq('status', 'PENDING')
      .order('submitted_at', { ascending: true });
    if (error) {
      setVerificationError(error.message);
      setVerificationQueue([]);
      setVerificationLoading(false);
      return;
    }

    const signed = await Promise.all((data ?? []).map(async (item) => {
      const [aadhaar, selfie] = await Promise.all([
        client.storage.from('identity-verification').createSignedUrl(item.aadhaar_image_path, 300),
        client.storage.from('identity-verification').createSignedUrl(item.selfie_image_path, 300),
      ]);
      if (aadhaar.error || selfie.error || !aadhaar.data?.signedUrl || !selfie.data?.signedUrl) return null;
      return { ...item, aadhaarUrl: aadhaar.data.signedUrl, selfieUrl: selfie.data.signedUrl } as ReviewSubmission;
    }));
    setVerificationQueue(signed.filter((item): item is ReviewSubmission => item !== null));
    setVerificationError(signed.some((item) => item === null) ? 'One or more private image links could not be generated. Refresh the queue or check Storage policies.' : '');
    setVerificationLoading(false);
  }, []);

  useEffect(() => {
    void loadVerificationQueue();
    void loadOrganizerQueue();
    void loadAudit();
  }, [loadAudit, loadOrganizerQueue, loadVerificationQueue]);

  const reviewVerification = async (submission: ReviewSubmission, status: 'APPROVED' | 'REJECTED') => {
    if (!supabase) return;
    const note = reviewNote[submission.id]?.trim() || '';
    if (status === 'REJECTED' && note.length < 3) {
      setVerificationError('Add a short reason before rejecting an identity submission.');
      return;
    }
    setReviewingId(submission.id);
    setVerificationError('');
    try {
      const { error } = await supabase.rpc('review_identity_verification', {
        p_submission_id: submission.id,
        p_status: status,
        p_note: note || null,
      });
      if (error) {
        setVerificationError(error.message);
      } else {
        setVerificationQueue((current) => current.filter((item) => item.id !== submission.id));
        setReviewNote((current) => { const next = { ...current }; delete next[submission.id]; return next; });
        void loadAudit();
      }
    } catch (error) {
      setVerificationError(error instanceof Error ? error.message : 'Could not save identity review decision.');
    } finally {
      setReviewingId('');
    }
  };

  const reviewOrganizerApplication = async (application: OrganizerApplication, status: 'APPROVED' | 'REJECTED') => {
    if (!supabase) return;
    const note = reviewNote[application.id]?.trim() || '';
    if (status === 'REJECTED' && note.length < 3) {
      setOrganizerError('Add a short reason before rejecting an organizer application.');
      return;
    }
    setReviewingId(application.id);
    setOrganizerError('');
    try {
      const { error } = await supabase.rpc('review_organizer_application', {
        p_application_id: application.id,
        p_status: status,
        p_note: note || null,
      });
      if (error) {
        setOrganizerError(error.message);
      } else {
        setOrganizerQueue((current) => current.filter((item) => item.id !== application.id));
        setReviewNote((current) => { const next = { ...current }; delete next[application.id]; return next; });
        void loadAudit();
      }
    } catch (error) {
      setOrganizerError(error instanceof Error ? error.message : 'Could not save organizer review decision.');
    } finally {
      setReviewingId('');
    }
  };

  return (
    <div className="pt-16 pb-24 md:pb-8 min-h-screen bg-[#FAFAFA]">
      <div className="max-w-6xl mx-auto px-4 md:px-6 py-8">
        <div className="mb-8">
          <p className="tag mb-2">Admin Dashboard</p>
          <h1 className="font-bold text-3xl">Operations and platform health</h1>
        </div>

        <section className="mb-8 rounded-3xl border border-slate-200 bg-white p-5 md:p-6">
          <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
            <div><h2 className="text-lg font-bold text-slate-900">Identity verification review</h2><p className="mt-1 text-sm text-slate-500">Private Aadhaar and selfie images; signed preview links expire after five minutes.</p></div>
            <button type="button" onClick={() => void loadVerificationQueue()} disabled={verificationLoading} className="rounded-full border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700 disabled:opacity-50">{verificationLoading ? 'Refreshing…' : 'Refresh queue'}</button>
          </div>
          {verificationError && <p role="alert" className="mb-4 rounded-xl bg-rose-50 px-4 py-3 text-sm text-rose-700">{verificationError}</p>}
          {verificationLoading ? <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">Loading pending identity reviews…</p> : verificationQueue.length ? <div className="space-y-5">{verificationQueue.map((submission) => <article key={submission.id} className="rounded-2xl border border-slate-200 p-4 md:p-5">
            <div className="flex flex-wrap items-start justify-between gap-3"><div><h3 className="font-semibold text-slate-900">{submission.legal_name}</h3><p className="mt-1 text-xs text-slate-500">Aadhaar ending •••• {submission.aadhaar_last4} · {new Date(submission.submitted_at).toLocaleString()}</p></div><span className="rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold text-amber-800">Pending</span></div>
            <div className="mt-4 grid gap-4 sm:grid-cols-2"><a href={submission.aadhaarUrl} target="_blank" rel="noreferrer" className="group">{submission.aadhaar_image_path.toLowerCase().endsWith('.pdf') ? <div className="flex h-56 flex-col items-center justify-center rounded-xl border border-slate-200 bg-slate-50 text-center"><span className="text-4xl">📄</span><span className="mt-2 text-sm font-semibold text-slate-800">Aadhaar PDF</span><span className="mt-1 text-xs text-emerald-700">Open secure document ↗</span></div> : <img src={submission.aadhaarUrl} alt="Private Aadhaar document preview" className="h-56 w-full rounded-xl border border-slate-200 bg-slate-50 object-contain"/>}<span className="mt-2 block text-xs font-medium text-slate-600">Aadhaar document · secure link</span></a><a href={submission.selfieUrl} target="_blank" rel="noreferrer" className="group"><img src={submission.selfieUrl} alt="Private verification selfie preview" className="h-56 w-full rounded-xl border border-slate-200 bg-slate-50 object-contain"/><span className="mt-2 block text-xs font-medium text-slate-600">Verification selfie · secure link</span></a></div>
            <label className="mt-4 block text-xs font-medium text-slate-600">Review note (required to reject)<input value={reviewNote[submission.id] ?? ''} onChange={(event) => setReviewNote((current) => ({ ...current, [submission.id]: event.target.value }))} maxLength={500} placeholder="Reason shown to the applicant if rejected" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm outline-none focus:border-emerald-500" /></label>
            <div className="mt-4 flex justify-end gap-2"><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewVerification(submission, 'REJECTED')} className="rounded-full border border-rose-200 px-4 py-2 text-sm font-semibold text-rose-700 disabled:opacity-50">{reviewingId === submission.id ? 'Saving…' : 'Reject'}</button><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewVerification(submission, 'APPROVED')} className="rounded-full bg-emerald-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">{reviewingId === submission.id ? 'Saving…' : 'Approve verification'}</button></div>
          </article>)}</div> : <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">No identity submissions are waiting for review.</p>}
          <p className="mt-4 text-xs leading-relaxed text-slate-500">Only authenticated ADMIN accounts can see this queue or review the documents. Verify identity using your organization’s authorized process before approving; do not download or retain copies unnecessarily.</p>
        </section>

        <section className="mb-8 rounded-3xl border border-slate-200 bg-white p-5 md:p-6">
          <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
            <div><h2 className="text-lg font-bold text-slate-900">Organizer applications</h2><p className="mt-1 text-sm text-slate-500">Approval grants the applicant the database-backed TRAVEL_AGENT role.</p></div>
            <button type="button" onClick={() => void loadOrganizerQueue()} disabled={organizerLoading} className="rounded-full border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700 disabled:opacity-50">{organizerLoading ? 'Refreshing…' : 'Refresh queue'}</button>
          </div>
          {organizerError && <p role="alert" className="mb-4 rounded-xl bg-rose-50 px-4 py-3 text-sm text-rose-700">{organizerError}</p>}
          {organizerLoading ? <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">Loading organizer applications…</p> : organizerQueue.length ? <div className="space-y-4">{organizerQueue.map((application) => <article key={application.id} className="rounded-2xl border border-slate-200 p-4 md:p-5">
            <div className="flex flex-wrap items-start justify-between gap-3"><div><h3 className="font-semibold text-slate-900">{application.organization_name}</h3><p className="mt-1 text-sm text-slate-600">{application.applicant_name} · <a className="underline" href={`mailto:${application.contact_email}`}>{application.contact_email}</a></p><p className="mt-1 text-xs text-slate-500">Applicant ID {application.user_id} · Submitted {new Date(application.submitted_at).toLocaleString()}</p></div><span className="rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold text-amber-800">Pending</span></div>
            <p className="mt-4 whitespace-pre-wrap text-sm leading-relaxed text-slate-700">{application.experience}</p>
            {application.website && <a href={application.website} target="_blank" rel="noreferrer" className="mt-3 inline-block text-sm font-medium text-emerald-700 underline">{application.website}</a>}
            <label className="mt-4 block text-xs font-medium text-slate-600">Review note (required to reject)<input value={reviewNote[application.id] ?? ''} onChange={(event) => setReviewNote((current) => ({ ...current, [application.id]: event.target.value }))} maxLength={500} placeholder="Reason shown to the applicant if rejected" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm outline-none focus:border-emerald-500" /></label>
            <div className="mt-4 flex justify-end gap-2"><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewOrganizerApplication(application, 'REJECTED')} className="rounded-full border border-rose-200 px-4 py-2 text-sm font-semibold text-rose-700 disabled:opacity-50">{reviewingId === application.id ? 'Saving…' : 'Reject'}</button><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewOrganizerApplication(application, 'APPROVED')} className="rounded-full bg-emerald-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">{reviewingId === application.id ? 'Saving…' : 'Approve organizer'}</button></div>
          </article>)}</div> : <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">No organizer applications are waiting for review.</p>}
        </section>

        <section className="rounded-3xl border border-slate-200 bg-white p-5 md:p-6">
          <div className="mb-5 flex items-center justify-between gap-3"><div><h2 className="text-lg font-bold text-slate-900">Recent review audit</h2><p className="mt-1 text-sm text-slate-500">Latest 20 administrator decisions for identity and organizer access.</p></div><button type="button" onClick={() => void loadAudit()} className="rounded-full border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700">Refresh</button></div>
          {auditError && <p role="alert" className="mb-4 rounded-xl bg-rose-50 px-4 py-3 text-sm text-rose-700">Could not load review history: {auditError}</p>}
          {!auditError && !auditRows.length ? <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">No review decisions have been recorded.</p> : <div className="space-y-3">{auditRows.map((entry) => <article key={entry.id} className="rounded-xl border border-slate-200 p-4">
            <div className="flex flex-wrap items-center justify-between gap-2"><strong className="text-sm text-slate-800">{entry.review_type === 'IDENTITY' ? 'Identity verification' : 'Organizer application'} · {entry.previous_status} → {entry.new_status}</strong><time className="text-xs text-slate-500">{new Date(entry.created_at).toLocaleString()}</time></div>
            <p className="mt-1 break-all text-xs text-slate-500">Subject {entry.subject_id} · Reviewer {entry.actor_id}</p>
            {entry.reviewer_note && <p className="mt-2 text-sm text-slate-600">{entry.reviewer_note}</p>}
          </article>)}</div>}
        </section>
        <p className="mt-6 rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">Abuse reports, blocking, and operational metrics are not yet connected to this admin view.</p>
      </div>
    </div>
  );
}
