-- Customer-initiated finance actions. Refund requests enter the existing
-- admin queue and are not sent to Razorpay until an administrator processes them.

create or replace function public.request_creator_refund(
  p_payment_order_id uuid,
  p_amount_paise bigint,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_payment public.creator_payment_orders%rowtype;
  v_reserved_amount bigint;
  v_refund_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in to request a refund.' using errcode = '42501';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'Refund amount and reason are required.' using errcode = '22023';
  end if;

  select * into v_payment
  from public.creator_payment_orders
  where id = p_payment_order_id and creator_id = auth.uid()
  for update;
  if not found or v_payment.status not in ('PAID','PARTIALLY_REFUNDED')
    or v_payment.razorpay_payment_id is null then
    raise exception 'Only your captured creator payments can be submitted for refund review.' using errcode = 'P0002';
  end if;

  select coalesce(sum(amount_paise), 0) into v_reserved_amount
  from public.creator_refund_requests
  where payment_order_id = p_payment_order_id
    and status in ('REQUESTED','PROCESSING','SUCCEEDED');
  if v_reserved_amount + p_amount_paise > v_payment.amount_paise then
    raise exception 'Requested refund exceeds the remaining captured amount.' using errcode = '22023';
  end if;

  insert into public.creator_refund_requests (
    payment_order_id, requested_by, amount_paise, reason, status
  ) values (
    p_payment_order_id, auth.uid(), p_amount_paise, trim(p_reason), 'REQUESTED'
  ) returning id into v_refund_id;
  return v_refund_id;
end;
$$;
revoke all on function public.request_creator_refund(uuid, bigint, text) from public, anon;
grant execute on function public.request_creator_refund(uuid, bigint, text) to authenticated;

create or replace function public.submit_creator_payment_dispute(
  p_payment_order_id uuid,
  p_category text,
  p_description text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_payment public.creator_payment_orders%rowtype;
  v_dispute_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in to open a payment dispute.' using errcode = '42501';
  end if;
  if p_category not in ('UNAUTHORIZED','DUPLICATE','NOT_RECEIVED','QUALITY','OTHER')
    or char_length(trim(coalesce(p_description, ''))) not between 10 and 3000 then
    raise exception 'Payment dispute details are invalid.' using errcode = '22023';
  end if;

  select * into v_payment
  from public.creator_payment_orders
  where id = p_payment_order_id and creator_id = auth.uid()
  for update;
  if not found then
    raise exception 'Payment record not found.' using errcode = 'P0002';
  end if;
  if v_payment.razorpay_payment_id is null
    or v_payment.status not in ('PAID','PARTIALLY_REFUNDED','REFUNDED') then
    raise exception 'Only captured creator payments can be disputed.' using errcode = '22023';
  end if;

  insert into public.platform_disputes (
    source, external_reference, payment_order_id, opened_by, amount_paise,
    currency, category, description
  ) values (
    'CREATOR_PAYMENT', v_payment.razorpay_payment_id, v_payment.id, auth.uid(),
    v_payment.amount_paise, v_payment.currency, p_category, trim(p_description)
  ) returning id into v_dispute_id;

  insert into public.platform_risk_signals (
    source, subject_user_id, related_dispute_id, signal_code, severity, summary
  ) values (
    'PAYMENT_DISPUTE', auth.uid(), v_dispute_id, 'CUSTOMER_DISPUTE_OPENED', 'MEDIUM',
    'A customer opened a creator payment dispute for human review.'
  );
  return v_dispute_id;
end;
$$;
revoke all on function public.submit_creator_payment_dispute(uuid, text, text) from public, anon;
grant execute on function public.submit_creator_payment_dispute(uuid, text, text) to authenticated;
