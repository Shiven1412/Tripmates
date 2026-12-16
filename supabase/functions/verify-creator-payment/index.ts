import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { constantTimeEqual, getBearerToken, getRequiredEnv, hmacHex, isAllowedOrigin, jsonResponse } from '../_shared/http.ts';

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return jsonResponse(request, {});
  if (request.method !== 'POST') return jsonResponse(request, { error: 'Method not allowed.' }, 405);
  if (!isAllowedOrigin(request)) return jsonResponse(request, { error: 'Origin is not allowed.' }, 403);
  if (Deno.env.get('CREATOR_BILLING_ENABLED') !== 'true') {
    return jsonResponse(request, { error: 'Creator payment verification is disabled during the beta.' }, 409);
  }

  try {
    const token = getBearerToken(request);
    if (!token) return jsonResponse(request, { error: 'Sign in before verifying a payment.' }, 401);
    const supabaseUrl = getRequiredEnv('SUPABASE_URL');
    const anonKey = getRequiredEnv('SUPABASE_ANON_KEY');
    const serviceKey = getRequiredEnv('SUPABASE_SERVICE_ROLE_KEY');
    const keyId = getRequiredEnv('RAZORPAY_KEY_ID');
    const keySecret = getRequiredEnv('RAZORPAY_KEY_SECRET');
    const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: `Bearer ${token}` } } });
    const { data: userData, error: authError } = await userClient.auth.getUser();
    if (authError || !userData.user) return jsonResponse(request, { error: 'The current account could not be verified.' }, 401);

    const body = await request.json();
    const orderId = typeof body.razorpay_order_id === 'string' ? body.razorpay_order_id : '';
    const paymentId = typeof body.razorpay_payment_id === 'string' ? body.razorpay_payment_id : '';
    const signature = typeof body.razorpay_signature === 'string' ? body.razorpay_signature : '';
    if (!orderId || !paymentId || !signature) return jsonResponse(request, { error: 'Payment verification fields are required.' }, 400);
    const expected = await hmacHex(keySecret, `${orderId}|${paymentId}`);
    if (!constantTimeEqual(expected, signature)) return jsonResponse(request, { error: 'Payment signature verification failed.' }, 400);

    const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const { data: record, error: orderError } = await service.from('creator_payment_orders')
      .select('id, creator_id, amount_paise, currency, status')
      .eq('razorpay_order_id', orderId).eq('creator_id', userData.user.id).maybeSingle();
    if (orderError) throw orderError;
    if (!record) return jsonResponse(request, { error: 'The payment order does not belong to this account.' }, 404);
    if (record.status === 'PAID') return jsonResponse(request, { status: 'PAID' });

    const providerResponse = await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(paymentId)}`, {
      headers: { Authorization: `Basic ${btoa(`${keyId}:${keySecret}`)}` },
    });
    if (!providerResponse.ok) {
      console.error('Razorpay payment lookup failed', providerResponse.status);
      return jsonResponse(request, { error: 'The provider could not confirm the payment. Retry verification later.' }, 502);
    }
    const payment = await providerResponse.json();
    if (payment.order_id !== orderId || payment.amount !== record.amount_paise || payment.currency !== record.currency) {
      return jsonResponse(request, { error: 'Provider payment details do not match the stored order.' }, 409);
    }
    if (payment.status !== 'captured') return jsonResponse(request, { status: payment.status ?? 'pending' }, 202);

    const { error: completionError } = await service.rpc('complete_creator_payment', {
      p_order_id: orderId,
      p_payment_id: paymentId,
      p_amount_paise: payment.amount,
      p_currency: payment.currency,
    });
    if (completionError) throw completionError;
    return jsonResponse(request, { status: 'PAID' });
  } catch (error) {
    console.error('Creator payment verification failed', error);
    return jsonResponse(request, { error: error instanceof Error ? error.message : 'Payment verification failed.' }, 500);
  }
});
