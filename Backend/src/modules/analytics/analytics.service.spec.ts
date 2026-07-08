import { AnalyticsService } from './analytics.service';

const A = '0x' + 'aa'.repeat(20);
const B = '0x' + 'bb'.repeat(20);
const VAULT = '0x' + 'cc'.repeat(20);
const WAD = 10n ** 18n;

function chainMock(prices: Record<string, bigint>, vaultTotal = 0n) {
  return {
    read: jest.fn((name: string, _addr?: string) => {
      if (name === 'ChainlinkPriceFeed') {
        return { read: { getPrice: jest.fn(([a]: [string]) => Promise.resolve(prices[a] ?? 0n)) } };
      }
      return { read: { totalAssets: jest.fn().mockResolvedValue(vaultTotal) } };
    }),
  } as any;
}

function prismaMock() {
  return {
    portfolioSnapshot: { findMany: jest.fn().mockResolvedValue([]) },
    execution: { findMany: jest.fn().mockResolvedValue([]) },
    trackedAsset: { findMany: jest.fn().mockResolvedValue([]) },
  } as any;
}

function portfolioMock(holdings: any[] = []) {
  return { getHoldings: jest.fn().mockResolvedValue(holdings) } as any;
}

const config = { get: (k: string, d: string) => (k === 'CHAIN_ID' ? '31337' : d) } as any;

describe('AnalyticsService', () => {
  describe('valueHoldings', () => {
    it('values amounts at their prices and sums', async () => {
      const svc = new AnalyticsService(prismaMock(), chainMock({ [A]: 2n * WAD, [B]: 3n * WAD }), portfolioMock(), config);
      const r = await svc.valueHoldings([
        { asset: A, amount: '2' },
        { asset: B, amount: '5' },
      ]);
      // 2*2 + 5*3 = 19
      expect(r.total).toBe('19');
      expect(r.breakdown).toHaveLength(2);
    });
  });

  describe('portfolioValue', () => {
    it('values only TOKEN holdings', async () => {
      const portfolio = portfolioMock([
        { address: A, kind: 'TOKEN', balance: '2' },
        { address: VAULT, kind: 'VAULT', balance: '10', assets: '10' },
      ]);
      const svc = new AnalyticsService(prismaMock(), chainMock({ [A]: 5n * WAD }), portfolio, config);
      const r = await svc.portfolioValue('org1', '0xwallet');
      expect(r.total).toBe('10'); // 2 * 5, vault skipped
      expect(r.breakdown).toHaveLength(1);
    });
  });

  describe('pnl', () => {
    it('returns zeros with no snapshots', async () => {
      const svc = new AnalyticsService(prismaMock(), chainMock({}), portfolioMock(), config);
      expect(await svc.pnl('org1', '0xw')).toMatchObject({ pnl: '0', pnlPct: 0 });
    });

    it('computes PnL between earliest and latest snapshot at current prices', async () => {
      const prisma = prismaMock();
      prisma.portfolioSnapshot.findMany.mockResolvedValue([
        { holdings: [{ address: A, kind: 'TOKEN', balance: '2' }] }, // baseline: 2*10 = 20
        { holdings: [{ address: A, kind: 'TOKEN', balance: '5' }] }, // current: 5*10 = 50
      ]);
      const svc = new AnalyticsService(prisma, chainMock({ [A]: 10n * WAD }), portfolioMock(), config);
      const r = await svc.pnl('org1', '0xw');
      expect(r).toMatchObject({ baselineValue: '20', currentValue: '50', pnl: '30', pnlPct: 150 });
    });

    it('handles a zero baseline (pnlPct 0) and skips VAULT entries in snapshots', async () => {
      const prisma = prismaMock();
      prisma.portfolioSnapshot.findMany.mockResolvedValue([
        { holdings: [{ address: VAULT, kind: 'VAULT', balance: '9' }] }, // baseline 0 (vault skipped)
        { holdings: [{ address: A, kind: 'TOKEN', balance: '5' }] }, // current 50
      ]);
      const svc = new AnalyticsService(prisma, chainMock({ [A]: 10n * WAD }), portfolioMock(), config);
      const r = await svc.pnl('org1', '0xw');
      expect(r).toMatchObject({ baselineValue: '0', currentValue: '50', pnl: '50', pnlPct: 0 });
    });
  });

  describe('volume', () => {
    it('aggregates execution counts and confirmed amount', async () => {
      const prisma = prismaMock();
      prisma.execution.findMany.mockResolvedValue([
        { status: 'CONFIRMED', amountIn: '100' },
        { status: 'CONFIRMED', amountIn: '250' },
        { status: 'FAILED', amountIn: '999' },
        { status: 'PENDING', amountIn: '1' },
      ]);
      const svc = new AnalyticsService(prisma, chainMock({}), portfolioMock(), config);
      const r = await svc.volume('org1');
      expect(r).toEqual({
        totalExecutions: 4,
        confirmed: 2,
        failed: 1,
        pending: 1,
        totalAmountInConfirmed: '350',
      });
    });
  });

  describe('tvl', () => {
    it('sums totalAssets across tracked vaults', async () => {
      const prisma = prismaMock();
      prisma.trackedAsset.findMany.mockResolvedValue([{ address: VAULT }]);
      const svc = new AnalyticsService(prisma, chainMock({}, 4200n), portfolioMock(), config);
      const r = await svc.tvl('org1');
      expect(r.totalAssets).toBe('4200');
      expect(r.vaults).toEqual([{ address: VAULT, totalAssets: '4200' }]);
    });
  });
});
