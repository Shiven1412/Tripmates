import { useCallback, useEffect, useMemo, useState } from 'react';
import { supabase } from '../lib/supabase';

type Props = {
  organizerId?: string;
  agencyId?: string;
};

type ReviewRow = {
  id: string;
  trip_id: string;
  participant_id: string;
  rating: number;
  review: string;
  category_ratings: Record<string, number>;
  created_at: string;
};

type ReviewCard = ReviewRow & {
  reviewerName: string;
  tripTitle: string;
  destination: string;
};

type EligibleTrip = {
  id: string;
  title: string;
  destination: string;
  created_by: string;
  publisher_agency_id: string | null;
};

type ExistingReview = Pick<ReviewRow, 'id' | 'trip_id' | 'rating' | 'review' | 'category_ratings' | 'created_at'>;

type TrustRecord = {
  score: number;
  formula_version: number;
  identity_verified: boolean;
  organizer_verified: boolean;
  reviewed_previous_experience: boolean;
  completed_trips: number;
  participant_review_count: number;
  community_rating: number | null;
  trip_completion_rate: number | null;
};

const categoryLabels = {
  communication: 'Communication',
  planning: 'Planning',
  value: 'Value for money',
};

function stars(value: number) {
  return `${'★'.repeat(value)}${'☆'.repeat(5 - value)}`;
}

