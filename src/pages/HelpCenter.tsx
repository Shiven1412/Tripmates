import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { useSearchParams } from 'react-router';
import { supabase } from '../lib/supabase';

type SupportRow = { id: string; category: string; subject: string; status: string; created_at: string };
type ReportRow = { id: string; category: string; status: string; severity: string; created_at: string };
type SupportEvent = { id: string; case_id: string; event_type: string; body: string | null; created_at: string };

function supportEventsFrom(value: unknown): SupportEvent[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is SupportEvent =>
    typeof item === 'object' && item !== null
    && 'id' in item && typeof item.id === 'string'
    && 'case_id' in item && typeof item.case_id === 'string'
    && 'event_type' in item && typeof item.event_type === 'string',
  );
}

export default function HelpCenter({ mode }: { mode: 'support' | 'report' }) {
  const [searchParams] = useSearchParams();
  const reportedUserId = searchParams.get('user') ?? '';
  const reportedTripId = searchParams.get('trip') ?? '';
  const [supportCases, setSupportCases] = useState<SupportRow[]>([]);
  const [reports, setReports] = useState<ReportRow[]>([]);
  const [supportEvents, setSupportEvents] = useState<Record<string, SupportEvent[]>>({});
  const [replyText, setReplyText] = useState<Record<string, string>>({});
  const [replyingId, setReplyingId] = useState('');
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [errorMessage, setErrorMessage] = useState('');
  const [successMessage, setSuccessMessage] = useState('');

  const load = useCallback(async () => {
    if (!supabase) {
      setLoading(false);
      setErrorMessage('Supabase is not configured.');
      return;
    }
    setLoading(true);
    if (mode === 'support') {
      const { data, error } = await supabase.from('support_cases')
        .select('id, category, subject, status, created_at')
        .order('created_at', { ascending: false }).limit(50);
      if (error) setErrorMessage(`Could not load your support cases: ${error.message}`);
      else {
        const caseRows = (data ?? []) as SupportRow[];
        const caseIds = caseRows.map((item) => item.id);
        const { data: eventRows, error: eventError } = caseIds.length
          ? await supabase.from('support_case_events')
            .select('id, case_id, event_type, body, created_at')
            .in('case_id', caseIds).order('created_at', { ascending: true })
          : { data: [], error: null };
        if (eventError) setErrorMessage(`Could not load your support replies: ${eventError.message}`);
        else {
          const grouped: Record<string, SupportEvent[]> = {};
          for (const item of supportEventsFrom(eventRows)) grouped[item.case_id] = [...(grouped[item.case_id] ?? []), item];
          setSupportEvents(grouped);
          setSupportCases(caseRows);
          setErrorMessage('');
        }
      }
    } else {
      const { data, error } = await supabase.from('abuse_reports')
        .select('id, category, status, severity, created_at')
        .order('created_at', { ascending: false }).limit(50);
      if (error) setErrorMessage(`Could not load your reports: ${error.message}`);
      else { setReports((data ?? []) as ReportRow[]); setErrorMessage(''); }
    }
    setLoading(false);
  }, [mode]);

  useEffect(() => { void load(); }, [load]);

  const submitSupport = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!supabase) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    setSubmitting(true);
    setErrorMessage('');
    setSuccessMessage('');
    const { error } = await supabase.rpc('submit_support_case', {
      p_category: String(data.get('category')),
      p_subject: String(data.get('subject')),
      p_description: String(data.get('description')),
    });
    if (error) setErrorMessage(`Could not submit the support request: ${error.message}`);
    else { setSuccessMessage('Your support case has been recorded. Its status will update here.'); form.reset(); await load(); }
    setSubmitting(false);
  };

  const submitReport = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!supabase) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    setSubmitting(true);
    setErrorMessage('');
    setSuccessMessage('');
    const reportedUserId = String(data.get('reported_user_id') ?? '').trim() || null;
    const tripId = String(data.get('trip_id') ?? '').trim() || null;
    if (!reportedUserId && !tripId) {
      setErrorMessage('Provide a profile ID or a trip ID for the report.');
      setSubmitting(false);
      return;
    }
    const { error } = await supabase.rpc('submit_abuse_report', {
      p_reported_user_id: reportedUserId,
      p_trip_id: tripId,
      p_category: String(data.get('category')),
      p_description: String(data.get('description')),
    });
    if (error) setErrorMessage(`Could not submit the report: ${error.message}`);
    else { setSuccessMessage('Your report has been recorded for human review. Reports do not automatically restrict accounts.'); form.reset(); await load(); }
    setSubmitting(false);
  };

  const replyToCase = async (caseId: string) => {
    if (!supabase) return;
    const message = replyText[caseId]?.trim() ?? '';
    if (message.length < 2 || message.length > 2000) {
      setErrorMessage('A reply must contain 2 to 2000 characters.');
      return;
    }
    setReplyingId(caseId);
    setErrorMessage('');
    const { error } = await supabase.rpc('reply_to_support_case', { p_case_id: caseId, p_message: message });
    if (error) setErrorMessage(`Could not send your reply: ${error.message}`);
    else {
      setReplyText((current) => ({ ...current, [caseId]: '' }));
      setSuccessMessage('Your reply has been added to the case.');
      await load();
    }
    setReplyingId('');
  };

  const isSupport = mode === 'support';
  return (
    <div className="min-h-screen bg-[#FAFAFA] pb-24 pt-20 md:pb-8">
      <main className="mx-auto max-w-3xl px-4 py-8 md:px-6">
        <h1 className="text-3xl font-bold">{isSupport ? 'Contact support' : 'Report a safety concern'}</h1>
        <p className="mt-2 text-sm leading-6 text-slate-600">
          {isSupport ? 'Submit a support case and track its status. For emergencies in India, call 112 directly.' : 'Reports are reviewed by a person. Submitting a report does not automatically restrict anyone.'}
        </p>
        {errorMessage && <p role="alert" className="mt-5 rounded-xl bg-rose-50 p-4 text-sm text-rose-700">{errorMessage}</p>}
        {successMessage && <p role="status" className="mt-5 rounded-xl bg-emerald-50 p-4 text-sm text-emerald-800">{successMessage}</p>}
        <form onSubmit={(event) => void (isSupport ? submitSupport(event) : submitReport(event))} className="mt-6 space-y-4 rounded-2xl border border-slate-200 bg-white p-5">
          <label className="block text-sm font-medium">Category
            <select name="category" required className="mt-1.5 block w-full rounded-lg border border-slate-300 px-3 py-2">
              {(isSupport ? ['ACCOUNT','TRIP','PAYMENT','SAFETY','OTHER'] : ['HARASSMENT','SPAM','FRAUD','SAFETY','CONTENT','OTHER']).map((item) => <option key={item} value={item}>{item.replace(/_/g, ' ')}</option>)}
            </select>
          </label>
          {isSupport ? (
            <label className="block text-sm font-medium">Subject
              <input name="subject" required minLength={3} maxLength={160} className="mt-1.5 block w-full rounded-lg border border-slate-300 px-3 py-2" />
            </label>
          ) : (
            <div className="grid gap-4 sm:grid-cols-2">
              {reportedUserId ? (
                <div className="rounded-lg bg-slate-50 p-3 text-sm text-slate-700">
                  <input type="hidden" name="reported_user_id" value={reportedUserId} />
                  Reporting the profile linked to this report.
                </div>
              ) : (
                <label className="block text-sm font-medium">Reported profile ID (optional)
                  <input name="reported_user_id" inputMode="text" placeholder="Open Report from a traveler profile to select a person" className="mt-1.5 block w-full rounded-lg border border-slate-300 px-3 py-2" />
                </label>
              )}
              {reportedTripId ? (
                <div className="rounded-lg bg-slate-50 p-3 text-sm text-slate-700">
                  <input type="hidden" name="trip_id" value={reportedTripId} />
                  Reporting the trip linked to this report.
                </div>
              ) : (
                <label className="block text-sm font-medium">Related trip ID (optional)
                  <input name="trip_id" inputMode="text" placeholder="Open Report from a trip page to select a trip" className="mt-1.5 block w-full rounded-lg border border-slate-300 px-3 py-2" />
                </label>
              )}
            </div>
          )}
          <label className="block text-sm font-medium">Details
            <textarea name="description" required minLength={10} maxLength={isSupport ? 5000 : 3000} rows={5} className="mt-1.5 block w-full rounded-lg border border-slate-300 px-3 py-2" />
          </label>
          <button type="submit" disabled={submitting} className="rounded-xl bg-slate-900 px-5 py-3 text-sm font-semibold text-white disabled:opacity-50">{submitting ? 'Submitting…' : isSupport ? 'Submit support case' : 'Submit report'}</button>
        </form>

        <section className="mt-8 rounded-2xl border border-slate-200 bg-white">
          <h2 className="border-b border-slate-200 px-5 py-4 font-bold">{isSupport ? 'Your support cases' : 'Your reports'}</h2>
          {loading && <p className="p-5 text-sm text-slate-500">Loading…</p>}
          {!loading && isSupport && supportCases.length === 0 && <p className="p-5 text-sm text-slate-500">You have no support cases.</p>}
          {!loading && !isSupport && reports.length === 0 && <p className="p-5 text-sm text-slate-500">You have not submitted any reports.</p>}
          {isSupport && supportCases.map((item) => <article key={item.id} className="border-b border-slate-100 px-5 py-4 last:border-b-0">
            <div className="flex flex-wrap justify-between gap-3">
              <div><p className="font-semibold">{item.subject}</p><p className="mt-1 text-xs text-slate-500">{item.category} · {new Date(item.created_at).toLocaleString()}</p></div>
              <Status status={item.status} />
            </div>
            {!!supportEvents[item.id]?.length && <ul className="mt-3 space-y-2">
              {supportEvents[item.id].map((event) => <li key={event.id} className="rounded-lg bg-slate-50 p-3 text-xs">
                <p className="font-semibold">{event.event_type.replace(/_/g, ' ')} · {new Date(event.created_at).toLocaleString()}</p>
                {event.body && <p className="mt-1 whitespace-pre-wrap text-slate-700">{event.body}</p>}
              </li>)}
            </ul>}
            {item.status !== 'CLOSED' && <div className="mt-3 flex flex-col gap-2 sm:flex-row">
              <textarea aria-label={`Reply to support case ${item.subject}`} rows={2} maxLength={2000} value={replyText[item.id] ?? ''} onChange={(event) => setReplyText((current) => ({ ...current, [item.id]: event.target.value }))} placeholder="Add information to your case" className="min-w-0 flex-1 rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              <button type="button" disabled={Boolean(replyingId)} onClick={() => void replyToCase(item.id)} className="self-end rounded-lg bg-slate-900 px-4 py-2 text-xs font-semibold text-white disabled:opacity-50">{replyingId === item.id ? 'Sending…' : 'Send reply'}</button>
            </div>}
          </article>)}
          {!isSupport && reports.map((item) => <div key={item.id} className="flex flex-wrap justify-between gap-3 border-b border-slate-100 px-5 py-4 last:border-b-0">
            <div><p className="font-semibold">{item.category.replace(/_/g, ' ')}</p><p className="mt-1 text-xs text-slate-500">{new Date(item.created_at).toLocaleString()} · severity {item.severity}</p></div>
            <Status status={item.status} />
          </div>)}
        </section>
      </main>
    </div>
  );
}

function Status({ status }: { status: string }) {
  return <span className="h-fit rounded-full bg-slate-100 px-3 py-1 text-xs font-semibold text-slate-700">{status.replace(/_/g, ' ')}</span>;
}
