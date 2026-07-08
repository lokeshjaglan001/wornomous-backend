import { RoutingService } from './routing.service';

const PID_A = '0x' + 'aa'.repeat(32);
const PID_B = '0x' + 'bb'.repeat(32);
const ADAPTER_A = '0x' + '11'.repeat(20);
const ADAPTER_B = '0x' + '22'.repeat(20);
const TOKEN_IN = '0x' + '33'.repeat(20);
const TOKEN_OUT = '0x' + '44'.repeat(20);

function chainMock(opts: {
  hasRegistry?: boolean;
  pids?: string[];
  adapterOf?: Record<string, string>;
  riskOf?: Record<string, bigint>;
  quoteOf?: Record<string, bigint | 'revert'>;
}) {
  const registry = {
    read: {
      listActiveAdapters: jest.fn().mockResolvedValue(opts.pids ?? []),
      getAdapter: jest.fn(([pid]: [string]) => Promise.resolve(opts.adapterOf?.[pid])),
    },
  };
  return {
    hasAddress: jest.fn((n: string) => (n === 'Registry' ? opts.hasRegistry ?? true : false)),
    read: jest.fn((name: string, addr?: string) => {
      if (name === 'Registry') return registry;
      // IProtocolAdapter bound to a specific adapter address
      return {
        read: {
          getRiskScore: jest.fn().mockResolvedValue(opts.riskOf?.[addr!] ?? 0n),
          getQuote: jest.fn(() => {
            const q = opts.quoteOf?.[addr!];
            if (q === 'revert') return Promise.reject(new Error('no liquidity'));
            return Promise.resolve(q ?? 0n);
          }),
        },
      };
    }),
  } as any;
}

function prismaMock(stats: any[] = []) {
  return {
    protocolStats: {
      findMany: jest.fn().mockResolvedValue(stats),
      upsert: jest.fn().mockResolvedValue({}),
    },
  } as any;
}

const config = { get: (k: string, d: string) => (k === 'CHAIN_ID' ? '31337' : d) } as any;

describe('RoutingService', () => {
  describe('candidates', () => {
    it('returns [] when no Registry is configured', async () => {
      const svc = new RoutingService(prismaMock(), chainMock({ hasRegistry: false }), config);
      expect(await svc.candidates()).toEqual([]);
    });

    it('reads active adapters with risk scores', async () => {
      const chain = chainMock({
        pids: [PID_A],
        adapterOf: { [PID_A]: ADAPTER_A },
        riskOf: { [ADAPTER_A]: 5n },
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      const c = await svc.candidates();
      expect(c).toEqual([{ protocolId: PID_A, adapter: ADAPTER_A, riskScore: 5n }]);
    });

    it('filters to a single protocolId', async () => {
      const chain = chainMock({
        pids: [PID_A, PID_B],
        adapterOf: { [PID_A]: ADAPTER_A, [PID_B]: ADAPTER_B },
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      const c = await svc.candidates(PID_B);
      expect(c.map((x) => x.protocolId)).toEqual([PID_B]);
    });
  });

  describe('quote', () => {
    const base = { tokenIn: TOKEN_IN as any, tokenOut: TOKEN_OUT as any, amountIn: '1000' };

    it('ranks higher output first and picks it as best', async () => {
      const chain = chainMock({
        pids: [PID_A, PID_B],
        adapterOf: { [PID_A]: ADAPTER_A, [PID_B]: ADAPTER_B },
        riskOf: { [ADAPTER_A]: 0n, [ADAPTER_B]: 0n },
        quoteOf: { [ADAPTER_A]: 900n, [ADAPTER_B]: 1200n },
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      const { best, routes } = await svc.quote(base);
      expect(best?.protocolId).toBe(PID_B);
      expect(routes[0].estimatedOut).toBe('1200');
      expect(routes[1].estimatedOut).toBe('900');
    });

    it('marks a reverting adapter unavailable and never picks it as best', async () => {
      const chain = chainMock({
        pids: [PID_A, PID_B],
        adapterOf: { [PID_A]: ADAPTER_A, [PID_B]: ADAPTER_B },
        quoteOf: { [ADAPTER_A]: 'revert', [ADAPTER_B]: 500n },
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      const { best, routes } = await svc.quote(base);
      expect(best?.protocolId).toBe(PID_B);
      const a = routes.find((r) => r.protocolId === PID_A)!;
      expect(a.available).toBe(false);
      expect(a.score).toBe(0);
    });

    it('returns best=null when every adapter reverts', async () => {
      const chain = chainMock({
        pids: [PID_A],
        adapterOf: { [PID_A]: ADAPTER_A },
        quoteOf: { [ADAPTER_A]: 'revert' },
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      expect((await svc.quote(base)).best).toBeNull();
    });

    it('applies historical reliability to the score', async () => {
      const chain = chainMock({
        pids: [PID_A],
        adapterOf: { [PID_A]: ADAPTER_A },
        quoteOf: { [ADAPTER_A]: 1000n },
      });
      // 9 successes, 1 failure -> (9+1)/(10+2) = 0.833
      const prisma = prismaMock([{ protocolId: PID_A, successCount: 9, failureCount: 1 }]);
      const svc = new RoutingService(prisma, chain, config);
      const { routes } = await svc.quote(base);
      expect(routes[0].reliability).toBeCloseTo(0.833, 2);
    });
  });

  describe('scoreRoute', () => {
    it('rewards higher output and penalises higher risk', () => {
      const svc = new RoutingService(prismaMock(), chainMock({}), config);
      expect(svc.scoreRoute(2000n, 0n, 1)).toBeGreaterThan(svc.scoreRoute(1000n, 0n, 1));
      expect(svc.scoreRoute(1000n, 50n, 1)).toBeLessThan(svc.scoreRoute(1000n, 0n, 1));
    });
  });

  describe('getProtocols', () => {
    it('sorts protocols by reliability*riskFactor', async () => {
      const chain = chainMock({
        pids: [PID_A, PID_B],
        adapterOf: { [PID_A]: ADAPTER_A, [PID_B]: ADAPTER_B },
        riskOf: { [ADAPTER_A]: 100n, [ADAPTER_B]: 0n }, // B lower risk
      });
      const svc = new RoutingService(prismaMock(), chain, config);
      const list = await svc.getProtocols();
      expect(list[0].protocolId).toBe(PID_B);
    });
  });

  describe('recordOutcome', () => {
    it('increments success', async () => {
      const prisma = prismaMock();
      const svc = new RoutingService(prisma, chainMock({}), config);
      await svc.recordOutcome(PID_A, true);
      expect(prisma.protocolStats.upsert).toHaveBeenCalledWith(
        expect.objectContaining({ update: { successCount: { increment: 1 } } }),
      );
    });

    it('increments failure', async () => {
      const prisma = prismaMock();
      const svc = new RoutingService(prisma, chainMock({}), config);
      await svc.recordOutcome(PID_A, false);
      expect(prisma.protocolStats.upsert).toHaveBeenCalledWith(
        expect.objectContaining({ update: { failureCount: { increment: 1 } } }),
      );
    });
  });
});
