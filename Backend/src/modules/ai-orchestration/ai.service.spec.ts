import { BadRequestException, NotFoundException } from '@nestjs/common';
import { AiService } from './ai.service';
import { HeuristicIntentParser, IntentParser, ParsedIntent } from './intent-parser';

const ADDR_A = '0x' + '1'.repeat(40);
const ADDR_B = '0x' + '2'.repeat(40);

function prismaMock() {
  return {
    aiStrategy: {
      create: jest.fn((a: any) => Promise.resolve({ id: 's1', ...a.data })),
      update: jest.fn((a: any) => Promise.resolve({ id: 's1', ...a.data })),
      findFirst: jest.fn(),
      findMany: jest.fn().mockResolvedValue([]),
    },
  };
}

const riskMock = (breach = false) => ({
  assessConcentration: jest.fn().mockResolvedValue({ breach, maxWeightBps: breach ? 9000 : 5000 }),
});
const execMock = () => ({ submitSwap: jest.fn().mockResolvedValue({ id: 'e1', status: 'CONFIRMED' }) });

const parserOf = (intent: Partial<ParsedIntent>): IntentParser => ({
  parse: jest.fn().mockResolvedValue({
    action: 'invest',
    amount: '1000',
    riskTolerance: 'moderate',
    timeHorizon: 'short',
    allocations: [{ asset: 'ETH', weightBps: 10000 }],
    rationale: 'x',
    ...intent,
  }),
});

describe('AiService', () => {
  it('approves a within-limits strategy', async () => {
    const prisma = prismaMock();
    const svc = new AiService(prisma as any, parserOf({}), riskMock(false) as any, execMock() as any);
    const s = await svc.createStrategy('org1', 'invest 1000 in eth');
    expect(s.status).toBe('APPROVED');
    expect(s.reason).toBeNull();
  });

  it('rejects a concentration-breaching strategy with a reason', async () => {
    const prisma = prismaMock();
    const svc = new AiService(prisma as any, parserOf({}), riskMock(true) as any, execMock() as any);
    const s = await svc.createStrategy('org1', 'all in on one token');
    expect(s.status).toBe('REJECTED');
    expect(s.reason).toMatch(/exceeds risk profile/);
  });

  it('guardrails: rejects allocations that do not sum to ~100%', async () => {
    const svc = new AiService(
      prismaMock() as any,
      parserOf({ allocations: [{ asset: 'ETH', weightBps: 4000 }] }),
      riskMock() as any,
      execMock() as any,
    );
    await expect(svc.createStrategy('org1', 'x')).rejects.toBeInstanceOf(BadRequestException);
  });

  it('guardrails: rejects a non-positive amount', async () => {
    const svc = new AiService(prismaMock() as any, parserOf({ amount: '0' }), riskMock() as any, execMock() as any);
    await expect(svc.createStrategy('org1', 'x')).rejects.toBeInstanceOf(BadRequestException);
  });

  it('executes an APPROVED swap strategy via Execution and marks EXECUTED', async () => {
    const prisma = prismaMock();
    const exec = execMock();
    prisma.aiStrategy.findFirst.mockResolvedValue({
      id: 's1',
      organizationId: 'org1',
      status: 'APPROVED',
      action: 'swap',
      allocations: { swap: { tokenIn: ADDR_A, tokenOut: ADDR_B, amountIn: '1000' } },
    });
    const svc = new AiService(prisma as any, parserOf({}), riskMock() as any, exec as any);
    const out = await svc.execute('org1', 's1');
    expect(exec.submitSwap).toHaveBeenCalledWith('org1', {
      tokenIn: ADDR_A,
      tokenOut: ADDR_B,
      amountIn: '1000',
    });
    expect(out.strategy.status).toBe('EXECUTED');
  });

  it('refuses to execute a non-APPROVED strategy', async () => {
    const prisma = prismaMock();
    prisma.aiStrategy.findFirst.mockResolvedValue({ id: 's1', status: 'REJECTED', action: 'swap', allocations: {} });
    const svc = new AiService(prisma as any, parserOf({}), riskMock() as any, execMock() as any);
    await expect(svc.execute('org1', 's1')).rejects.toBeInstanceOf(BadRequestException);
  });

  it('refuses to execute an approved invest (no concrete swap)', async () => {
    const prisma = prismaMock();
    prisma.aiStrategy.findFirst.mockResolvedValue({ id: 's1', status: 'APPROVED', action: 'invest', allocations: {} });
    const svc = new AiService(prisma as any, parserOf({}), riskMock() as any, execMock() as any);
    await expect(svc.execute('org1', 's1')).rejects.toBeInstanceOf(BadRequestException);
  });

  it('getById throws when missing', async () => {
    const prisma = prismaMock();
    prisma.aiStrategy.findFirst.mockResolvedValue(null);
    const svc = new AiService(prisma as any, parserOf({}), riskMock() as any, execMock() as any);
    await expect(svc.getById('org1', 'nope')).rejects.toBeInstanceOf(NotFoundException);
  });
});

describe('HeuristicIntentParser', () => {
  const p = new HeuristicIntentParser();

  it('extracts a concrete swap from two addresses', async () => {
    const r = await p.parse(`Swap 500 from ${ADDR_A} to ${ADDR_B} aggressively`);
    expect(r.action).toBe('swap');
    expect(r.riskTolerance).toBe('high');
    expect(r.swap).toEqual({ tokenIn: ADDR_A, tokenOut: ADDR_B, amountIn: '500' });
  });

  it('parses percentage allocations and defaults horizon/risk', async () => {
    const r = await p.parse('Invest 60% ETH and 40% USDC, conservative, hold long term');
    expect(r.action).toBe('invest');
    expect(r.riskTolerance).toBe('low');
    expect(r.timeHorizon).toBe('long');
    expect(r.allocations).toEqual([
      { asset: 'ETH', weightBps: 6000 },
      { asset: 'USDC', weightBps: 4000 },
    ]);
    expect(r.swap).toBeUndefined();
  });

  it('falls back to a single 100% bucket', async () => {
    const r = await p.parse('put 1000 into WBTC');
    expect(r.allocations).toEqual([{ asset: 'WBTC', weightBps: 10000 }]);
  });
});
