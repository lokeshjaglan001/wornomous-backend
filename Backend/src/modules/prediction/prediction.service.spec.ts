import { BadRequestException, NotFoundException } from '@nestjs/common';
import { PredictionService } from './prediction.service';

const MARKET = '0x' + '11'.repeat(32);
const TOKEN = '0x' + '33'.repeat(20);
const PM = '0x' + '99'.repeat(20);
const LMSR = '0x' + '77'.repeat(20);
const PROVIDER = '0x' + '44'.repeat(20);

function chainMock() {
  return {
    address: jest.fn((n: string) => (n === 'LMSRPricingModule' ? LMSR : PM)),
    write: jest.fn().mockResolvedValue('0xhash'),
    approveMax: jest.fn().mockResolvedValue(undefined),
    wallet: {
      account: { address: '0xowner' },
      chain: {},
      writeContract: jest.fn().mockResolvedValue('0xpush'),
    },
    public: { waitForTransactionReceipt: jest.fn().mockResolvedValue({ status: 'success' }) },
    read: jest.fn(() => ({
      read: {
        getMarketStatus: jest.fn().mockResolvedValue(3), // RESOLVED
        getQuantities: jest.fn().mockResolvedValue([1n, 2n]),
        getPrice: jest.fn().mockResolvedValue(5n * 10n ** 17n),
        getClaimable: jest.fn().mockResolvedValue(42n),
      },
    })),
  } as any;
}

function prismaMock(marketRow: any = null) {
  return {
    predictionMarket: {
      create: jest.fn((a: any) => Promise.resolve({ ...a.data })),
      update: jest.fn((a: any) => Promise.resolve({ marketId: MARKET, ...a.data })),
      findUnique: jest.fn().mockResolvedValue(marketRow),
      findMany: jest.fn().mockResolvedValue([]),
    },
    marketTrade: { create: jest.fn().mockResolvedValue({}) },
  } as any;
}

const baseCreate = {
  numOutcomes: 2,
  liquidityParam: '1000000000000000000',
  tradingDeadlineSec: 3600,
  resolutionTimeoutSec: 7200,
  collateralToken: TOKEN as `0x${string}`,
};

