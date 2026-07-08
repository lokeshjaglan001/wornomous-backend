import { OrgTier } from '@prisma/client';

/**
 * Plan definitions. Base fee is prepaid (Razorpay); calls beyond `includedCalls` in a period are
 * overage, billed at `overageUsdPerCall` on the next purchase (postpaid). FREE has no overage — it
 * hard-caps at the quota (429). Amounts are USD; Razorpay orders are created in USD cents.
 */
export interface Plan {
  tier: OrgTier;
  name: string;
  includedCalls: number;
  baseUsdCents: number; // monthly prepaid fee
  overageUsdPerCall: number | null; // null = hard cap (no overage allowed)
}

export const PLANS: Record<OrgTier, Plan> = {
  FREE: { tier: 'FREE', name: 'Free', includedCalls: 1_000, baseUsdCents: 0, overageUsdPerCall: null },
  GROWTH: { tier: 'GROWTH', name: 'Standard', includedCalls: 500_000, baseUsdCents: 39_900, overageUsdPerCall: 0.004 },
  ENTERPRISE: { tier: 'ENTERPRISE', name: 'Enterprise', includedCalls: 1_000_000, baseUsdCents: 79_900, overageUsdPerCall: 0.003 },
};

export const PLAN_LIST = Object.values(PLANS);

/** Overage cost in USD cents for `overageCalls` beyond the included quota on a given tier. */
export function overageCents(tier: OrgTier, overageCalls: number): number {
  const rate = PLANS[tier].overageUsdPerCall;
  if (!rate || overageCalls <= 0) return 0;
  return Math.round(overageCalls * rate * 100);
}
