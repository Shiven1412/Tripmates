export type TripListTab = 'All trips' | 'Upcoming' | 'Drafts' | 'Past';

export type TripListItem = {
  status?: string | null;
  end_date?: string | null;
};

export function filterTripsByTab<T extends TripListItem>(
  trips: T[],
  activeTab: TripListTab,
  today: string,
): T[] {
  if (activeTab === 'Drafts') return trips.filter((trip) => trip.status === 'DRAFT');
  if (activeTab === 'Upcoming') {
    return trips.filter((trip) => trip.status === 'OPEN' || trip.status === 'FULL')
      .filter((trip) => !trip.end_date || trip.end_date >= today);
  }
  if (activeTab === 'Past') {
    return trips.filter((trip) => trip.status === 'ARCHIVED' || Boolean(trip.end_date && trip.end_date < today));
  }
  return trips;
}
