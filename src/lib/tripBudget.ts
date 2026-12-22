export type BudgetMemberAllocation = { userId: string; amountPaise: bigint };

export function parseRupeesToPaise(input: string): bigint | null {
  const value = input.trim();
  const match = /^(0|[1-9]\d*)(?:\.(\d{1,2}))?$/.exec(value);
  if (!match) return null;
  const paise = BigInt(match[1]) * 100n + BigInt((match[2] ?? '').padEnd(2, '0') || '0');
  return paise > 0n ? paise : null;
}

export function parsePercentToBasisPoints(input: string): number | null {
  const value = input.trim();
  const match = /^(0|[1-9]\d{0,2})(?:\.(\d{1,2}))?$/.exec(value);
  if (!match) return null;
  const basisPoints = Number(match[1]) * 100 + Number((match[2] ?? '').padEnd(2, '0') || '0');
  return basisPoints <= 10000 ? basisPoints : null;
}

export function calculateFeePaise(
  baseTotalPaise: bigint,
  percentageBasisPoints: number,
  fixedFeePaise = 0n,
  minimumFeePaise: bigint | null = null,
  maximumFeePaise: bigint | null = null,
): bigint {
  if (baseTotalPaise < 0n || fixedFeePaise < 0n
    || !Number.isInteger(percentageBasisPoints)
    || percentageBasisPoints < 0 || percentageBasisPoints > 10000
    || (minimumFeePaise !== null && minimumFeePaise < 0n)
    || (maximumFeePaise !== null && maximumFeePaise < 0n)
    || (minimumFeePaise !== null && maximumFeePaise !== null && maximumFeePaise < minimumFeePaise)) {
    throw new RangeError('Fee inputs must be valid non-negative paise and basis-point values.');
  }

  let fee = (baseTotalPaise * BigInt(percentageBasisPoints) + 5000n) / 10000n + fixedFeePaise;
  if (minimumFeePaise !== null && fee < minimumFeePaise) fee = minimumFeePaise;
  if (maximumFeePaise !== null && fee > maximumFeePaise) fee = maximumFeePaise;
  return fee;
}

export function splitBudgetPaise(totalPaise: bigint, orderedUserIds: string[]): BudgetMemberAllocation[] {
  if (totalPaise < 0n) throw new RangeError('Budget total cannot be negative.');
  if (orderedUserIds.length === 0) throw new RangeError('At least one paying member is required.');
  if (new Set(orderedUserIds).size !== orderedUserIds.length) throw new RangeError('Paying member IDs must be unique.');

  const memberCount = BigInt(orderedUserIds.length);
  const baseShare = totalPaise / memberCount;
  const remainder = Number(totalPaise % memberCount);
  return orderedUserIds.map((userId, index) => ({
    userId,
    amountPaise: baseShare + (index < remainder ? 1n : 0n),
  }));
}

export function formatPaise(amountPaise: bigint): string {
  const negative = amountPaise < 0n;
  const absolute = negative ? -amountPaise : amountPaise;
  const rupees = absolute / 100n;
  const paise = (absolute % 100n).toString().padStart(2, '0');
  return `${negative ? '-' : ''}₹${new Intl.NumberFormat('en-IN').format(rupees)}.${paise}`;
}
