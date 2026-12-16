import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { getBearerToken, getRequiredEnv, isAllowedOrigin, jsonResponse } from '../_shared/http.ts';

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return jsonResponse(request, {});
  if (request.method !== 'POST') return jsonResponse(request, { error: 'Method not allowed.' }, 405);
  if (!isAllowedOrigin(request)) return jsonResponse(request, { error: 'Origin is not allowed.' }, 403);

  try {
    const token = getBearerToken(request);
    if (!token) return jsonResponse(request, { error: 'Administrator sign-in is required.' }, 401);
    const supabaseUrl = getRequiredEnv('SUPABASE_URL');
    const anonKey = getRequiredEnv('SUPABASE_ANON_KEY');
    const serviceKey = getRequiredEnv('SUPABASE_SERVICE_ROLE_KEY');
    if (Deno.env.get('CREATOR_REFUNDS_ENABLED') !== 'true') {
      return jsonResponse(request, { error: 'Provider refunds are disabled until an approved refund policy is configured.' }, 503);
    }
    const keyId = getRequiredEnv('RAZORPAY_KEY_ID');
    const keySecret = getRequiredEnv('RAZORPAY_KEY_SECRET');
    const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: `Bearer ${token}` } } });
    const { data: userData, error: authError } = await userClient.auth.getUser();
    if (authError || !userData.user) return jsonResponse(request, { error: 'The current account could not be verified.' }, 401);

    const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const { data: profile, error: profileError } = await service.from('profiles')
      .select('role').eq('id', userData.user.id).maybeSingle();
    if (profileError) throw profileError;
    if (profile?.role !== 'ADMIN') return jsonResponse(request, { error: 'Administrator access is required.' }, 403);

    const body = await request.json();
    const requestId = typeof body.refund_request_id === 'string' ? body.refund_request_id : '';
    if (!requestId) return jsonResponse(request, { error: 'Refund request ID is required.' }, 400);
    const { data: refund, error: refundError } = await service.from('creator_refund_requests')
      .select('id, payment_order_id, amount_paise, reason, status, razorpay_refund_id')
      .eq('id', requestId).maybeSingle();
    if (refundError) throw refundError;
    if (!refund) return jsonResponse(request, { error: 'Refund request not found.' }, 404);
    if (refund.status !== 'REQUESTED' && !(refund.status === 'PROCESSING' && refund.razorpay_refund_id)) {
      return jsonResponse(request, { error: `Refund request is ${refund.status.toLowerCase()} and cannot be submitted again.` }, 409);
    }
    const { data: payment, error: paymentError } = await service.from('creator_payment_orders')
      .select('razorpay_payment_id, status')
      .eq('id', refund.payment_order_id).maybeSingle();
    if (paymentError) throw paymentError;
    if (!payment?.razorpay_payment_id || (refund.status === 'REQUESTED' && !['PAID', 'PARTIALLY_REFUNDED'].includes(payment.status))) {
      return jsonResponse(request, { error: 'The provider payment is not eligible for refund.' }, 409);
    }

    if (refund.status === 'PROCESSING' && refund.razorpay_refund_id) {
      const reconciliationResponse = await fetch(`https://api.razorpay.com/v1/refunds/${encodeURIComponent(refund.razorpay_refund_id)}`, {
        headers: { Authorization: `Basic ${btoa(`${keyId}:${keySecret}`)}` },
      });
      if (!reconciliationResponse.ok) {
        console.error('Razorpay refund reconciliation failed', reconciliationResponse.status);
        return jsonResponse(request, { error: 'The provider could not confirm this refund. Reconcile it manually before taking further action.' }, 502);
      }
      const providerRefund = await reconciliationResponse.json();
      if (providerRefund.payment_id !== payment.razorpay_payment_id || providerRefund.amount !== refund.amount_paise) {
        return jsonResponse(request, { error: 'Provider refund details do not match the recorded request.' }, 409);
      }
      if (providerRefund.status === 'processed' || providerRefund.status === 'failed') {
        const { error: reconcileError } = await service.rpc('complete_creator_refund', {
          p_refund_request_id: refund.id,
          p_provider_refund_id: providerRefund.id,
          p_succeeded: providerRefund.status === 'processed',
          p_failure_reason: providerRefund.status === 'failed' ? 'Razorpay marked the refund as failed.' : null,
          p_amount_paise: providerRefund.amount,
        });
        if (reconcileError) throw reconcileError;
        return jsonResponse(request, { status: providerRefund.status === 'processed' ? 'SUCCEEDED' : 'FAILED', refund_id: providerRefund.id });
      }
      return jsonResponse(request, { status: 'PROCESSING', refund_id: providerRefund.id });
    }

    const { data: claimed, error: claimError } = await service.from('creator_refund_requests')
      .update({ status: 'PROCESSING', updated_at: new Date().toISOString() })
      .eq('id', requestId).eq('status', 'REQUESTED').select('id').maybeSingle();
    if (claimError) throw claimError;
    if (!claimed) return jsonResponse(request, { error: 'Another request is already processing this refund.' }, 409);

    let response: Response;
    try {
      response = await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(payment.razorpay_payment_id)}/refund`, {
        method: 'POST',
        headers: {
          Authorization: `Basic ${btoa(`${keyId}:${keySecret}`)}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          amount: refund.amount_paise,
          notes: { refund_request_id: refund.id, reason: refund.reason.slice(0, 200) },
        }),
      });
    } catch (error) {
      console.error('Razorpay refund outcome is unknown; leaving request in PROCESSING for reconciliation.', error);
      return jsonResponse(request, { status: 'PROCESSING', message: 'Provider response was interrupted. Do not retry; reconcile this request in the Razorpay dashboard.' }, 202);
    }

    if (!response.ok) {
      const providerBody = await response.text();
      const failureReason = `Provider rejected refund (HTTP ${response.status}).`;
      const { error: reconcileError } = await service.rpc('complete_creator_refund', {
        p_refund_request_id: refund.id,
        p_provider_refund_id: null,
        p_succeeded: false,
        p_failure_reason: failureReason,
        p_amount_paise: null,
      });
      if (reconcileError) throw reconcileError;
      console.error('Razorpay rejected refund', response.status, providerBody.slice(0, 500));
      return jsonResponse(request, { error: failureReason }, 502);
    }

    const providerRefund = await response.json();
    if (!providerRefund.id || !['processed', 'pending'].includes(providerRefund.status)) {
      console.error('Unexpected Razorpay refund response', JSON.stringify(providerRefund).slice(0, 500));
      return jsonResponse(request, { status: 'PROCESSING', message: 'Provider accepted the request; status needs reconciliation.' }, 202);
    }
    if (providerRefund.status === 'processed') {
      const { error: reconcileError } = await service.rpc('complete_creator_refund', {
        p_refund_request_id: refund.id,
        p_provider_refund_id: providerRefund.id,
        p_succeeded: true,
        p_failure_reason: null,
        p_amount_paise: providerRefund.amount,
      });
      if (reconcileError) throw reconcileError;
    } else {
      const { error: updateError } = await service.from('creator_refund_requests')
        .update({ razorpay_refund_id: providerRefund.id, updated_at: new Date().toISOString() })
        .eq('id', refund.id).eq('status', 'PROCESSING');
      if (updateError) throw updateError;
    }
    return jsonResponse(request, { status: providerRefund.status === 'processed' ? 'SUCCEEDED' : 'PROCESSING', refund_id: providerRefund.id });
  } catch (error) {
    console.error('Creator refund processing failed', error);
    return jsonResponse(request, { error: 'Refund processing failed. Inspect the database and provider dashboard before retrying.' }, 500);
  }
});