describe('PredictionService', () => {
  describe('createMarket', () => {
    it('rejects fewer than 2 outcomes', async () => {
      const svc = new PredictionService(prismaMock(), chainMock());
      await expect(
        svc.createMarket('org1', { ...baseCreate, numOutcomes: 1 }),
      ).rejects.toBeInstanceOf(BadRequestException);
    });

    it('approves, writes createMarket, and persists', async () => {
      const prisma = prismaMock();
      const chain = chainMock();
      const svc = new PredictionService(prisma, chain);
      const res = await svc.createMarket('org1', { ...baseCreate, oracleProvider: PROVIDER as any });
      expect(chain.approveMax).toHaveBeenCalledWith(TOKEN, PM);
      expect(chain.write).toHaveBeenCalledWith('OracleAdapterContract', 'setOracleSource', expect.any(Array));
      expect(chain.write).toHaveBeenCalledWith('PredictionMarketContract', 'createMarket', expect.any(Array));
      expect(res.status).toBe('OPEN');
      expect(res.txHash).toBe('0xhash');
    });

    it('skips setOracleSource when no provider is given', async () => {
      const chain = chainMock();
      const svc = new PredictionService(prismaMock(), chain);
      await svc.createMarket('org1', baseCreate);
      expect(chain.write).not.toHaveBeenCalledWith('OracleAdapterContract', 'setOracleSource', expect.any(Array));
    });
  });

  describe('buy', () => {
    it('approves, buys, and records the trade', async () => {
      const prisma = prismaMock({ marketId: MARKET, organizationId: 'org1', collateralToken: TOKEN });
      const chain = chainMock();
      const svc = new PredictionService(prisma, chain);
      const res = await svc.buy('org1', MARKET, 0, '1000');
      expect(chain.write).toHaveBeenCalledWith('PredictionMarketContract', 'buy', [MARKET, 0, 1000n]);
      expect(prisma.marketTrade.create).toHaveBeenCalled();
      expect(res.txHash).toBe('0xhash');
    });

    it('404s an unknown market', async () => {
      const svc = new PredictionService(prismaMock(null), chainMock());
      await expect(svc.buy('org1', MARKET, 0, '1')).rejects.toBeInstanceOf(NotFoundException);
    });

    it('404s a market owned by another org', async () => {
      const svc = new PredictionService(
        prismaMock({ marketId: MARKET, organizationId: 'other', collateralToken: TOKEN }),
        chainMock(),
      );
      await expect(svc.buy('org1', MARKET, 0, '1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });

  describe('resolve', () => {
    it('rejects a market without an oracle provider', async () => {
      const prisma = prismaMock({ marketId: MARKET, organizationId: 'org1', oracleProvider: null });
      const svc = new PredictionService(prisma, chainMock());
      await expect(svc.resolve('org1', MARKET, 0)).rejects.toBeInstanceOf(BadRequestException);
    });

    it('requests resolution, pushes the outcome, and updates status', async () => {
      const prisma = prismaMock({ marketId: MARKET, organizationId: 'org1', oracleProvider: PROVIDER });
      const chain = chainMock();
      const svc = new PredictionService(prisma, chain);
      const res = await svc.resolve('org1', MARKET, 1);
      expect(chain.write).toHaveBeenCalledWith('PredictionMarketContract', 'requestResolution', [MARKET, '0x']);
      expect(chain.wallet.writeContract).toHaveBeenCalled();
      expect(res.status).toBe('RESOLVED');
      expect(res.winningOutcome).toBe(1);
    });
  });

  it('claims via settlement', async () => {
    const chain = chainMock();
    const svc = new PredictionService(prismaMock(), chain);
    const res = await svc.claim(MARKET);
    expect(chain.write).toHaveBeenCalledWith('SettlementContract', 'claim', [MARKET]);
    expect(res.txHash).toBe('0xhash');
  });

  it('reads on-chain market state', async () => {
    const prisma = prismaMock({ marketId: MARKET, organizationId: 'org1', numOutcomes: 2 });
    const svc = new PredictionService(prisma, chainMock());
    const res = await svc.getMarket('org1', MARKET);
    expect(res.onchain!.status).toBe('RESOLVED');
    expect(res.onchain!.quantities).toEqual(['1', '2']);
    expect(res.onchain!.prices).toHaveLength(2);
  });

  it('falls back to OPEN for an unknown on-chain status code', async () => {
    const prisma = prismaMock({ marketId: MARKET, organizationId: 'org1', numOutcomes: 1 });
    const chain = chainMock();
    chain.read = jest.fn(() => ({
      read: {
        getMarketStatus: jest.fn().mockResolvedValue(9),
        getQuantities: jest.fn().mockResolvedValue([]),
        getPrice: jest.fn().mockResolvedValue(0n),
      },
    }));
    const svc = new PredictionService(prisma, chain);
    const res = await svc.getMarket('org1', MARKET);
    expect(res.onchain!.status).toBe('OPEN');
  });

  it('reads claimable', async () => {
    const svc = new PredictionService(prismaMock(), chainMock());
    expect(await svc.claimable('0xuser', MARKET)).toEqual({ marketId: MARKET, user: '0xuser', claimable: '42' });
  });

  it('lists capped at 200', async () => {
    const prisma = prismaMock();
    const svc = new PredictionService(prisma, chainMock());
    await svc.list('org1', 1000);
    expect(prisma.predictionMarket.findMany.mock.calls[0][0].take).toBe(200);
    await svc.list('org1'); // default limit branch
    expect(prisma.predictionMarket.findMany.mock.calls[1][0].take).toBe(50);
  });
});
