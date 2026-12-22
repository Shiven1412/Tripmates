import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react';
import {
  acceptTripBudgetRevision,
  confirmTripBudgetExternalPayment,
  fetchCurrentTripBudgetFee,
  fetchTripBudgetSnapshot,
  publishTripBudget,
  reportTripBudgetExternalPayment,
  type TripBudgetFee,
  type TripBudgetItemInput,
  type TripBudgetSnapshot,
} from '../lib/tripBudgetData';
import { calculateFeePaise, formatPaise, parseRupeesToPaise } from '../lib/tripBudget';
import type { TripMember } from '../lib/supabaseData';

type Props = {
  tripId: string;
  members: TripMember[];
  currentUserId: string;
  isOwner: boolean;
};

type DraftItem = {
  expense_name: string;
  description: string;
  category: string;
  amount: string;
};

const emptyDraftItem = (): DraftItem => ({ expense_name: '', description: '', category: '', amount: '' });
const displayStatus: Record<string, string> = {
  NOT_PAID: 'Not paid',
  PAYMENT_INITIATED: 'Payment started',
  PAYMENT_PROCESSING: 'Processing',
  PAID: 'Provider-confirmed payment status',
  PAYMENT_FAILED: 'Payment failed',
  REFUND_INITIATED: 'Refund in progress',
  REFUNDED: 'Refunded',
  OUTSIDE_FELLO_REPORTED: 'Outside payment reported · awaiting organizer confirmation',
  OUTSIDE_FELLO_CONFIRMED: 'Outside payment confirmed by organizer (not provider-verified)',
};
const localDateTime = (value: string | null) => value
  ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value))
  : 'Not available';

