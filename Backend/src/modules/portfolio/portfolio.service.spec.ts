import { NotFoundException } from '@nestjs/common';
import { PortfolioService } from './portfolio.service';

const TOKEN = '0x' + '33'.repeat(20);
const VAULT = '0x' + '55'.repeat(20);
const WALLET = '0x' + '88'.repeat(20);

function prismaMock() {
  return {
    trackedAsset: {
      upsert: jest.fn((a: any) => Promise.resolve({ id: 'a1', ...a.create })),
      findMany: jest.fn(),
      findUnique: jest.fn(),
      delete: jest.fn(),
    },
    portfolioSnapshot: { create: jest.fn((a: any) => Promise.resolve({ id: 's1', ...a.data })), findMany: jest.fn() },
  } as any;
}

function chainMock(tokenBal = 500n, vaultShares = 10n, vaultAssets = 20n) {
  return {
    public: { readContract: jest.fn().mockResolvedValue(tokenBal) },
    read: jest.fn(() => ({
      read: {
        balanceOf: jest.fn().mockResolvedValue(vaultShares),
        convertToAssets: jest.fn().mockResolvedValue(vaultAssets),
      },
    })),
  } as any;
}

const config = { get: (k: string, d: string) => (k === 'CHAIN_ID' ? '31337' : d) } as any;

describe('PortfolioService', () => {
  it('tracks an asset (lowercased) via upsert', async () => {
    const prisma = prismaMock();
    const svc = new PortfolioService(prisma, chainMock(), config);
    await svc.addAsset('org1', { address: '0x' + 'AB'.repeat(20), symbol: 'ABC' });
    expect(prisma.trackedAsset.upsert.mock.calls[0][0].create.address).toBe('0x' + 'ab'.repeat(20));
  });

  describe('removeAsset', () => {
    it('removes an owned asset', async () => {
      const prisma = prismaMock();
      prisma.trackedAsset.findUnique.mockResolvedValue({ id: 'a1', organizationId: 'org1' });
      const svc = new PortfolioService(prisma, chainMock(), config);
      expect(await svc.removeAsset('org1', 'a1')).toEqual({ id: 'a1', removed: true });
    });

    it('404s for another org', async () => {
      const prisma = prismaMock();
      prisma.trackedAsset.findUnique.mockResolvedValue({ id: 'a1', organizationId: 'other' });
      const svc = new PortfolioService(prisma, chainMock(), config);
      await expect(svc.removeAsset('org1', 'a1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });

  describe('getHoldings', () => {
    it('reads ERC20 balance for TOKEN assets', async () => {
      const prisma = prismaMock();
      prisma.trackedAsset.findMany.mockResolvedValue([
        { address: TOKEN, kind: 'TOKEN', symbol: 'TIN' },
      ]);
      const svc = new PortfolioService(prisma, chainMock(777n), config);
      const h = await svc.getHoldings('org1', WALLET);
      expect(h).toEqual([{ address: TOKEN, kind: 'TOKEN', symbol: 'TIN', balance: '777' }]);
    });

    it('reads shares + underlying assets for VAULT assets', async () => {
      const prisma = prismaMock();
      prisma.trackedAsset.findMany.mockResolvedValue([
        { address: VAULT, kind: 'VAULT', symbol: 'vTIN' },
      ]);
      const svc = new PortfolioService(prisma, chainMock(0n, 10n, 25n), config);
      const h = await svc.getHoldings('org1', WALLET);
      expect(h[0]).toEqual({ address: VAULT, kind: 'VAULT', symbol: 'vTIN', balance: '10', assets: '25' });
    });
  });

  it('snapshots current holdings', async () => {
    const prisma = prismaMock();
    prisma.trackedAsset.findMany.mockResolvedValue([{ address: TOKEN, kind: 'TOKEN', symbol: 'TIN' }]);
    const svc = new PortfolioService(prisma, chainMock(100n), config);
    const snap = await svc.snapshot('org1', '0x' + '88'.repeat(20).toUpperCase());
    expect(snap.wallet).toBe('0x' + '88'.repeat(20));
    expect(prisma.portfolioSnapshot.create).toHaveBeenCalled();
  });

  it('caps history at 200', async () => {
    const prisma = prismaMock();
    prisma.portfolioSnapshot.findMany.mockResolvedValue([]);
    const svc = new PortfolioService(prisma, chainMock(), config);
    await svc.history('org1', WALLET, 1000);
    expect(prisma.portfolioSnapshot.findMany.mock.calls[0][0].take).toBe(200);
  });
});
