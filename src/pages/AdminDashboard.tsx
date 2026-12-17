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
  status: 'PENDING' | 'APPROVED';
  previous_experience_verified: boolean;
  evidence: OrganizerEvidence[];
};
type OrganizerEvidence = {
  id: string;
  file_name: string;
  mime_type: string;
  storage_path: string;
  status: 'PENDING' | 'VERIFIED' | 'REJECTED';
  reviewer_note: string | null;
  created_at: string;
  signedUrl: string;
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
  const [evidenceNote, setEvidenceNote] = useState<Record<string, string>>({});
  const [reviewReports, setReviewReports] = useState<Array<{
    id: string;
    review_id: string;
    reporter_id: string;
    reason: string;
    created_at: string;
    reviewText: string;
    rating: number;
  }>>([]);
  const [reportError, setReportError] = useState('');
  const [reportNote, setReportNote] = useState<Record<string, string>>({});
  const [reportsLoading, setReportsLoading] = useState(true);

  const loadReviewReports = useCallback(async () => {
    if (!supabase) {
      setReportError('Supabase is not configured.');
      setReportsLoading(false);
      return;
    }
    setReportsLoading(true);
    const { data: reportRows, error: reportsQueryError } = await supabase
      .from('review_reports')
      .select('id, review_id, reporter_id, reason, created_at')
      .eq('status', 'PENDING')
      .order('created_at', { ascending: true });
    if (reportsQueryError) {
      setReportError(`Could not load review reports: ${reportsQueryError.message}`);
      setReviewReports([]);
      setReportsLoading(false);
      return;
    }
    const reports = reportRows ?? [];
    if (!reports.length) {
      setReviewReports([]);
      setReportError('');
      setReportsLoading(false);
      return;
    }
    const { data: reviews, error: reviewsQueryError } = await supabase
      .from('trip_reviews')
      .select('id, review, rating')
      .in('id', reports.map((report) => report.review_id));
    if (reviewsQueryError) {
      setReportError(`Could not load reported review details: ${reviewsQueryError.message}`);
      setReviewReports([]);
      setReportsLoading(false);
      return;
    }
    const reviewMap = new Map((reviews ?? []).map((review) => [review.id, review]));
    setReviewReports(reports.flatMap((report) => {
      const review = reviewMap.get(report.review_id);
      return review ? [{ ...report, reviewText: review.review, rating: review.rating }] : [];
    }));
    setReportError('');
    setReportsLoading(false);
  }, []);

  const loadOrganizerQueue = useCallback(async () => {
    if (!supabase) {
      setOrganizerError('Supabase is not configured.');
      setOrganizerLoading(false);
      return;
    }
    setOrganizerLoading(true);
    const { data, error } = await supabase
      .from('organizer_applications')
      .select('id, user_id, applicant_name, contact_email, organization_name, experience, website, submitted_at, status, previous_experience_verified')
      .in('status', ['PENDING', 'APPROVED'])
      .order('submitted_at', { ascending: true });
    if (error) {
      setOrganizerError(error.message);
      setOrganizerQueue([]);
      setOrganizerLoading(false);
      return;
    }

    const applicationRows = data ?? [];
    const applicationIds = applicationRows.map((application) => application.id);
    const { data: evidenceRows, error: evidenceError } = applicationIds.length
      ? await supabase.from('organizer_experience_evidence')
          .select('id, application_id, file_name, mime_type, storage_path, status, reviewer_note, created_at')
          .in('application_id', applicationIds)
          .order('created_at', { ascending: true })
      : { data: [], error: null };
    if (evidenceError) {
      setOrganizerError(`Could not load private organizer evidence: ${evidenceError.message}`);
      setOrganizerQueue([]);
      setOrganizerLoading(false);
      return;
    }
    const evidenceWithLinks = await Promise.all((evidenceRows ?? []).map(async (item) => {
      const { data: signed, error: signedError } = await supabase!.storage
        .from('organizer-experience-evidence')
        .createSignedUrl(item.storage_path, 300);
      return !signedError && signed?.signedUrl ? { ...item, signedUrl: signed.signedUrl } as OrganizerEvidence & { application_id: string } : null;
    }));
    const evidenceByApplication = new Map<string, OrganizerEvidence[]>();
    for (const item of evidenceWithLinks) {
      if (!item) continue;
      evidenceByApplication.set(item.application_id, [...(evidenceByApplication.get(item.application_id) ?? []), item]);
    }
    setOrganizerError(evidenceWithLinks.some((item) => item === null) ? 'Some private evidence links could not be generated. Refresh or check Storage policies.' : '');
    const applicationsWithEvidence = applicationRows.map((application) => ({
      ...application,
      evidence: evidenceByApplication.get(application.id) ?? [],
    })).filter((application) =>
      application.status === 'PENDING' || application.evidence.some((item) => item.status === 'PENDING'),
    );
    setOrganizerQueue(applicationsWithEvidence as OrganizerApplication[]);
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
    void loadReviewReports();
  }, [loadAudit, loadOrganizerQueue, loadReviewReports, loadVerificationQueue]);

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

  const reviewExperienceEvidence = async (evidence: OrganizerEvidence, status: 'VERIFIED' | 'REJECTED') => {
    if (!supabase) return;
    const reason = evidenceNote[evidence.id]?.trim() ?? '';
    if (reason.length < 3) {
      setOrganizerError('Add a short review note before deciding on experience evidence.');
      return;
    }
    setReviewingId(evidence.id);
    setOrganizerError('');
    const { error } = await supabase.rpc('admin_review_organizer_experience_evidence', {
      p_evidence_id: evidence.id,
      p_status: status,
      p_reason: reason,
    });
    if (error) {
      setOrganizerError(`Could not save evidence review: ${error.message}`);
    } else {
      setEvidenceNote((current) => { const next = { ...current }; delete next[evidence.id]; return next; });
      void loadOrganizerQueue();
      void loadAudit();
    }
    setReviewingId('');
  };

  const moderateReviewReport = async (reportId: string, decision: 'DISMISS' | 'HIDE' | 'REMOVE') => {
    if (!supabase) return;
    const reason = reportNote[reportId]?.trim() ?? '';
    if (reason.length < 3) {
      setReportError('Add a short moderation reason before resolving this report.');
      return;
    }
    setReviewingId(reportId);
    setReportError('');
    const { error } = await supabase.rpc('admin_moderate_trip_review', {
      p_report_id: reportId,
      p_decision: decision,
      p_reason: reason,
    });
    if (error) {
      setReportError(`Could not moderate the reported review: ${error.message}`);
    } else {
      setReportNote((current) => { const next = { ...current }; delete next[reportId]; return next; });
      void loadReviewReports();
      void loadAudit();
    }
    setReviewingId('');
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
          {organizerLoading ? <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">Loading organizer applications and evidence…</p> : organizerQueue.length ? <div className="space-y-4">{organizerQueue.map((application) => <article key={application.id} className="rounded-2xl border border-slate-200 p-4 md:p-5">
            <div className="flex flex-wrap items-start justify-between gap-3"><div><h3 className="font-semibold text-slate-900">{application.organization_name}</h3><p className="mt-1 text-sm text-slate-600">{application.applicant_name} · <a className="underline" href={`mailto:${application.contact_email}`}>{application.contact_email}</a></p><p className="mt-1 text-xs text-slate-500">Applicant ID {application.user_id} · Submitted {new Date(application.submitted_at).toLocaleString()}</p></div><span className={`rounded-full px-3 py-1 text-xs font-semibold ${application.status === 'PENDING' ? 'bg-amber-100 text-amber-800' : 'bg-emerald-100 text-emerald-800'}`}>{application.status === 'PENDING' ? 'Application pending' : 'Approved organizer'}</span></div>
            <p className="mt-4 whitespace-pre-wrap text-sm leading-relaxed text-slate-700">{application.experience}</p>
            {application.website && <a href={application.website} target="_blank" rel="noreferrer" className="mt-3 inline-block text-sm font-medium text-emerald-700 underline">{application.website}</a>}
            <div className="mt-4 rounded-xl bg-slate-50 p-4">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <h4 className="text-sm font-bold text-slate-800">Previous trip evidence</h4>
                <span className={`rounded-full px-2.5 py-1 text-[10px] font-bold ${application.previous_experience_verified ? 'bg-emerald-100 text-emerald-800' : 'bg-slate-200 text-slate-700'}`}>{application.previous_experience_verified ? 'Independently verified' : 'Not verified'}</span>
              </div>
              <p className="mt-1 text-xs text-slate-600">Self-reported experience alone does not count toward organizer trust. Review private evidence below; signed links expire after five minutes.</p>
              {application.evidence.length ? <div className="mt-3 space-y-3">{application.evidence.map((evidence) => (
                <article key={evidence.id} className="rounded-xl border border-slate-200 bg-white p-3">
                  <a href={evidence.signedUrl} target="_blank" rel="noreferrer" className="font-semibold text-sm text-emerald-800 underline">{evidence.file_name} ↗</a>
                  <p className="mt-1 text-[11px] text-slate-500">Status: {evidence.status} · uploaded {new Date(evidence.created_at).toLocaleString()}</p>
                  {evidence.reviewer_note && <p className="mt-1 text-xs text-slate-600">{evidence.reviewer_note}</p>}
                  {evidence.status === 'PENDING' && <>
                    <label className="mt-3 block text-xs font-medium text-slate-600">Evidence review reason
                      <input value={evidenceNote[evidence.id] ?? ''} onChange={(event) => setEvidenceNote((current) => ({ ...current, [evidence.id]: event.target.value }))} maxLength={1000} placeholder="What did you verify from this evidence?" className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2 text-sm" />
                    </label>
                    <div className="mt-3 flex justify-end gap-2">
                      <button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewExperienceEvidence(evidence, 'REJECTED')} className="rounded-full border border-rose-200 px-3 py-1.5 text-xs font-semibold text-rose-700 disabled:opacity-50">Reject evidence</button>
                      <button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewExperienceEvidence(evidence, 'VERIFIED')} className="rounded-full bg-emerald-700 px-3 py-1.5 text-xs font-semibold text-white disabled:opacity-50">{reviewingId === evidence.id ? 'Saving…' : 'Verify evidence'}</button>
                    </div>
                  </>}
                </article>
              ))}</div> : <p className="mt-3 text-xs text-slate-500">No supporting evidence submitted. Do not award experience trust credit based only on the application description.</p>}
            </div>
            {application.status === 'PENDING' && <>
              <label className="mt-4 block text-xs font-medium text-slate-600">Review note (required to reject)<input value={reviewNote[application.id] ?? ''} onChange={(event) => setReviewNote((current) => ({ ...current, [application.id]: event.target.value }))} maxLength={500} placeholder="Reason shown to the applicant if rejected" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm outline-none focus:border-emerald-500" /></label>
              <div className="mt-4 flex justify-end gap-2"><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewOrganizerApplication(application, 'REJECTED')} className="rounded-full border border-rose-200 px-4 py-2 text-sm font-semibold text-rose-700 disabled:opacity-50">{reviewingId === application.id ? 'Saving…' : 'Reject'}</button><button type="button" disabled={Boolean(reviewingId)} onClick={() => void reviewOrganizerApplication(application, 'APPROVED')} className="rounded-full bg-emerald-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">{reviewingId === application.id ? 'Saving…' : 'Approve organizer'}</button></div>
            </>}
          </article>)}</div> : <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">No organizer applications are waiting for review.</p>}
        </section>

        <section className="mb-8 rounded-3xl border border-slate-200 bg-white p-5 md:p-6">
          <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
            <div><h2 className="text-lg font-bold text-slate-900">Reported reviews</h2><p className="mt-1 text-sm text-slate-500">Dismiss reports that do not violate policy, or hide/remove the reported review. Every decision is audited.</p></div>
            <button type="button" onClick={() => void loadReviewReports()} disabled={reportsLoading} className="rounded-full border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-700 disabled:opacity-50">{reportsLoading ? 'Refreshing…' : 'Refresh queue'}</button>
          </div>
          {reportError && <p role="alert" className="mb-4 rounded-xl bg-rose-50 px-4 py-3 text-sm text-rose-700">{reportError}</p>}
          {reportsLoading ? <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">Loading reported reviews…</p> : reviewReports.length ? <div className="space-y-4">{reviewReports.map((report) => <article key={report.id} className="rounded-2xl border border-slate-200 p-4 md:p-5">
            <div className="flex flex-wrap items-center justify-between gap-2"><div><h3 className="font-semibold text-slate-900">Reported participant review · {report.rating}/5 stars</h3><p className="mt-1 text-xs text-slate-500">Report {report.id} · submitted {new Date(report.created_at).toLocaleString()}</p></div><span className="rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold text-amber-800">Pending</span></div>
            <blockquote className="mt-3 whitespace-pre-wrap rounded-xl bg-slate-50 p-4 text-sm leading-relaxed text-slate-700">{report.reviewText}</blockquote>
            <p className="mt-3 text-sm text-slate-800"><strong>Report reason:</strong> {report.reason}</p>
            <p className="mt-1 break-all text-xs text-slate-500">Reporter {report.reporter_id} · Review {report.review_id}</p>
            <label className="mt-4 block text-xs font-medium text-slate-600">Moderation note (required)<input value={reportNote[report.id] ?? ''} onChange={(event) => setReportNote((current) => ({ ...current, [report.id]: event.target.value }))} maxLength={1000} placeholder="Explain the policy decision" className="mt-1.5 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-sm" /></label>
            <div className="mt-4 flex flex-wrap justify-end gap-2">
              <button type="button" disabled={Boolean(reviewingId)} onClick={() => void moderateReviewReport(report.id, 'DISMISS')} className="rounded-full border border-slate-300 px-4 py-2 text-xs font-semibold text-slate-700 disabled:opacity-50">Dismiss report</button>
              <button type="button" disabled={Boolean(reviewingId)} onClick={() => void moderateReviewReport(report.id, 'HIDE')} className="rounded-full border border-amber-300 px-4 py-2 text-xs font-semibold text-amber-800 disabled:opacity-50">Hide review</button>
              <button type="button" disabled={Boolean(reviewingId)} onClick={() => void moderateReviewReport(report.id, 'REMOVE')} className="rounded-full bg-rose-700 px-4 py-2 text-xs font-semibold text-white disabled:opacity-50">{reviewingId === report.id ? 'Saving…' : 'Remove review'}</button>
            </div>
          </article>)}</div> : <p className="rounded-2xl bg-slate-50 p-6 text-center text-sm text-slate-500">No review reports are waiting for moderation.</p>}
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
        <p className="mt-6 rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">Abuse report moderation is connected for participant reviews. Blocking and broader operational metrics are not yet connected to this admin view.</p>
      </div>
    </div>
  );
}
