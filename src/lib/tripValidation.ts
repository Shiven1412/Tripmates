type TripDraftValidationInput = {
  title: string;
  tripType: string;
  destination: string;
  startDate: string;
  endDate: string;
  shortDescription: string;
  maxMembers: number;
  budgetAccommodation: number;
  budgetTransport: number;
  budgetFood: number;
  budgetActivities: number;
  budgetOther: number;
};

export function validateTripDraft(draft: TripDraftValidationInput, requirePublishFields = false): string | null {
  if (!Number.isInteger(draft.maxMembers) || draft.maxMembers < 2 || draft.maxMembers > 50) {
    return 'Choose a maximum group size from 2 to 50, including the organizer.';
  }

  const budgets = [
    draft.budgetAccommodation,
    draft.budgetTransport,
    draft.budgetFood,
    draft.budgetActivities,
    draft.budgetOther,
  ];
  if (budgets.some((budget) => !Number.isFinite(budget) || budget < 0)) {
    return 'Budget amounts must be valid non-negative numbers.';
  }

  if (draft.shortDescription.length > 180) {
    return 'Keep the trip description within 180 characters.';
  }

  if (draft.startDate && draft.endDate && draft.endDate < draft.startDate) {
    return 'The end date must not be before the start date.';
  }

  if (requirePublishFields) {
    if (!draft.title.trim() || !draft.tripType || !draft.destination.trim()) {
      return 'Add a trip title, trip type, and destination before publishing.';
    }
    if (!draft.startDate || !draft.endDate) {
      return 'Choose a start and end date before publishing.';
    }
  }

  return null;
}
