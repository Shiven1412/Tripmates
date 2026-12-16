import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { getBearerToken, getRequiredEnv, isAllowedOrigin, jsonResponse } from '../_shared/http.ts';

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return jsonResponse(request, {});
  if (request.method !== 'POST') return jsonResponse(request, { error: 'Method not allowed.' }, 405);
  if (!isAllowedOrigin(request)) return jsonResponse(request, { error: 'Origin is not allowed.' }, 403);
  if (Deno.env.get('CREATOR_BILLING_ENABLED') !== 'true') {
    return jsonResponse(request, { error: 'Creator subscription checkout is disabled during the beta.' }, 409);
  }

  try {
    const token = getBearerToken(request);
    if (!token) return jsonResponse(request, { error: 'Sign in before starting checkout.' }, 401);
    const supabaseUrl = getRequiredEnv('SUPABASE_URL');
    const anonKey = getRequiredEnv('SUPABASE_ANON_KEY');
    const serviceKey = getRequiredEnv('SUPABASE_SERVICE_ROLE_KEY');
    const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: `Bearer ${token}` } } });
    const { data: userData, error: authError } = await userClient.auth.getUser();
    if (authError || !userData.user) return jsonResponse(request, { error: 'The current account could not be verified.' }, 401);

    const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const { data: profile, error: profileError } = await service.from('profiles')
      .select('role').eq('id', userData.user.id).maybeSingle();
    if (profileError) throw profileError;
    if (!profile || !['TRAVEL_AGENT', 'ADMIN'].includes(profile.role)) {
      return jsonResponse(request, { error: 'An approved creator account is required for a paid creator plan.' }, 403);
    }

    const payload = await request.json();
    const planId = typeof payload.plan_id === 'string' ? payload.plan_id : '';
    const idempotencyKey = typeof payload.idempotency_key === 'string' ? payload.idempotency_key : '';
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(idempotencyKey)) {
      return jsonResponse(request, { error: 'A valid checkout request ID is required.' }, 400);
    }
    const { data: plan, error: planError } = await service.from('creator_subscription_plans')
      .select('id, name, price_amount, currency, duration_days, publication_limit, active')
      .eq('id', planId).maybeSingle();
    if (planError) throw planError;
    if (!plan || !plan.active || Number(plan.price_amount) <= 0 || plan.duration_days <= 0
      || plan.currency !== 'INR' || !Number.isSafeInteger(Math.round(Number(plan.price_amount) * 100))) {
      return jsonResponse(request, { error: 'No eligible paid creator plan is configured. Checkout is disabled.' }, 409);
    }

    const { data: activeSubscription, error: subscriptionError } = await service.from('creator_subscriptions')
      .select('id').eq('creator_id', userData.user.id).eq('status', 'ACTIVE').gt('expires_at', new Date().toISOString()).limit(1);
    if (subscriptionError) throw subscriptionError;
    if (activeSubscription?.length) return jsonResponse(request, { error: 'An active creator subscription already exists.' }, 409);

    const keyId = getRequiredEnv('RAZORPAY_KEY_ID');
    const { data: priorOrder, error: priorError } = await service.from('creator_payment_orders')
      .select('id, razorpay_order_id, amount_paise, currency, status')
      .eq('creator_id', userData.user.id).eq('idempotency_key', idempotencyKey).maybeSingle();
    if (priorError) throw priorError;
    if (priorOrder?.razorpay_order_id) {
      return jsonResponse(request, { order_id: priorOrder.razorpay_order_id, amount: priorOrder.amount_paise, currency: priorOrder.currency, key_id: keyId });
    }
    if (priorOrder) return jsonResponse(request, { error: 'This checkout request is already being prepared. Start a new checkout if it does not complete.' }, 409);

    const { data: pendingOrder, error: pendingError } = await service.from('creator_payment_orders')
      .select('id, plan_id, razorpay_order_id, amount_paise, currency')
      .eq('creator_id', userData.user.id).eq('status', 'CREATED').maybeSingle();
    if (pendingError) throw pendingError;
    if (pendingOrder) {
      if (pendingOrder.plan_id === plan.id && pendingOrder.razorpay_order_id) {
        return jsonResponse(request, { order_id: pendingOrder.razorpay_order_id, amount: pendingOrder.amount_paise, currency: pendingOrder.currency, key_id: keyId });
      }
      return jsonResponse(request, { error: 'A creator checkout is already pending. Complete or reconcile it before starting another.' }, 409);
    }

    const keySecret = getRequiredEnv('RAZORPAY_KEY_SECRET');
    const amountPaise = Math.round(Number(plan.price_amount) * 100);
    const { data: orderRecord, error: insertError } = await service.from('creator_payment_orders')
      .insert({
        creator_id: userData.user.id,
        plan_id: plan.id,
        amount_paise: amountPaise,
        duration_days_snapshot: plan.duration_days,
        publication_limit_snapshot: plan.publication_limit,
        currency: plan.currency,
        status: 'CREATED',
        idempotency_key: idempotencyKey,
      }).select('id').single();
    if (insertError?.code === '23505') {
      const { data: duplicate, error: duplicateError } = await service.from('creator_payment_orders')
        .select('id, razorpay_order_id, amount_paise, currency')
        .eq('creator_id', userData.user.id).eq('idempotency_key', idempotencyKey).maybeSingle();
      if (duplicateError) throw duplicateError;
      if (duplicate?.razorpay_order_id) {
        return jsonResponse(request, { order_id: duplicate.razorpay_order_id, amount: duplicate.amount_paise, currency: duplicate.currency, key_id: keyId });
      }
      const { data: pending, error: pendingLookupError } = await service.from('creator_payment_orders')
        .select('id, plan_id, razorpay_order_id, amount_paise, currency')
        .eq('creator_id', userData.user.id).eq('status', 'CREATED').maybeSingle();
      if (pendingLookupError) throw pendingLookupError;
      if (pending?.plan_id === plan.id && pending.razorpay_order_id) {
        return jsonResponse(request, { order_id: pending.razorpay_order_id, amount: pending.amount_paise, currency: pending.currency, key_id: keyId });
      }
      return jsonResponse(request, { error: 'This checkout request is already being prepared. Start a new checkout if it does not complete.' }, 409);
    }
    if (insertError) throw insertError;

    const auth = btoa(`${keyId}:${keySecret}`);
    const orderResponse = await fetch('https://api.razorpay.com/v1/orders', {
      method: 'POST',
      headers: { Authorization: `Basic ${auth}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        amount: amountPaise,
        currency: plan.currency,
        receipt: orderRecord.id.replaceAll('-', '').slice(0, 40),
        notes: { creator_payment_order_id: orderRecord.id, plan_code: plan.name.slice(0, 200) },
      }),
    });
    if (!orderResponse.ok) {
      await orderResponse.text();
      await service.from('creator_payment_orders').update({ status: 'FAILED', updated_at: new Date().toISOString() }).eq('id', orderRecord.id);
      console.error('Razorpay order creation failed', orderResponse.status);
      return jsonResponse(request, { error: 'The payment provider could not create an order. No payment was taken.' }, 502);
    }
    const order = await orderResponse.json();
    const { error: updateError } = await service.from('creator_payment_orders')
      .update({ razorpay_order_id: order.id, updated_at: new Date().toISOString() })
      .eq('id', orderRecord.id);
    if (updateError) throw updateError;
    return jsonResponse(request, { order_id: order.id, amount: order.amount, currency: order.currency, key_id: keyId });
  } catch (error) {
    console.error('Creator checkout failed', error);
    return jsonResponse(request, { error: error instanceof Error ? error.message : 'Creator checkout failed.' }, 500);
  }
});
