import { supabase } from './supabase';

export type TripBudgetVersion = {
  id: string;
  trip_id: string;
  budget_id: string;
  version_number: number;
  base_total_paise: number;
  fee_configuration_id: string | null;
  fee_percentage_basis_points: number;
  fixed_fee_paise_snapshot: number;
  minimum_fee_paise_snapshot: number | null;
  maximum_fee_paise_snapshot: number | null;
  fee_amount_paise: number;
  final_total_paise: number;
  paying_member_count: number;
  rounding_remainder_paise: number;
  published_by: string;
  published_at: string;
  revision_reason: string | null;
};

export type TripBudgetItem = {
  id: string;
  version_id: string;
  expense_name: string;
  description: string | null;
  category: string | null;
  amount_paise: number;
  sort_order: number;
};

export type TripBudgetAllocation = {
  id: string;
  version_id: string;
  trip_id: string;
  user_id: string;
  amount_paise: number;
  previous_amount_paise: number | null;
  paid_amount_paise: number;
  payment_status: string;
  payment_reported_at: string | null;
  payment_confirmed_at: string | null;
  payment_confirmed_by: string | null;
  provider_reference: string | null;
  consent_required: boolean;
  consented_at: string | null;
};

export type TripBudgetFee = {
  configuration_id: string | null;
  active: boolean;
  percentage_basis_points: number;
  fixed_fee_paise: number;
  minimum_fee_paise: number | null;
  maximum_fee_paise: number | null;
  effective_at: string | null;
};

export type TripBudgetPaymentEvent = {
  id: string;
  allocation_id: string;
  user_id: string;
  actor_id: string;
  action: 'OUTSIDE_PAYMENT_REPORTED' | 'OUTSIDE_PAYMENT_CONFIRMED';
  amount_paise: number;
  created_at: string;
};

export type TripBudgetSnapshot = {
  versions: TripBudgetVersion[];
  items: TripBudgetItem[];
  allocations: TripBudgetAllocation[];
  paymentEvents: TripBudgetPaymentEvent[];
  currentVersionNumber: number | null;
};

export async function fetchTripBudgetSnapshot(tripId: string): Promise<TripBudgetSnapshot> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { data: budget, error: budgetError } = await supabase
    .from('trip_budgets')
    .select('id, current_version_number')
    .eq('trip_id', tripId)
    .maybeSingle();
  if (budgetError) throw budgetError;
  if (!budget) return { versions: [], items: [], allocations: [], paymentEvents: [], currentVersionNumber: null };

  const { data: versions, error: versionsError } = await supabase
    .from('trip_budget_versions')
    .select('id, trip_id, budget_id, version_number, base_total_paise, fee_configuration_id, fee_percentage_basis_points, fixed_fee_paise_snapshot, minimum_fee_paise_snapshot, maximum_fee_paise_snapshot, fee_amount_paise, final_total_paise, paying_member_count, rounding_remainder_paise, published_by, published_at, revision_reason')
    .eq('budget_id', budget.id)
    .order('version_number', { ascending: false });
  if (versionsError) throw versionsError;
  const versionRows = (versions ?? []) as TripBudgetVersion[];
  if (!versionRows.length) {
    return {
      versions: [],
      items: [],
      allocations: [],
      paymentEvents: [],
      currentVersionNumber: budget.current_version_number,
    };
  }

  const versionIds = versionRows.map((version) => version.id);
  const [itemsResult, allocationsResult] = await Promise.all([
    supabase.from('trip_budget_items')
      .select('id, version_id, expense_name, description, category, amount_paise, sort_order')
      .in('version_id', versionIds)
      .order('sort_order'),
    supabase.from('trip_budget_allocations')
      .select('id, version_id, trip_id, user_id, amount_paise, previous_amount_paise, paid_amount_paise, payment_status, payment_reported_at, payment_confirmed_at, payment_confirmed_by, provider_reference, consent_required, consented_at')
      .in('version_id', versionIds),
  ]);
  if (itemsResult.error) throw itemsResult.error;
  if (allocationsResult.error) throw allocationsResult.error;

  const allocationRows = (allocationsResult.data ?? []) as TripBudgetAllocation[];
  const allocationIds = allocationRows.map((allocation) => allocation.id);
  const eventResult = allocationIds.length
    ? await supabase.from('trip_budget_payment_events')
      .select('id, allocation_id, user_id, actor_id, action, amount_paise, created_at')
      .in('allocation_id', allocationIds)
      .order('created_at', { ascending: false })
    : { data: [], error: null };
  if (eventResult.error) throw eventResult.error;

  return {
    versions: versionRows,
    items: (itemsResult.data ?? []) as TripBudgetItem[],
    allocations: allocationRows,
    paymentEvents: (eventResult.data ?? []) as TripBudgetPaymentEvent[],
    currentVersionNumber: budget.current_version_number,
  };
}

export async function fetchCurrentTripBudgetFee(): Promise<TripBudgetFee> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { data, error } = await supabase.rpc('get_current_trip_budget_fee');
  if (error) throw error;
  const fee = Array.isArray(data) ? data[0] : data;
  if (!fee) throw new Error('The database did not return current trip-budget fee settings.');
  return fee as TripBudgetFee;
}

export type TripBudgetItemInput = {
  expense_name: string;
  description: string | null;
  category: string | null;
  amount_paise: string;
};

export async function publishTripBudget(
  tripId: string,
  items: TripBudgetItemInput[],
  revisionReason: string,
  idempotencyKey: string,
): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { data, error } = await supabase.rpc('publish_trip_budget', {
    p_trip_id: tripId,
    p_items: items,
    p_revision_reason: revisionReason.trim() || null,
    p_idempotency_key: idempotencyKey,
  });
  if (error) throw error;
  if (typeof data !== 'string') throw new Error('The database did not return the published budget version.');
  return data;
}

export async function acceptTripBudgetRevision(versionId: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { error } = await supabase.rpc('accept_trip_budget_revision', { p_version_id: versionId });
  if (error) throw error;
}

export async function reportTripBudgetExternalPayment(allocationId: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { error } = await supabase.rpc('report_trip_budget_external_payment', { p_allocation_id: allocationId });
  if (error) throw error;
}

export async function confirmTripBudgetExternalPayment(allocationId: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.');
  const { error } = await supabase.rpc('confirm_trip_budget_external_payment', { p_allocation_id: allocationId });
  if (error) throw error;
}
