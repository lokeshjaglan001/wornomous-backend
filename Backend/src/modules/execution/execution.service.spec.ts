import { BadRequestException, NotFoundException } from '@nestjs/common';
import { ExecutionService } from './execution.service';

const PID = '0x' + '01'.repeat(32);
const ROUTER = '0x' + '99'.repeat(20);
const OWNER = '0x' + '88'.repeat(20);
const TOKEN_IN = '0x' + '33'.repeat(20);
const TOKEN_OUT = '0x' + '44'.repeat(20);

function chainMock(over: { allowance?: bigint; simulateThrows?: boolean; receiptStatus?: string } = {}) {
  return {
    address: jest.fn(() => ROUTER),
    wallet: {
      account: { address: OWNER },
      chain: {},
      writeContract: jest.fn().mockResolvedValue('0xhash'),
    },
    public: {
      readContract: jest.fn().mockResolvedValue(over.allowance ?? 10n ** 30n),
      simulateContract: over.simulateThrows
        ? jest.fn().mockRejectedValue(new Error('DeadlineExceeded'))
        : jest.fn().mockResolvedValue({ request: { foo: 'bar' } }),
      waitForTransactionReceipt: jest.fn().mockResolvedValue({ status: over.receiptStatus ?? 'success' }),
    },
  } as any;
}

function prismaMock() {
  return {
    execution: {
      create: jest.fn().mockResolvedValue({ id: 'ex1' }),
      update: jest.fn((a: any) => Promise.resolve({ id: 'ex1', ...a.data })),
      findUnique: jest.fn(),
      findMany: jest.fn(),
    },
  } as any;
}

function routingMock(best: any) {
  return { quote: jest.fn().mockResolvedValue({ best }), recordOutcome: jest.fn() } as any;
}

function webhooksMock() {
  return { emit: jest.fn().mockResolvedValue({ queued: 0 }) } as any;
}

const intent = { tokenIn: TOKEN_IN as any, tokenOut: TOKEN_OUT as any, amountIn: '1000' };
const BEST = { protocolId: PID, adapter: ROUTER, estimatedOut: '2000', available: true };

describe('ExecutionService', () => {
  it('rejects when routing finds no viable route', async () => {
    const svc = new ExecutionService(prismaMock(), chainMock(), routingMock(null), webhooksMock());
    await expect(svc.submitSwap('org1', intent)).rejects.toBeInstanceOf(BadRequestException);
  });

  it('executes on-chain and marks CONFIRMED on success', async () => {
    const prisma = prismaMock();
    const chain = chainMock();
    const routing = routingMock(BEST);
    const svc = new ExecutionService(prisma, chain, routing, webhooksMock());

    const res = await svc.submitSwap('org1', intent);
    expect(res.status).toBe('CONFIRMED');
    expect(res.txHash).toBe('0xhash');
    expect(chain.wallet.writeContract).toHaveBeenCalledWith({ foo: 'bar' });
    expect(routing.recordOutcome).toHaveBeenCalledWith(PID, true);
  });

  it('approves the token when allowance is insufficient', async () => {
    const chain = chainMock({ allowance: 0n });
    const svc = new ExecutionService(prismaMock(), chain, routingMock(BEST), webhooksMock());
    await svc.submitSwap('org1', intent);
    // two writes: approve + executeSwap
    expect(chain.wallet.writeContract).toHaveBeenCalledTimes(2);
    expect(chain.wallet.writeContract.mock.calls[0][0]).toMatchObject({ functionName: 'approve' });
  });

  it('marks FAILED and records a bad outcome when simulation reverts', async () => {
    const routing = routingMock(BEST);
    const svc = new ExecutionService(prismaMock(), chainMock({ simulateThrows: true }), routing, webhooksMock());
    const res = await svc.submitSwap('org1', intent);
    expect(res.status).toBe('FAILED');
    expect(res.failureReason).toContain('DeadlineExceeded');
    expect(routing.recordOutcome).toHaveBeenCalledWith(PID, false);
  });

  it('marks FAILED when the receipt is reverted', async () => {
    const svc = new ExecutionService(prismaMock(), chainMock({ receiptStatus: 'reverted' }), routingMock(BEST), webhooksMock());
    const res = await svc.submitSwap('org1', intent);
    expect(res.status).toBe('FAILED');
  });

  it('fails cleanly when no signer is configured', async () => {
    const chain = chainMock();
    chain.wallet = undefined;
    const svc = new ExecutionService(prismaMock(), chain, routingMock(BEST), webhooksMock());
    const res = await svc.submitSwap('org1', intent);
    expect(res.status).toBe('FAILED');
    expect(res.failureReason).toContain('signer');
  });

  describe('getById', () => {
    it('returns the execution for the owning org', async () => {
      const prisma = prismaMock();
      prisma.execution.findUnique.mockResolvedValue({ id: 'ex1', organizationId: 'org1' });
      const svc = new ExecutionService(prisma, chainMock(), routingMock(BEST), webhooksMock());
      expect(await svc.getById('org1', 'ex1')).toMatchObject({ id: 'ex1' });
    });

    it('404s for another org', async () => {
      const prisma = prismaMock();
      prisma.execution.findUnique.mockResolvedValue({ id: 'ex1', organizationId: 'other' });
      const svc = new ExecutionService(prisma, chainMock(), routingMock(BEST), webhooksMock());
      await expect(svc.getById('org1', 'ex1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });

  it('lists executions capped at 200', async () => {
    const prisma = prismaMock();
    prisma.execution.findMany.mockResolvedValue([]);
    const svc = new ExecutionService(prisma, chainMock(), routingMock(BEST), webhooksMock());
    await svc.list('org1', 1000);
    expect(prisma.execution.findMany.mock.calls[0][0].take).toBe(200);
  });
});
