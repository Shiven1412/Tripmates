import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { useCurrentUser } from '../lib/auth';
import { supabase } from '../lib/supabase';

const billingEnabled = import.meta.env.VITE_CREATOR_BILLING_ENABLED === 'true';

type Plan = { id: string; name: string; plan_code: string; price_amount: number; currency: string; duration_days: number; publication_limit: number | null };
type CheckoutOrder = { order_id: string; amount: number; currency: string; key_id: string };
type PaymentOrder = { id: string; amount_paise: number; currency: string; status: string; razorpay_payment_id: string | null; created_at: string };
type RefundRequest = { id: string; payment_order_id: string; amount_paise: number; reason: string; status: string; created_at: string };
type PaymentDispute = { id: string; payment_order_id: string; category: string; status: string; description: string; created_at: string };

type RazorpayOptions = {
  key: string;
  amount: number;
  currency: string;
  name: string;
  description: string;
  order_id: string;
  handler: (response: { razorpay_order_id: string; razorpay_payment_id: string; razorpay_signature: string }) => void;
  prefill: { email?: string };
  theme: { color: string };
};

declare global {
  interface Window {
    Razorpay?: new (options: RazorpayOptions) => { open: () => void };
  }
}

export default function CreatorSubscription() {
  const user = useCurrentUser();
  const [plans, setPlans] = useState<Plan[]>([]);
  const [activeSubscription, setActiveSubscription] = useState<{ expires_at: string; plan_id: string } | null>(null);
  const [payments, setPayments] = useState<PaymentOrder[]>([]);
  const [refundRequests, setRefundRequests] = useState<RefundRequest[]>([]);
  const [disputes, setDisputes] = useState<PaymentDispute[]>([]);
  const [financeLoading, setFinanceLoading] = useState(true);
  const [financeError, setFinanceError] = useState('');
  const [financeNotice, setFinanceNotice] = useState('');
  const [refundAmounts, setRefundAmounts] = useState<Record<string, string>>({});
  const [refundReasons, setRefundReasons] = useState<Record<string, string>>({});
  const [disputeCategories, setDisputeCategories] = useState<Record<string, string>>({});
  const [disputeDescriptions, setDisputeDescriptions] = useState<Record<string, string>>({});
  const [financeWorkingId, setFinanceWorkingId] = useState('');
  const [loading, setLoading] = useState(true);
  const [workingPlan, setWorkingPlan] = useState('');
  const [errorMessage, setErrorMessage] = useState('');
  const [notice, setNotice] = useState('');

  const loadFinanceRecords = useCallback(async () => {
    if (!supabase || !user) {
      setFinanceLoading(false);
      return;
    }
    setFinanceLoading(true);
    const [paymentResult, refundResult, disputeResult] = await Promise.all([
      supabase.from('creator_payment_orders')
        .select('id, amount_paise, currency, status, razorpay_payment_id, created_at')
        .eq('creator_id', user.id).order('created_at', { ascending: false }).limit(50),
      supabase.from('creator_refund_requests')
        .select('id, payment_order_id, amount_paise, reason, status, created_at')
        .order('created_at', { ascending: false }).limit(100),
      supabase.from('platform_disputes')
        .select('id, payment_order_id, category, status, description, created_at')
        .eq('opened_by', user.id).order('created_at', { ascending: false }).limit(50),
    ]);
    const loadError = paymentResult.error ?? refundResult.error ?? disputeResult.error;
    if (loadError) setFinanceError(`Could not load billing history: ${loadError.message}`);
    else {
      setPayments((paymentResult.data ?? []) as PaymentOrder[]);
      setRefundRequests((refundResult.data ?? []) as RefundRequest[]);
      setDisputes((disputeResult.data ?? []) as PaymentDispute[]);
      setFinanceError('');
    }
    setFinanceLoading(false);
  }, [user?.id]);

  useEffect(() => {
    let active = true;
    const load = async () => {
      if (!supabase) {
        setLoading(false);
        setErrorMessage('Supabase is not configured.');
        return;
      }
      const [plansResult, subscriptionResult] = await Promise.all([
        supabase.from('creator_subscription_plans')
          .select('id, name, plan_code, price_amount, currency, duration_days, publication_limit')
          .eq('active', true).gt('price_amount', 0).order('price_amount'),
        user ? supabase.from('creator_subscriptions').select('plan_id, expires_at')
          .eq('creator_id', user.id).eq('status', 'ACTIVE').gt('expires_at', new Date().toISOString())
          .order('expires_at', { ascending: false }).limit(1).maybeSingle() : Promise.resolve({ data: null, error: null }),
      ]);
      if (!active) return;
      if (plansResult.error || subscriptionResult.error) setErrorMessage(plansResult.error?.message ?? subscriptionResult.error?.message ?? 'Could not load creator plans.');
      else {
        setPlans((plansResult.data ?? []) as Plan[]);
        setActiveSubscription(subscriptionResult.data);
      }
      setLoading(false);
    };
    void load();
    return () => { active = false; };
  }, [user?.id]);

  useEffect(() => { void loadFinanceRecords(); }, [loadFinanceRecords]);

  const requestRefund = async (event: FormEvent<HTMLFormElement>, payment: PaymentOrder) => {
    event.preventDefault();
    if (!supabase) return;
    const rawAmount = refundAmounts[payment.id]?.trim() ?? '';
    const amount = Number(rawAmount);
    const amountPaise = Math.round(amount * 100);
    const reason = refundReasons[payment.id]?.trim() ?? '';
    if (!/^\d+(\.\d{1,2})?$/.test(rawAmount) || !Number.isSafeInteger(amountPaise) || amountPaise <= 0) {
      setFinanceError('Enter a valid refund amount with up to two decimal places.');
      return;
    }
    if (reason.length < 3 || reason.length > 500) {
      setFinanceError('Explain the refund request in 3 to 500 characters.');
      return;
    }
    setFinanceWorkingId(payment.id);
    setFinanceError('');
    setFinanceNotice('');
    const { error } = await supabase.rpc('request_creator_refund', {
      p_payment_order_id: payment.id,
      p_amount_paise: amountPaise,
      p_reason: reason,
    });
    if (error) setFinanceError(`Could not submit the refund request: ${error.message}`);
    else {
      setRefundAmounts((current) => ({ ...current, [payment.id]: '' }));
      setRefundReasons((current) => ({ ...current, [payment.id]: '' }));
      setFinanceNotice('Refund request submitted for administrator review. It is not sent to Razorpay automatically.');
      await loadFinanceRecords();
    }
    setFinanceWorkingId('');
  };

  const openDispute = async (event: FormEvent<HTMLFormElement>, payment: PaymentOrder) => {
    event.preventDefault();
    if (!supabase) return;
    const category = disputeCategories[payment.id] ?? 'OTHER';
    const description = disputeDescriptions[payment.id]?.trim() ?? '';
    if (description.length < 10 || description.length > 3000) {
      setFinanceError('A payment dispute description must contain 10 to 3000 characters.');
      return;
    }
    setFinanceWorkingId(payment.id);
    setFinanceError('');
    setFinanceNotice('');
    const { error } = await supabase.rpc('submit_creator_payment_dispute', {
      p_payment_order_id: payment.id,
      p_category: category,
      p_description: description,
    });
    if (error) setFinanceError(`Could not open the payment dispute: ${error.message}`);
    else {
      setDisputeDescriptions((current) => ({ ...current, [payment.id]: '' }));
      setFinanceNotice('Payment dispute opened and sent for human review.');
      await loadFinanceRecords();
    }
    setFinanceWorkingId('');
  };

  const startCheckout = async (plan: Plan) => {
    if (!billingEnabled) {
      setErrorMessage('Paid creator subscriptions are disabled during the beta. No payment will be collected.');
      return;
    }
    if (!supabase) return;
    setWorkingPlan(plan.id);
    setErrorMessage('');
    setNotice('');
    try {
      const { data, error } = await supabase.functions.invoke('creator-checkout', {
        body: { plan_id: plan.id, idempotency_key: crypto.randomUUID() },
      });
      if (error) throw new Error(error.message);
      if (!data?.order_id || !data?.key_id) throw new Error(data?.error ?? 'The checkout service returned an invalid order.');
      await ensureRazorpayScript();
      const order = data as CheckoutOrder;
      const checkout = new window.Razorpay!({
        key: order.key_id,
        amount: order.amount,
        currency: order.currency,
        name: 'TripMates',
        description: plan.name,
        order_id: order.order_id,
        prefill: { email: user?.email },
        theme: { color: '#0f172a' },
        handler: (response) => { void verifyPayment(response); },
      });
      checkout.open();
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not start secure checkout.');
    } finally {
      setWorkingPlan('');
    }
  };

  const verifyPayment = async (response: { razorpay_order_id: string; razorpay_payment_id: string; razorpay_signature: string }) => {
    if (!supabase) return;
    setErrorMessage('');
    setNotice('Verifying payment directly with Razorpay…');
    const { data, error } = await supabase.functions.invoke('verify-creator-payment', { body: response });
    if (error || data?.status !== 'PAID') {
      setNotice('');
      setErrorMessage(error?.message ?? data?.error ?? 'Payment is not confirmed yet. Refresh your subscription status before trying again.');
      return;
    }
    const { data: subscription, error: subscriptionError } = await supabase.from('creator_subscriptions')
      .select('plan_id, expires_at')
      .eq('creator_id', user?.id ?? '').eq('status', 'ACTIVE')
      .gt('expires_at', new Date().toISOString())
      .order('expires_at', { ascending: false }).limit(1).maybeSingle();
    if (subscriptionError) {
      setErrorMessage(`Payment was verified, but the subscription status could not be loaded: ${subscriptionError.message}`);
      return;
    }
    setNotice(subscription ? 'Payment verified. Your creator entitlement is active.' : 'Payment was verified. The subscription record is still being reconciled.');
    setActiveSubscription(subscription);
  };

  return (
    <div className="min-h-screen bg-[#FAFAFA] pb-24 pt-20 md:pb-8">
      <main className="mx-auto max-w-3xl px-4 py-8 md:px-6">
        <h1 className="text-3xl font-bold">Creator plans</h1>
        <p className="mt-2 text-sm leading-6 text-slate-600">Individual organisers receive three free published trips per calendar year during the beta. Paid subscriptions are not available and no payment will be collected.</p>
        {errorMessage && <p role="alert" className="mt-5 rounded-xl bg-rose-50 p-4 text-sm text-rose-700">{errorMessage}</p>}
        {notice && <p role="status" className="mt-5 rounded-xl bg-emerald-50 p-4 text-sm text-emerald-800">{notice}</p>}
        {activeSubscription && <p className="mt-5 rounded-xl bg-emerald-50 p-4 text-sm text-emerald-800">An active plan is recorded through {new Date(activeSubscription.expires_at).toLocaleDateString()}.</p>}
        {loading && <p className="mt-6 text-sm text-slate-500">Loading available plans…</p>}
        {!billingEnabled && <div className="mt-6 rounded-2xl border border-amber-200 bg-amber-50 p-5 text-sm leading-6 text-amber-900">
          Subscription upgrades are coming soon. This controlled beta does not collect subscription payments.
        </div>}
        {billingEnabled && !loading && plans.length === 0 && <div className="mt-6 rounded-2xl border border-amber-200 bg-amber-50 p-5 text-sm leading-6 text-amber-900">
          No active paid creator plans are configured.
        </div>}
        <div className="mt-6 grid gap-4 sm:grid-cols-2">
          {billingEnabled && plans.map((plan) => (
            <article key={plan.id} className="rounded-2xl border border-slate-200 bg-white p-5">
              <h2 className="text-lg font-bold">{plan.name}</h2>
              <p className="mt-2 text-2xl font-bold">{plan.currency} {Number(plan.price_amount).toFixed(2)}</p>
              <p className="mt-1 text-sm text-slate-600">Valid for {plan.duration_days} days</p>
              <p className="mt-1 text-xs text-slate-500">{plan.publication_limit === null ? 'Unlimited public trip publications' : `${plan.publication_limit} publication(s) per entitlement`}</p>
              <button type="button" disabled={Boolean(workingPlan) || Boolean(activeSubscription)} onClick={() => void startCheckout(plan)} className="mt-5 w-full rounded-xl bg-slate-900 px-4 py-3 text-sm font-semibold text-white disabled:opacity-50">{workingPlan === plan.id ? 'Preparing checkout…' : activeSubscription ? 'Plan already active' : 'Continue to Razorpay'}</button>
            </article>
          ))}
        </div>
        <section className="mt-10 rounded-2xl border border-slate-200 bg-white p-5">
          <h2 className="text-xl font-bold">Billing help and history</h2>
          <p className="mt-2 text-sm leading-6 text-slate-600">View your creator-plan payments, request administrator review for a refund, or open a payment dispute. Refund requests do not trigger a payment automatically; refund availability depends on the approved policy.</p>
          {financeError && <p role="alert" className="mt-4 rounded-xl bg-rose-50 p-3 text-sm text-rose-700">{financeError}</p>}
          {financeNotice && <p role="status" className="mt-4 rounded-xl bg-emerald-50 p-3 text-sm text-emerald-800">{financeNotice}</p>}
          {financeLoading && <p className="mt-4 text-sm text-slate-500">Loading billing records…</p>}
          {!financeLoading && !payments.length && <p className="mt-4 rounded-xl bg-slate-50 p-4 text-sm text-slate-600">No creator-plan payments have been recorded for your account.</p>}
          <div className="mt-4 space-y-4">
            {payments.map((payment) => (
              <article key={payment.id} className="rounded-xl border border-slate-200 p-4">
                <div className="flex flex-wrap justify-between gap-2 text-sm">
                  <div><p className="font-semibold">{payment.currency} {(Number(payment.amount_paise) / 100).toFixed(2)} · {payment.status.replace(/_/g, ' ')}</p><p className="mt-1 text-xs text-slate-500">Created {new Date(payment.created_at).toLocaleString()}{payment.razorpay_payment_id ? ` · Provider reference ${payment.razorpay_payment_id}` : ''}</p></div>
                </div>
                {payment.razorpay_payment_id && (
                  <details className="mt-4 rounded-lg bg-slate-50 p-3">
                    <summary className="cursor-pointer text-sm font-semibold">Refund or dispute options</summary>
                    <div className="mt-4 grid gap-5 md:grid-cols-2">
                      <form onSubmit={(event) => void requestRefund(event, payment)} className="space-y-3">
                        <h3 className="text-sm font-bold">Request refund review</h3>
                        <label className="block text-xs font-medium">Amount ({payment.currency})
                          <input inputMode="decimal" value={refundAmounts[payment.id] ?? ''} onChange={(event) => setRefundAmounts((current) => ({ ...current, [payment.id]: event.target.value }))} placeholder="0.00" className="mt-1 block w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" required />
                        </label>
                        <label className="block text-xs font-medium">Reason
                          <textarea value={refundReasons[payment.id] ?? ''} onChange={(event) => setRefundReasons((current) => ({ ...current, [payment.id]: event.target.value }))} minLength={3} maxLength={500} rows={2} className="mt-1 block w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" required />
                        </label>
                        <button type="submit" disabled={Boolean(financeWorkingId)} className="rounded-lg bg-slate-900 px-4 py-2 text-xs font-semibold text-white disabled:opacity-50">{financeWorkingId === payment.id ? 'Submitting…' : 'Submit refund request'}</button>
                      </form>
                      <form onSubmit={(event) => void openDispute(event, payment)} className="space-y-3">
                        <h3 className="text-sm font-bold">Open payment dispute</h3>
                        <label className="block text-xs font-medium">Reason category
                          <select value={disputeCategories[payment.id] ?? 'OTHER'} onChange={(event) => setDisputeCategories((current) => ({ ...current, [payment.id]: event.target.value }))} className="mt-1 block w-full rounded-lg border border-slate-300 px-3 py-2 text-sm">
                            {['UNAUTHORIZED','DUPLICATE','NOT_RECEIVED','QUALITY','OTHER'].map((category) => <option key={category} value={category}>{category.replace(/_/g, ' ')}</option>)}
                          </select>
                        </label>
                        <label className="block text-xs font-medium">Details
                          <textarea value={disputeDescriptions[payment.id] ?? ''} onChange={(event) => setDisputeDescriptions((current) => ({ ...current, [payment.id]: event.target.value }))} minLength={10} maxLength={3000} rows={2} className="mt-1 block w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" required />
                        </label>
                        <button type="submit" disabled={Boolean(financeWorkingId)} className="rounded-lg border border-slate-400 px-4 py-2 text-xs font-semibold text-slate-800 disabled:opacity-50">{financeWorkingId === payment.id ? 'Submitting…' : 'Open dispute'}</button>
                      </form>
                    </div>
                  </details>
                )}
              </article>
            ))}
          </div>
          {!!refundRequests.length && <div className="mt-6"><h3 className="font-bold">Refund request status</h3><ul className="mt-2 space-y-2">{refundRequests.map((request) => <li key={request.id} className="rounded-lg bg-slate-50 p-3 text-xs"><strong>{request.status.replace(/_/g, ' ')}</strong> · {Number(request.amount_paise) / 100} · {new Date(request.created_at).toLocaleString()}<p className="mt-1 text-slate-600">{request.reason}</p></li>)}</ul></div>}
          {!!disputes.length && <div className="mt-6"><h3 className="font-bold">Payment dispute status</h3><ul className="mt-2 space-y-2">{disputes.map((dispute) => <li key={dispute.id} className="rounded-lg bg-slate-50 p-3 text-xs"><strong>{dispute.status.replace(/_/g, ' ')}</strong> · {dispute.category.replace(/_/g, ' ')} · {new Date(dispute.created_at).toLocaleString()}<p className="mt-1 whitespace-pre-wrap text-slate-600">{dispute.description}</p></li>)}</ul></div>}
        </section>
      </main>
    </div>
  );
}

async function ensureRazorpayScript() {
  if (window.Razorpay) return;
  await new Promise<void>((resolve, reject) => {
    const existing = document.querySelector<HTMLScriptElement>('script[data-razorpay-checkout]');
    if (existing) {
      existing.addEventListener('load', () => resolve(), { once: true });
      existing.addEventListener('error', () => reject(new Error('Razorpay checkout could not be loaded.')), { once: true });
      return;
    }
    const script = document.createElement('script');
    script.src = 'https://checkout.razorpay.com/v1/checkout.js';
    script.async = true;
    script.dataset.razorpayCheckout = 'true';
    script.onload = () => resolve();
    script.onerror = () => reject(new Error('Razorpay checkout could not be loaded.'));
    document.body.appendChild(script);
  });
  if (!window.Razorpay) throw new Error('Razorpay checkout did not initialize.');
}
