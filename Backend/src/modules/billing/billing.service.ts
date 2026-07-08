import { BadRequestException, HttpException, HttpStatus, Injectable, NotFoundException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { OrgTier } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { PLANS, PLAN_LIST, overageCents } from './plans';
import { RazorpayService } from './razorpay.service';

export type UsageCategory = 'API' | 'EXECUTION';

@Injectable()
export class BillingService {
  // Monthly included-call quota per tier. Defaults come from PLANS; env overrides let tests exercise
  // enforcement without making thousands of calls.
  private readonly quotas: Record<OrgTier, number>;

  constructor(
    private readonly prisma: PrismaService,
    private readonly razorpay: RazorpayService,
    config: ConfigService,
  ) {
    this.quotas = {
      FREE: Number(config.get<string>('BILLING_QUOTA_FREE', String(PLANS.FREE.includedCalls))),
      GROWTH: Number(config.get<string>('BILLING_QUOTA_GROWTH', String(PLANS.GROWTH.includedCalls))),
      ENTERPRISE: Number(config.get<string>('BILLING_QUOTA_ENTERPRISE', String(PLANS.ENTERPRISE.includedCalls))),
    };
  }

  private period(date = new Date()): string {
    return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}`;
  }

  async meter(organizationId: string, category: UsageCategory, n = 1) {
    const period = this.period();
    return this.prisma.usageCounter.upsert({
      where: { organizationId_period_category: { organizationId, period, category } },
      create: { organizationId, period, category, count: n },
      update: { count: { increment: n } },
    });
  }

  /** Per-key call metering (org totals still come from `meter`). Best-effort; never blocks. */
  async meterKey(keyId: string, n = 1) {
    const period = this.period();
    return this.prisma.apiKeyUsage.upsert({
      where: { keyId_period: { keyId, period } },
      create: { keyId, period, count: n },
      update: { count: { increment: n } },
    });
  }

  /** Dashboard stats via the developer's JWT session (works on any browser, org-scoped) plus a
   *  per-key breakdown so the UI can let the user pick a key. `developerId` must own `organizationId`. */
  async keysUsage(developerId: string, organizationId: string) {
    if (!organizationId) throw new BadRequestException('organizationId is required');
    const member = await this.prisma.membership.findUnique({
      where: { developerId_organizationId: { developerId, organizationId } },
    });
    if (!member) throw new NotFoundException('Not a member of this organization');

    const org = await this.prisma.organization.findUnique({ where: { id: organizationId } });
    const tier = org?.tier ?? 'FREE';
    const period = this.period();
    const keys = await this.prisma.apiKey.findMany({
      where: { organizationId, revokedAt: null },
      select: { id: true, name: true, prefix: true, lastUsedAt: true, usage: { where: { period }, select: { count: true } } },
      orderBy: { createdAt: 'desc' },
    });
    return {
      ...(await this.usage(organizationId, tier)),
      keys: keys.map((k) => ({
        keyId: k.id,
        name: k.name,
        prefix: k.prefix,
        lastUsedAt: k.lastUsedAt,
        apiCalls: k.usage[0]?.count ?? 0,
      })),
    };
  }

  /** Enforce the tier's policy, then meter. FREE hard-caps at its quota (429). Paid tiers allow
   *  overage (metered, billed next period) so calls are never blocked.
   *  ponytail: check-then-increment is not strictly atomic under heavy concurrency; a per-org Redis
   *  token bucket is the upgrade path if precise hard limits ever matter. */
  async enforceAndMeter(organizationId: string, tier: OrgTier, category: UsageCategory) {
    const plan = PLANS[tier];
    if (plan.overageUsdPerCall === null) {
      const quota = this.quotas[tier];
      const used = await this.currentCount(organizationId, 'API');
      if (used >= quota) {
        throw new HttpException(
          { statusCode: 429, message: `Monthly API quota exceeded for ${tier} tier. Upgrade to add overage-billed calls.`, quota, used },
          HttpStatus.TOO_MANY_REQUESTS,
        );
      }
    }
    await this.meter(organizationId, 'API');
    if (category === 'EXECUTION') await this.meter(organizationId, 'EXECUTION');
  }

  private async currentCount(organizationId: string, category: UsageCategory, period = this.period()): Promise<number> {
    const row = await this.prisma.usageCounter.findUnique({
      where: { organizationId_period_category: { organizationId, period, category } },
    });
    return row?.count ?? 0;
  }

  async usage(organizationId: string, tier: OrgTier) {
    const period = this.period();
    const [api, execution] = await Promise.all([
      this.currentCount(organizationId, 'API'),
      this.currentCount(organizationId, 'EXECUTION'),
    ]);
    const quota = this.quotas[tier];
    const overageCalls = Math.max(api - quota, 0);
    return {
      period,
      tier,
      apiCalls: api,
      executions: execution,
      quota,
      remaining: Math.max(quota - api, 0),
      overageCalls,
      overageUsdCents: overageCents(tier, overageCalls),
    };
  }

  history(organizationId: string, months = 12) {
    return this.prisma.usageCounter.findMany({
      where: { organizationId },
      orderBy: { period: 'desc' },
      take: Math.min(months, 60) * 2, // API + EXECUTION rows per period
    });
  }

  // --- Subscription / payments (Razorpay) -----------------------------------

  plans() {
    return PLAN_LIST.map((p) => ({
      tier: p.tier,
      name: p.name,
      includedCalls: p.includedCalls,
      priceUsd: p.baseUsdCents / 100,
      overageUsdPerCall: p.overageUsdPerCall,
    }));
  }

  async subscription(organizationId: string, tier: OrgTier) {
    const sub = await this.prisma.subscription.findUnique({ where: { organizationId } });
    return { subscription: sub, usage: await this.usage(organizationId, tier), razorpayConfigured: this.razorpay.configured };
  }

  /** Compute the amount for switching to `targetTier`: base fee + any un-billed overage from the
   *  current subscription's last period. Returns the pending Payment breakdown. */
  private async computeCharge(organizationId: string, targetTier: OrgTier) {
    const plan = PLANS[targetTier];
    const sub = await this.prisma.subscription.findUnique({ where: { organizationId } });

    let overageCalls = 0;
    let overageUsdCents = 0;
    let overagePeriod: string | null = null;
    if (sub) {
      // Bill overage from the most recent completed period on the current plan that isn't settled yet.
      const prev = this.period(sub.currentPeriodEnd);
      if (sub.lastBilledPeriod !== prev) {
        const apiCount = await this.currentCount(organizationId, 'API', prev);
        overageCalls = Math.max(apiCount - PLANS[sub.tier].includedCalls, 0);
        overageUsdCents = overageCents(sub.tier, overageCalls);
        overagePeriod = prev;
      }
    }
    return {
      tier: targetTier,
      baseUsdCents: plan.baseUsdCents,
      overageUsdCents,
      overageCalls,
      overagePeriod,
      amountUsdCents: plan.baseUsdCents + overageUsdCents,
      period: this.period(),
    };
  }

  /** Create a Razorpay order for a plan purchase. FREE requires no payment — activated directly. */
  async createSubscriptionOrder(organizationId: string, targetTier: OrgTier) {
    if (!PLANS[targetTier]) throw new BadRequestException('Unknown plan tier');
    if (targetTier === 'FREE') {
      await this.activateFree(organizationId);
      return { free: true, tier: 'FREE' as const };
    }
    const charge = await this.computeCharge(organizationId, targetTier);
    const order = await this.razorpay.createOrder(charge.amountUsdCents, `sub_${organizationId}_${charge.period}`, {
      organizationId,
      tier: targetTier,
    });
    await this.prisma.payment.create({
      data: {
        organizationId,
        tier: targetTier,
        amountUsdCents: charge.amountUsdCents,
        baseUsdCents: charge.baseUsdCents,
        overageUsdCents: charge.overageUsdCents,
        overageCalls: charge.overageCalls,
        overagePeriod: charge.overagePeriod,
        period: charge.period,
        razorpayOrderId: order.orderId,
        status: 'CREATED',
      },
    });
    return {
      orderId: order.orderId,
      razorpayKeyId: order.keyId,
      amountUsdCents: charge.amountUsdCents,
      currency: 'USD',
      breakdown: charge,
    };
  }

  /** Verify the Razorpay checkout signature, then activate the subscription + set the org tier. */
  async verifyAndActivate(organizationId: string, orderId: string, paymentId: string, signature: string) {
    if (!this.razorpay.verifySignature(orderId, paymentId, signature)) {
      throw new BadRequestException('Invalid payment signature');
    }
    const payment = await this.prisma.payment.findUnique({ where: { razorpayOrderId: orderId } });
    if (!payment || payment.organizationId !== organizationId) throw new NotFoundException('Order not found');

    const now = new Date();
    const periodEnd = new Date(now);
    periodEnd.setUTCMonth(periodEnd.getUTCMonth() + 1);

    await this.prisma.$transaction([
      this.prisma.payment.update({
        where: { id: payment.id },
        data: { status: 'PAID', razorpayPaymentId: paymentId },
      }),
      this.prisma.organization.update({ where: { id: organizationId }, data: { tier: payment.tier } }),
      this.prisma.subscription.upsert({
        where: { organizationId },
        create: {
          organizationId,
          tier: payment.tier,
          status: 'ACTIVE',
          currentPeriodStart: now,
          currentPeriodEnd: periodEnd,
          lastBilledPeriod: payment.overagePeriod,
          razorpayOrderId: orderId,
          razorpayPaymentId: paymentId,
        },
        update: {
          tier: payment.tier,
          status: 'ACTIVE',
          currentPeriodStart: now,
          currentPeriodEnd: periodEnd,
          lastBilledPeriod: payment.overagePeriod,
          razorpayOrderId: orderId,
          razorpayPaymentId: paymentId,
        },
      }),
    ]);
    return this.subscription(organizationId, payment.tier);
  }

  /** Downgrade to FREE — no payment. Any outstanding overage is forfeited (dev simplification). */
  private async activateFree(organizationId: string) {
    const now = new Date();
    const periodEnd = new Date(now);
    periodEnd.setUTCMonth(periodEnd.getUTCMonth() + 1);
    await this.prisma.$transaction([
      this.prisma.organization.update({ where: { id: organizationId }, data: { tier: 'FREE' } }),
      this.prisma.subscription.upsert({
        where: { organizationId },
        create: { organizationId, tier: 'FREE', status: 'ACTIVE', currentPeriodStart: now, currentPeriodEnd: periodEnd },
        update: { tier: 'FREE', status: 'ACTIVE', currentPeriodStart: now, currentPeriodEnd: periodEnd },
      }),
    ]);
  }
}
