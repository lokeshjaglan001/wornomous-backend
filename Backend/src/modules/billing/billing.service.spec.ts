import { HttpException } from '@nestjs/common';
import { BillingService } from './billing.service';

function prismaMock(counts: Record<string, number> = {}) {
  return {
    usageCounter: {
      upsert: jest.fn().mockResolvedValue({}),
      findUnique: jest.fn(({ where }: any) =>
        Promise.resolve(counts[where.organizationId_period_category.category] !== undefined
          ? { count: counts[where.organizationId_period_category.category] }
          : null),
      ),
      findMany: jest.fn().mockResolvedValue([]),
    },
  } as any;
}

function config(overrides: Record<string, string> = {}) {
  return { get: (k: string, d: string) => overrides[k] ?? d } as any;
}

function razorpayMock() {
  return { configured: false, verifySignature: jest.fn(), createOrder: jest.fn() } as any;
}

describe('BillingService', () => {
  it('meters a call by upserting an incrementing counter', async () => {
    const prisma = prismaMock();
    const svc = new BillingService(prisma, razorpayMock(), config());
    await svc.meter('org1', 'API');
    expect(prisma.usageCounter.upsert).toHaveBeenCalledWith(
      expect.objectContaining({ update: { count: { increment: 1 } } }),
    );
  });

  describe('enforceAndMeter', () => {
    it('meters API only for a normal call under quota', async () => {
      const prisma = prismaMock({ API: 5 });
      const svc = new BillingService(prisma, razorpayMock(), config({ BILLING_QUOTA_FREE: '1000' }));
      await svc.enforceAndMeter('org1', 'FREE', 'API');
      expect(prisma.usageCounter.upsert).toHaveBeenCalledTimes(1);
    });

    it('meters both API and EXECUTION for an execution call', async () => {
      const prisma = prismaMock({ API: 0 });
      const svc = new BillingService(prisma, razorpayMock(), config());
      await svc.enforceAndMeter('org1', 'FREE', 'EXECUTION');
      expect(prisma.usageCounter.upsert).toHaveBeenCalledTimes(2);
    });

    it('throws 429 when the quota is reached', async () => {
      const prisma = prismaMock({ API: 3 });
      const svc = new BillingService(prisma, razorpayMock(), config({ BILLING_QUOTA_FREE: '3' }));
      await expect(svc.enforceAndMeter('org1', 'FREE', 'API')).rejects.toBeInstanceOf(HttpException);
      expect(prisma.usageCounter.upsert).not.toHaveBeenCalled();
    });
  });

  it('reports usage with remaining', async () => {
    const prisma = prismaMock({ API: 10, EXECUTION: 4 });
    const svc = new BillingService(prisma, razorpayMock(), config({ BILLING_QUOTA_FREE: '1000' }));
    const u = await svc.usage('org1', 'FREE');
    expect(u).toMatchObject({ apiCalls: 10, executions: 4, quota: 1000, remaining: 990, tier: 'FREE' });
    expect(u.period).toMatch(/^\d{4}-\d{2}$/);
  });

  it('reports zeros for a fresh org (no counters yet)', async () => {
    const prisma = prismaMock(); // findUnique returns null
    const svc = new BillingService(prisma, razorpayMock(), config());
    const u = await svc.usage('org1', 'ENTERPRISE');
    expect(u).toMatchObject({ apiCalls: 0, executions: 0 });
    // ENTERPRISE quota not exceeded at 0 usage
    await svc.enforceAndMeter('org1', 'ENTERPRISE', 'API');
    expect(prisma.usageCounter.upsert).toHaveBeenCalled();
  });

  it('caps history window', async () => {
    const prisma = prismaMock();
    const svc = new BillingService(prisma, razorpayMock(), config());
    await svc.history('org1', 1000);
    expect(prisma.usageCounter.findMany.mock.calls[0][0].take).toBe(120); // 60 months * 2
  });
});
