import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { constantTimeEqual, getRequiredEnv, hmacHex, jsonResponse } from '../_shared/http.ts';

Deno.serve(async (request) => {
  if (request.method !== 'POST') return jsonResponse(request, { error: 'Method not allowed.' }, 405);
  if (Deno.env.get('CREATOR_BILLING_ENABLED') !== 'true') {
    return jsonResponse(request, { error: 'Creator payment processing is disabled during the beta.' }, 409);
  }

  try {
    const supabaseUrl = getRequiredEnv('SUPABASE_URL');
    const serviceKey = getRequiredEnv('SUPABASE_SERVICE_ROLE_KEY');
    const webhookSecret = getRequiredEnv('RAZORPAY_WEBHOOK_SECRET');
    const rawBody = await request.text();
    const signature = request.headers.get('x-razorpay-signature') ?? '';
    const expected = await hmacHex(webhookSecret, rawBody);
    if (!signature || !constantTimeEqual(expected, signature)) {
      return jsonResponse(request, { error: 'Webhook signature verification failed.' }, 400);
    }
    const eventId = request.headers.get('x-razorpay-event-id') ?? '';
    if (!eventId || eventId.length > 255) return jsonResponse(request, { error: 'Provider event ID is required.' }, 400);

    const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const event = JSON.parse(rawBody);
    const eventType = typeof event.event === 'string' ? event.event : 'unknown';
    const { error: eventInsertError } = await service.from('razorpay_webhook_events')
      .upsert({ event_id: eventId, event_type: eventType }, { onConflict: 'event_id', ignoreDuplicates: true });
    if (eventInsertError) throw eventInsertError;
    const { data: existingEvent, error: existingError } = await service.from('razorpay_webhook_events')
      .select('processed_at').eq('event_id', eventId).single();
    if (existingError) throw existingError;
    if (existingEvent.processed_at) return jsonResponse(request, { received: true, duplicate: true });

    if (eventType === 'payment.captured') {
      const payment = event.payload?.payment?.entity;
      if (!payment?.order_id || !payment?.id) throw new Error('Captured payment payload is missing provider references.');
      const { error } = await service.rpc('complete_creator_payment', {
        p_order_id: payment.order_id,
        p_payment_id: payment.id,
        p_amount_paise: payment.amount,
        p_currency: payment.currency,
      });
      if (error) throw error;
    } else if (eventType === 'refund.processed' || eventType === 'refund.failed') {
      const refund = event.payload?.refund?.entity;
      const refundRequestId = refund?.notes?.refund_request_id;
      if (typeof refundRequestId === 'string') {
        const { error } = await service.rpc('complete_creator_refund', {
          p_refund_request_id: refundRequestId,
          p_provider_refund_id: refund?.id ?? null,
          p_succeeded: eventType === 'refund.processed',
          p_failure_reason: eventType === 'refund.failed' ? 'Razorpay marked the refund as failed.' : null,
          p_amount_paise: refund?.amount ?? null,
        });
        if (error) throw error;
      }
    }

    const { error: markError } = await service.from('razorpay_webhook_events')
      .update({ processed_at: new Date().toISOString(), processing_error: null }).eq('event_id', eventId);
    if (markError) throw markError;
    return jsonResponse(request, { received: true });
  } catch (error) {
    console.error('Razorpay webhook processing failed', error);
    return jsonResponse(request, { error: 'Webhook could not be processed; provider retry is required.' }, 500);
  }
});