export default function ReviewsRatings({ organizerId, agencyId }: Props) {
  const [reviews, setReviews] = useState<ReviewCard[]>([]);
  const [trust, setTrust] = useState<TrustRecord | null>(null);
  const [eligibleTrips, setEligibleTrips] = useState<EligibleTrip[]>([]);
  const [existingReviews, setExistingReviews] = useState<ExistingReview[]>([]);
  const [selectedTripId, setSelectedTripId] = useState('');
  const [rating, setRating] = useState(0);
  const [reviewText, setReviewText] = useState('');
  const [categories, setCategories] = useState<Record<string, number>>({});
  const [reports, setReports] = useState<Record<string, string>>({});
  const [reportedIds, setReportedIds] = useState<Set<string>>(new Set());
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const load = useCallback(async () => {
    if (!supabase || (!organizerId && !agencyId)) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setError('');

    const client = supabase;
    let reviewQuery = client.from('trip_reviews')
      .select('id, trip_id, participant_id, rating, review, category_ratings, created_at')
      .eq('status', 'ACTIVE')
      .order('created_at', { ascending: false });
    reviewQuery = organizerId
      ? reviewQuery.eq('subject_user_id', organizerId)
      : reviewQuery.eq('subject_agency_id', agencyId!);

    const { data: reviewRows, error: reviewError } = await reviewQuery;
    if (reviewError) {
      setError(`Could not load reviews: ${reviewError.message}`);
      setLoading(false);
      return;
    }

    const rows = (reviewRows ?? []) as ReviewRow[];
    const tripIds = [...new Set(rows.map((row) => row.trip_id))];
    const reviewerIds = [...new Set(rows.map((row) => row.participant_id))];
    const [tripsResult, reviewersResult, trustResult] = await Promise.all([
      tripIds.length
        ? client.from('trips').select('id, title, destination').in('id', tripIds)
        : Promise.resolve({ data: [], error: null }),
      reviewerIds.length
        ? client.from('public_profiles').select('id, full_name').in('id', reviewerIds)
        : Promise.resolve({ data: [], error: null }),
      organizerId
        ? client.from('organizer_trust_scores').select('score, formula_version, identity_verified, organizer_verified, reviewed_previous_experience, completed_trips, participant_review_count, community_rating, trip_completion_rate').eq('organizer_id', organizerId).maybeSingle()
        : Promise.resolve({ data: null, error: null }),
    ]);
    if (tripsResult.error || reviewersResult.error || trustResult.error) {
      setError(`Could not load rating details: ${tripsResult.error?.message || reviewersResult.error?.message || trustResult.error?.message}`);
      setLoading(false);
      return;
    }

    const tripMap = new Map((tripsResult.data ?? []).map((trip) => [trip.id, trip]));
    const reviewerMap = new Map((reviewersResult.data ?? []).map((reviewer) => [reviewer.id, reviewer.full_name]));
    setReviews(rows.map((row) => {
      const trip = tripMap.get(row.trip_id);
      return {
        ...row,
        reviewerName: reviewerMap.get(row.participant_id) || 'Verified participant',
        tripTitle: trip?.title || 'Completed trip',
        destination: trip?.destination || '',
      };
    }));
    setTrust(trustResult.data as TrustRecord | null);

    const { data: authData, error: authError } = await client.auth.getUser();
    if (authError) {
      setError(`Could not check review eligibility: ${authError.message}`);
      setLoading(false);
      return;
    }
    if (!authData.user) {
      setEligibleTrips([]);
      setExistingReviews([]);
      setLoading(false);
      return;
    }

    if (agencyId) {
      const { data: representative, error: representativeError } = await client
        .from('agency_representatives')
        .select('agency_id')
        .eq('agency_id', agencyId)
        .eq('user_id', authData.user.id)
        .eq('active', true)
        .maybeSingle();
      if (representativeError) {
        setError(`Could not check agency review eligibility: ${representativeError.message}`);
        setLoading(false);
        return;
      }
      if (representative) {
        setEligibleTrips([]);
        setExistingReviews([]);
        setLoading(false);
        return;
      }
    }

    const { data: memberships, error: membershipsError } = await client
      .from('trip_members')
      .select('trip_id')
      .eq('user_id', authData.user.id)
      .eq('status', 'APPROVED');
    if (membershipsError) {
      setError(`Could not check completed-trip participation: ${membershipsError.message}`);
      setLoading(false);
      return;
    }
    const memberTripIds = [...new Set((memberships ?? []).map((membership) => membership.trip_id))];
    if (!memberTripIds.length) {
      setEligibleTrips([]);
      setExistingReviews([]);
      setLoading(false);
      return;
    }

    const { data: completedTrips, error: tripsError } = await client.from('trips')
      .select('id, title, destination, created_by, publisher_agency_id')
      .in('id', memberTripIds)
      .eq('status', 'ARCHIVED');
    if (tripsError) {
      setError(`Could not load completed trips: ${tripsError.message}`);
      setLoading(false);
      return;
    }
    const matchingTrips = ((completedTrips ?? []) as EligibleTrip[]).filter((trip) =>
      organizerId
        ? trip.created_by === organizerId && authData.user.id !== organizerId
        : trip.publisher_agency_id === agencyId,
    );
    setEligibleTrips(matchingTrips);

    if (matchingTrips.length) {
      let existingQuery = client.from('trip_reviews')
        .select('id, trip_id, rating, review, category_ratings, created_at')
        .eq('participant_id', authData.user.id)
        .in('trip_id', matchingTrips.map((trip) => trip.id));
      existingQuery = organizerId
        ? existingQuery.eq('subject_user_id', organizerId)
        : existingQuery.eq('subject_agency_id', agencyId!);
      const { data: existing, error: existingError } = await existingQuery;
      if (existingError) {
        setError(`Could not load your existing reviews: ${existingError.message}`);
        setLoading(false);
        return;
      }
      const editable = ((existing ?? []) as ExistingReview[]).filter(
        (item) => Date.now() <= new Date(item.created_at).getTime() + 30 * 24 * 60 * 60 * 1000,
      );
      setExistingReviews(editable);
    } else {
      setExistingReviews([]);
    }
    setLoading(false);
  }, [agencyId, organizerId]);

  useEffect(() => { void load(); }, [load]);

  const average = useMemo(() => reviews.length
    ? reviews.reduce((sum, item) => sum + item.rating, 0) / reviews.length
    : null, [reviews]);
  const breakdown = useMemo(() => [5, 4, 3, 2, 1].map((score) => ({
    score,
    count: reviews.filter((item) => item.rating === score).length,
  })), [reviews]);
  const selectedExistingReview = existingReviews.find((item) => item.trip_id === selectedTripId);

  const selectTrip = (tripId: string) => {
    setSelectedTripId(tripId);
    const existing = existingReviews.find((item) => item.trip_id === tripId);
    setRating(existing?.rating ?? 0);
    setReviewText(existing?.review ?? '');
    setCategories(existing?.category_ratings ?? {});
    setError('');
    setNotice('');
  };

  const submitReview = async () => {
    if (!supabase || !selectedTripId || !rating || reviewText.trim().length < 10) return;
    setSubmitting(true);
    setError('');
    setNotice('');
    const { error: submitError } = await supabase.rpc('submit_trip_review', {
      p_trip_id: selectedTripId,
      p_subject_user_id: organizerId ?? null,
      p_subject_agency_id: agencyId ?? null,
      p_rating: rating,
      p_review: reviewText.trim(),
      p_category_ratings: categories,
    });
    setSubmitting(false);
    if (submitError) {
      setError(`Review could not be saved: ${submitError.message}`);
      return;
    }
    setNotice(selectedExistingReview ? 'Your review was updated.' : 'Thanks — your verified participant review was submitted.');
    setSelectedTripId('');
    setRating(0);
    setReviewText('');
    setCategories({});
    await load();
  };

  const reportReview = async (reviewId: string) => {
    if (!supabase) return;
    const reason = reports[reviewId]?.trim() ?? '';
    if (reason.length < 3) {
      setError('Please enter a short reason before reporting a review.');
      return;
    }
    const { data: authData, error: authError } = await supabase.auth.getUser();
    if (authError || !authData.user) {
      setError(authError ? `Could not verify your account: ${authError.message}` : 'Sign in to report a review.');
      return;
    }
    const { error: reportError } = await supabase.from('review_reports').insert({
      review_id: reviewId,
      reporter_id: authData.user.id,
      reason,
    });
    if (reportError) {
      setError(`Could not report this review: ${reportError.message}`);
      return;
    }
    setReportedIds((current) => new Set(current).add(reviewId));
    setReports((current) => ({ ...current, [reviewId]: '' }));
    setNotice('Review reported for administrator moderation.');
  };

  return (
    <section className="space-y-5" aria-labelledby="reviews-ratings-heading">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h2 id="reviews-ratings-heading" className="text-xl font-bold text-slate-900">Reviews &amp; Ratings</h2>
          <p className="mt-1 text-sm text-slate-600">Only confirmed participants of completed trips can review.</p>
        </div>
        {agencyId && <p className="rounded-full bg-slate-100 px-3 py-1.5 text-xs font-semibold text-slate-600">Google rating: No Google rating available</p>}
      </div>

      {organizerId && trust?.organizer_verified && (
        <div className="rounded-2xl border border-emerald-100 bg-emerald-50/70 p-5">
          <div className="flex flex-wrap items-end justify-between gap-3">
            <div>
              <p className="text-xs font-bold uppercase tracking-wide text-emerald-900">Organizer trust score · formula v{trust.formula_version}</p>
              {trust.completed_trips >= 2 || trust.participant_review_count >= 3
                ? <p className="mt-1 text-3xl font-black text-[#07352F]">{trust.score}<span className="ml-1 text-sm font-semibold">points</span></p>
                : <p className="mt-1 text-lg font-bold text-[#07352F]">Building a track record</p>}
            </div>
            <p className="max-w-md text-xs leading-relaxed text-emerald-950">
              {trust.completed_trips} completed trips · {trust.participant_review_count} verified reviews
              {trust.community_rating !== null ? ` · Community rating ${trust.community_rating.toFixed(1)}/5` : ''}
            </p>
          </div>
          <p className="mt-3 text-xs leading-relaxed text-emerald-950">
            Formula v2 considers provider-verified identity (20), approved organizer status (20), independently reviewed past experience (10), completed trips (up to 20), participant reviews (up to 15), trip completion rate (up to 15), and capped deductions for confirmed actioned policy reports. Unreviewed reports are not included. This is a trust signal, not a guarantee or community rating.
          </p>
        </div>
      )}

      {average !== null ? (
        <div className="grid gap-4 rounded-2xl border border-slate-200 bg-white p-5 sm:grid-cols-[auto_1fr]">
          <div className="min-w-32 text-center">
            <div className="text-4xl font-black text-slate-900">{average.toFixed(1)}</div>
            <div aria-label={`${average.toFixed(1)} out of 5 stars`} className="mt-1 text-lg tracking-wide text-amber-500">{stars(Math.round(average))}</div>
            <div className="mt-1 text-xs text-slate-500">{reviews.length} verified {reviews.length === 1 ? 'review' : 'reviews'}</div>
          </div>
          <div className="space-y-2" aria-label="Rating breakdown">
            {breakdown.map(({ score, count }) => (
              <div key={score} className="flex items-center gap-3 text-xs">
                <span className="w-8 text-slate-600">{score} star</span>
                <div className="h-2 flex-1 overflow-hidden rounded-full bg-slate-100">
                  <div className="h-full rounded-full bg-amber-400" style={{ width: `${reviews.length ? count / reviews.length * 100 : 0}%` }} />
                </div>
                <span className="w-6 text-right text-slate-500">{count}</span>
              </div>
            ))}
          </div>
        </div>
      ) : (
        <p className="rounded-2xl border border-dashed border-slate-300 bg-white p-5 text-sm text-slate-600">No verified reviews yet. A rating will appear after eligible participants share feedback.</p>
      )}

      {error && <p role="alert" className="rounded-xl border border-rose-200 bg-rose-50 p-3 text-sm text-rose-800">{error}</p>}
      {notice && <p role="status" className="rounded-xl border border-emerald-200 bg-emerald-50 p-3 text-sm text-emerald-800">{notice}</p>}

      {loading ? <p className="rounded-xl bg-slate-50 p-5 text-center text-sm text-slate-500">Loading verified reviews…</p> : reviews.length > 0 && (
        <div className="space-y-3">
          {reviews.map((item) => (
            <article key={item.id} className="rounded-2xl border border-slate-200 bg-white p-4">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div>
                  <div className="font-semibold text-slate-900">{item.reviewerName}</div>
                  <div className="mt-1 text-xs text-slate-500">{item.tripTitle}{item.destination ? ` · ${item.destination}` : ''}</div>
                </div>
                <div className="text-right">
                  <div className="text-sm tracking-wide text-amber-500" aria-label={`${item.rating} out of 5 stars`}>{stars(item.rating)}</div>
                  <time className="text-[11px] text-slate-500">{new Date(item.created_at).toLocaleDateString()}</time>
                </div>
              </div>
              <span className="mt-3 inline-flex rounded-full bg-emerald-50 px-2.5 py-1 text-[10px] font-bold text-emerald-800">✓ Verified participant</span>
              <p className="mt-3 whitespace-pre-wrap text-sm leading-relaxed text-slate-700">{item.review}</p>
              {Object.entries(item.category_ratings ?? {}).filter(([key, value]) => key in categoryLabels && typeof value === 'number').length > 0 && (
                <div className="mt-3 flex flex-wrap gap-2">
                  {Object.entries(item.category_ratings).filter(([key, value]) => key in categoryLabels && typeof value === 'number').map(([key, value]) => (
                    <span key={key} className="rounded-full bg-slate-100 px-2.5 py-1 text-[10px] text-slate-600">{categoryLabels[key as keyof typeof categoryLabels]}: {value}/5</span>
                  ))}
                </div>
              )}
              {!reportedIds.has(item.id) && (
                <div className="mt-3 flex flex-wrap gap-2">
                  <input value={reports[item.id] ?? ''} onChange={(event) => setReports((current) => ({ ...current, [item.id]: event.target.value }))} maxLength={1000} placeholder="Why report this review?" className="min-w-0 flex-1 rounded-lg border border-slate-200 px-3 py-2 text-xs" />
                  <button type="button" onClick={() => void reportReview(item.id)} className="rounded-lg border border-slate-200 px-3 py-2 text-xs font-semibold text-slate-600">Report</button>
                </div>
              )}
              {reportedIds.has(item.id) && <p className="mt-3 text-xs text-slate-500">Reported for moderation.</p>}
            </article>
          ))}
        </div>
      )}

      {!loading && eligibleTrips.length > 0 && (
        <div className="rounded-2xl border border-slate-200 bg-slate-50 p-5">
          <h3 className="font-bold text-slate-900">Share your trip experience</h3>
          <p className="mt-1 text-xs text-slate-600">Reviews can be edited for 30 days. Reviews are tied to the selected completed trip.</p>
          <label className="mt-4 block text-sm font-medium text-slate-700">
            Completed trip
            <select value={selectedTripId} onChange={(event) => selectTrip(event.target.value)} className="mt-2 w-full rounded-xl border border-slate-200 bg-white px-3 py-2.5">
              <option value="">Choose a trip</option>
              {eligibleTrips.map((trip) => <option key={trip.id} value={trip.id}>{trip.title} · {trip.destination}</option>)}
            </select>
          </label>
          {selectedTripId && <>
            <div className="mt-4">
              <span className="block text-sm font-medium text-slate-700">Overall rating</span>
              <div className="mt-1 flex gap-1">
                {[1, 2, 3, 4, 5].map((value) => (
                  <button key={value} type="button" aria-label={`Rate ${value} stars`} aria-pressed={rating === value} onClick={() => setRating(value)} className={`text-3xl ${value <= rating ? 'text-amber-500' : 'text-slate-300'}`}>★</button>
                ))}
              </div>
            </div>
            <label className="mt-3 block text-sm font-medium text-slate-700">
              Your review
              <textarea value={reviewText} onChange={(event) => setReviewText(event.target.value)} minLength={10} maxLength={3000} rows={4} placeholder="Share useful, respectful feedback about your trip…" className="mt-2 w-full rounded-xl border border-slate-200 bg-white px-3 py-2.5" />
            </label>
            <div className="mt-3 grid gap-3 sm:grid-cols-3">
              {Object.entries(categoryLabels).map(([key, label]) => (
                <label key={key} className="text-xs font-medium text-slate-600">{label}
                  <select value={categories[key] ?? ''} onChange={(event) => setCategories((current) => ({ ...current, [key]: Number(event.target.value) }))} className="mt-1 w-full rounded-lg border border-slate-200 bg-white px-2 py-2">
                    <option value="">Skip</option>
                    {[1, 2, 3, 4, 5].map((value) => <option key={value} value={value}>{value} / 5</option>)}
                  </select>
                </label>
              ))}
            </div>
            <button type="button" disabled={submitting || !rating || reviewText.trim().length < 10} onClick={() => void submitReview()} className="btn-primary mt-4 px-5 py-2.5 text-sm disabled:opacity-50">
              {submitting ? 'Saving review…' : selectedExistingReview ? 'Update review' : 'Submit verified review'}
            </button>
          </>}
        </div>
      )}
    </section>
  );
}