export default function TripBudgetTab({ tripId, members, currentUserId, isOwner }: Props) {
  const [snapshot, setSnapshot] = useState<TripBudgetSnapshot | null>(null);
  const [fee, setFee] = useState<TripBudgetFee | null>(null);
  const [draftItems, setDraftItems] = useState<DraftItem[]>([emptyDraftItem()]);
  const [revisionReason, setRevisionReason] = useState('');
  const [editing, setEditing] = useState(false);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const publishKey = useRef<string | null>(null);

  const load = useCallback(async (): Promise<boolean> => {
    setLoading(true);
    setError('');
    try {
      const [loadedSnapshot, loadedFee] = await Promise.all([
        fetchTripBudgetSnapshot(tripId),
        fetchCurrentTripBudgetFee(),
      ]);
      setSnapshot(loadedSnapshot);
      setFee(loadedFee);
      return true;
    } catch (loadError) {
      setError(loadError instanceof Error ? loadError.message : 'Could not load the trip budget.');
      return false;
    } finally {
      setLoading(false);
    }
  }, [tripId]);

  useEffect(() => { void load(); }, [load]);

  const currentVersion = snapshot?.versions.find((version) => version.version_number === snapshot.currentVersionNumber) ?? null;
  const currentItems = currentVersion ? snapshot?.items.filter((item) => item.version_id === currentVersion.id) ?? [] : [];
  const currentAllocations = currentVersion ? snapshot?.allocations.filter((allocation) => allocation.version_id === currentVersion.id) ?? [] : [];
  const ownAllocation = currentAllocations.find((allocation) => allocation.user_id === currentUserId) ?? null;
  const draftTotal = useMemo(() => draftItems.reduce((sum, item) => {
    const amount = parseRupeesToPaise(item.amount);
    return sum + (amount ?? 0n);
  }, 0n), [draftItems]);
  const previewFee = fee && draftTotal > 0n ? calculateFeePaise(
    draftTotal,
    fee.active ? fee.percentage_basis_points : 0,
    fee.active ? BigInt(fee.fixed_fee_paise) : 0n,
    fee.active && fee.minimum_fee_paise !== null ? BigInt(fee.minimum_fee_paise) : null,
    fee.active && fee.maximum_fee_paise !== null ? BigInt(fee.maximum_fee_paise) : null,
  ) : 0n;

  useEffect(() => {
    if (!currentVersion || !snapshot) return;
    setDraftItems(snapshot.items
      .filter((item) => item.version_id === currentVersion.id)
      .sort((left, right) => left.sort_order - right.sort_order)
      .map((item) => ({
        expense_name: item.expense_name,
        description: item.description ?? '',
        category: item.category ?? '',
        amount: `${Math.floor(item.amount_paise / 100)}.${String(item.amount_paise % 100).padStart(2, '0')}`,
      })));
  }, [currentVersion?.id, snapshot]);

  const updateDraft = (index: number, field: keyof DraftItem, value: string) => {
    publishKey.current = null;
    setDraftItems((items) => items.map((item, itemIndex) => itemIndex === index ? { ...item, [field]: value } : item));
  };

  const runAction = async (action: string, operation: () => Promise<void>, successMessage: string) => {
    setBusy(action);
    setError('');
    setNotice('');
    try {
      await operation();
      if (await load()) setNotice(successMessage);
    } catch (actionError) {
      setError(actionError instanceof Error ? actionError.message : 'The budget action could not be completed.');
    } finally {
      setBusy('');
    }
  };

  const saveBudget = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError('');
    setNotice('');
    if (draftItems.length < 1 || draftItems.length > 50) {
      setError('Add between 1 and 50 budget items.');
      return;
    }
    const items: TripBudgetItemInput[] = [];
    for (const [index, item] of draftItems.entries()) {
      const amount = parseRupeesToPaise(item.amount);
      if (!item.expense_name.trim() || !amount) {
        setError(`Enter a name and a valid positive amount for item ${index + 1}.`);
        return;
      }
      items.push({
        expense_name: item.expense_name.trim(),
        description: item.description.trim() || null,
        category: item.category.trim() || null,
        amount_paise: String(amount),
      });
    }
    if (currentVersion && revisionReason.trim().length < 3) {
      setError('Explain the budget revision (at least 3 characters).');
      return;
    }

    setBusy('publish');
    try {
      const idempotencyKey = publishKey.current ?? crypto.randomUUID();
      publishKey.current = idempotencyKey;
      await publishTripBudget(tripId, items, revisionReason, idempotencyKey);
      publishKey.current = null;
      setEditing(false);
      setRevisionReason('');
      if (await load()) {
        setNotice(currentVersion ? 'Budget revision published. Members with increased shares must consent before payment.' : 'Official budget published to the group.');
      }
    } catch (publishError) {
      setError(publishError instanceof Error ? publishError.message : 'The budget could not be published.');
    } finally {
      setBusy('');
    }
  };

  const memberName = (userId: string) => members.find((member) => member.id === userId)?.full_name ?? 'Trip member';

  if (loading && !snapshot) return <section className="rounded-3xl border border-slate-200 bg-white p-6 text-sm text-slate-500">Loading trip budget…</section>;

  return (
    <section className="space-y-5">
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-lg font-bold">Official trip budget</h2>
          <p className="mt-1 text-sm text-slate-500">The organizer publishes the shared cost breakdown and each approved member’s equal share.</p>
        </div>
        {isOwner && !editing && <button type="button" onClick={() => setEditing(true)} className="rounded-xl bg-slate-900 px-4 py-2.5 text-sm font-semibold text-white">{currentVersion ? 'Create new revision' : 'Create budget'}</button>}
      </header>

      {error && <p role="alert" className="rounded-xl bg-rose-50 p-3 text-sm text-rose-700">{error}</p>}
      {notice && <p role="status" className="rounded-xl bg-emerald-50 p-3 text-sm text-emerald-800">{notice}</p>}

      {!currentVersion && !editing && (
        <div className="rounded-2xl border border-dashed border-slate-300 p-5 text-sm text-slate-600">
          The organizer has not published an official budget yet. Existing expense sharing is separate and unchanged.
          {!isOwner && <p className="mt-2 text-xs text-slate-500">The official breakdown and member shares will appear here after publication.</p>}
        </div>
      )}

      {editing && isOwner && (
        <form onSubmit={(event) => void saveBudget(event)} className="space-y-4 rounded-2xl border border-slate-200 bg-slate-50 p-4">
          <div className="flex items-center justify-between gap-3">
            <h3 className="font-bold">{currentVersion ? 'Revise budget items' : 'Add budget items'}</h3>
            <button type="button" onClick={() => { publishKey.current = null; setDraftItems((items) => items.length < 50 ? [...items, emptyDraftItem()] : items); }} disabled={draftItems.length >= 50} className="rounded-lg border border-slate-300 px-3 py-2 text-xs font-semibold disabled:opacity-50">Add item</button>
          </div>
          {draftItems.map((item, index) => (
            <div key={index} className="grid gap-3 rounded-xl border border-slate-200 bg-white p-3 sm:grid-cols-2">
              <label className="text-xs font-medium text-slate-600">Expense name
                <input required maxLength={120} value={item.expense_name} onChange={(event) => updateDraft(index, 'expense_name', event.target.value)} className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" placeholder="Accommodation" />
              </label>
              <label className="text-xs font-medium text-slate-600">Amount (INR)
                <input required inputMode="decimal" value={item.amount} onChange={(event) => updateDraft(index, 'amount', event.target.value)} className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" placeholder="2500.00" />
              </label>
              <label className="text-xs font-medium text-slate-600">Category (optional)
                <input maxLength={60} value={item.category} onChange={(event) => updateDraft(index, 'category', event.target.value)} className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" placeholder="Stay" />
              </label>
              <label className="text-xs font-medium text-slate-600">Description (optional)
                <input maxLength={1000} value={item.description} onChange={(event) => updateDraft(index, 'description', event.target.value)} className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" placeholder="Details for the group" />
              </label>
              {draftItems.length > 1 && <button type="button" onClick={() => { publishKey.current = null; setDraftItems((items) => items.filter((_, itemIndex) => itemIndex !== index)); }} className="justify-self-start text-xs font-semibold text-rose-700">Remove item</button>}
            </div>
          ))}
          {currentVersion && <label className="block text-xs font-medium text-slate-600">Reason for revision
            <textarea required minLength={3} maxLength={500} value={revisionReason} onChange={(event) => { publishKey.current = null; setRevisionReason(event.target.value); }} className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" rows={2} placeholder="Explain what changed and why" />
          </label>}
          <div className="rounded-xl bg-white p-3 text-sm">
            <div className="flex justify-between gap-3"><span>Items subtotal</span><strong>{formatPaise(draftTotal)}</strong></div>
            <div className="mt-1 flex justify-between gap-3"><span>Current convenience-fee preview</span><strong>{formatPaise(previewFee)}</strong></div>
            <div className="mt-1 flex justify-between gap-3 border-t border-slate-200 pt-2"><span>Estimated total ({members.length} approved members)</span><strong>{formatPaise(draftTotal + previewFee)}</strong></div>
            <p className="mt-2 text-xs text-slate-500">The fee and member share are calculated by the database when published. This preview can change if the effective fee configuration changes before publication.</p>
          </div>
          <div className="flex flex-wrap gap-2">
            <button type="submit" disabled={Boolean(busy)} className="rounded-xl bg-emerald-700 px-4 py-2.5 text-sm font-semibold text-white disabled:opacity-50">{busy === 'publish' ? 'Publishing…' : 'Publish official budget'}</button>
            <button type="button" onClick={() => { setEditing(false); setError(''); }} className="rounded-xl border border-slate-300 px-4 py-2.5 text-sm font-semibold">Cancel</button>
          </div>
        </form>
      )}

      {currentVersion && !editing && (
        <>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <div className="rounded-2xl bg-slate-50 p-4"><div className="text-xs text-slate-500">Items subtotal</div><strong className="mt-1 block">{formatPaise(BigInt(currentVersion.base_total_paise))}</strong></div>
            <div className="rounded-2xl bg-slate-50 p-4"><div className="text-xs text-slate-500">Convenience fee</div><strong className="mt-1 block">{formatPaise(BigInt(currentVersion.fee_amount_paise))}</strong><div className="text-[11px] text-slate-500">{(currentVersion.fee_percentage_basis_points / 100).toFixed(2)}% + {formatPaise(BigInt(currentVersion.fixed_fee_paise_snapshot))} at publication</div></div>
            <div className="rounded-2xl bg-slate-50 p-4"><div className="text-xs text-slate-500">Official total</div><strong className="mt-1 block">{formatPaise(BigInt(currentVersion.final_total_paise))}</strong></div>
            <div className="rounded-2xl bg-slate-50 p-4"><div className="text-xs text-slate-500">Equal share · {currentVersion.paying_member_count} members</div><strong className="mt-1 block">{currentAllocations.find((allocation) => allocation.user_id === currentUserId) ? formatPaise(BigInt(currentAllocations.find((allocation) => allocation.user_id === currentUserId)!.amount_paise)) : '—'}</strong></div>
          </div>
          <p className="text-xs text-slate-500">Version {currentVersion.version_number} · Published by {memberName(currentVersion.published_by)} · {localDateTime(currentVersion.published_at)}{currentVersion.revision_reason ? ` · ${currentVersion.revision_reason}` : ''}</p>
          <div>
            <h3 className="mb-2 font-semibold">Budget breakdown</h3>
            <div className="divide-y divide-slate-100 rounded-2xl border border-slate-200">
              {currentItems.map((item) => <div key={item.id} className="flex items-start justify-between gap-4 p-3"><div><div className="font-medium">{item.expense_name}</div><div className="text-xs text-slate-500">{[item.category, item.description].filter(Boolean).join(' · ') || 'Shared trip expense'}</div></div><strong className="shrink-0">{formatPaise(BigInt(item.amount_paise))}</strong></div>)}
              <div className="flex justify-between gap-4 bg-slate-50 p-3 text-sm"><span>Organizer-set rounding remainder, distributed in stable member order</span><strong>{formatPaise(BigInt(currentVersion.rounding_remainder_paise))}</strong></div>
            </div>
          </div>

          <div className="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">
            <strong>Payment status is not a FELLO checkout confirmation.</strong>
            <p className="mt-1 text-xs leading-relaxed">Trip-budget payments are not processed through FELLO. An outside-payment report is only a declaration; an organizer’s confirmation is also not provider-verified. Do not treat either as proof of a processed or protected payment.</p>
          </div>

          <div>
            <h3 className="mb-2 font-semibold">{isOwner ? 'Member payment tracking' : 'Your share'}</h3>
            <div className="space-y-2">
              {(isOwner ? currentAllocations : ownAllocation ? [ownAllocation] : []).map((allocation) => {
                const awaitingConsent = allocation.consent_required && !allocation.consented_at;
                return (
                  <article key={allocation.id} className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-slate-200 p-3">
                    <div className="min-w-[180px] flex-1">
                      <div className="font-medium">{memberName(allocation.user_id)}{allocation.user_id === currentUserId ? ' (You)' : ''}</div>
                      <div className="text-xs text-slate-600">{formatPaise(BigInt(allocation.amount_paise))} · {displayStatus[allocation.payment_status] ?? allocation.payment_status.replace(/_/g, ' ')}</div>
                      {awaitingConsent && <div className="mt-1 text-xs font-medium text-amber-800">Your share increased from {allocation.previous_amount_paise === null ? 'no previous share' : formatPaise(BigInt(allocation.previous_amount_paise))} to {formatPaise(BigInt(allocation.amount_paise))}. Consent is required before this revision can be paid.</div>}
                      {(snapshot?.paymentEvents.filter((entry) => entry.allocation_id === allocation.id) ?? []).map((entry) => <div key={entry.id} className="mt-1 text-[11px] text-slate-500">{displayStatus[entry.action === 'OUTSIDE_PAYMENT_REPORTED' ? 'OUTSIDE_FELLO_REPORTED' : 'OUTSIDE_FELLO_CONFIRMED']} · {localDateTime(entry.created_at)} · {memberName(entry.actor_id)}</div>)}
                    </div>
                    <div className="flex flex-wrap gap-2">
                      {allocation.user_id === currentUserId && awaitingConsent && <button type="button" disabled={Boolean(busy)} onClick={() => void runAction(allocation.id, () => acceptTripBudgetRevision(currentVersion.id), 'You accepted the revised share.')} className="rounded-lg bg-amber-700 px-3 py-2 text-xs font-semibold text-white disabled:opacity-50">{busy === allocation.id ? 'Saving…' : 'Accept revised share'}</button>}
                      {allocation.user_id === currentUserId && !awaitingConsent && ['NOT_PAID', 'PAYMENT_FAILED'].includes(allocation.payment_status) && <button type="button" disabled={Boolean(busy)} onClick={() => void runAction(allocation.id, () => reportTripBudgetExternalPayment(allocation.id), 'Outside payment marked as reported. It is not confirmed or provider-verified.')} className="rounded-lg border border-slate-300 px-3 py-2 text-xs font-semibold disabled:opacity-50">I paid outside FELLO</button>}
                      {isOwner && allocation.payment_status === 'OUTSIDE_FELLO_REPORTED' && <button type="button" disabled={Boolean(busy)} onClick={() => void runAction(allocation.id, () => confirmTripBudgetExternalPayment(allocation.id), 'Outside payment confirmation recorded. This remains unverified by a payment provider.')} className="rounded-lg bg-emerald-700 px-3 py-2 text-xs font-semibold text-white disabled:opacity-50">Confirm reported payment</button>}
                    </div>
                  </article>
                );
              })}
              {!isOwner && !ownAllocation && <p className="rounded-xl bg-slate-50 p-3 text-sm text-slate-600">Your allocation will appear after the organizer includes you in a published budget.</p>}
            </div>
          </div>
        </>
      )}

      {snapshot && snapshot.versions.length > 1 && <details className="rounded-2xl border border-slate-200 p-4">
        <summary className="cursor-pointer font-semibold">Budget revision history ({snapshot.versions.length} versions)</summary>
        <div className="mt-3 space-y-3">{snapshot.versions.filter((version) => version.id !== currentVersion?.id).map((version) => <article key={version.id} className="rounded-xl bg-slate-50 p-3 text-sm"><div className="flex flex-wrap justify-between gap-2"><strong>Version {version.version_number} · {memberName(version.published_by)}</strong><span>{localDateTime(version.published_at)}</span></div><div className="mt-1">Items {formatPaise(BigInt(version.base_total_paise))} · fee {formatPaise(BigInt(version.fee_amount_paise))} · total {formatPaise(BigInt(version.final_total_paise))}</div><p className="mt-1 text-xs text-slate-600">{version.revision_reason || 'Initial budget'}</p></article>)}</div>
      </details>}
      {loading && snapshot && <p className="text-xs text-slate-500">Refreshing budget…</p>}
    </section>
  );
}
