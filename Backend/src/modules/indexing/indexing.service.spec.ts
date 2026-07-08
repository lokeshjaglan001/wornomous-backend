import { decodeEventLog } from 'viem';
import { IndexingService } from './indexing.service';

// Mock only viem's decoder — the orchestration is what we unit-test here; real ABI decoding is
// validated against actual contract bytecode in the e2e (Anvil) suite.
jest.mock('viem', () => ({
  ...jest.requireActual('viem'),
  decodeEventLog: jest.fn(),
}));
const decodeMock = decodeEventLog as jest.Mock;

const ROUTER = '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707';

function mocks() {
  const prisma = {
    indexedEvent: { createMany: jest.fn(), findMany: jest.fn(), count: jest.fn() },
    indexCursor: { findUnique: jest.fn(), upsert: jest.fn() },
  } as any;
  const chain = {
    hasAddress: jest.fn((n: string) => n === 'RouterContract'),
    address: jest.fn(() => ROUTER),
    public: { getLogs: jest.fn(), getBlockNumber: jest.fn() },
  } as any;
  const config = { get: (k: string, d: string) => (k === 'CHAIN_ID' ? '31337' : d) } as any;
  return { prisma, chain, config };
}

function log(over: Partial<any> = {}) {
  return {
    address: ROUTER,
    data: '0x',
    topics: ['0xabc'],
    blockNumber: 10n,
    transactionHash: '0xtx',
    logIndex: 1,
    ...over,
  };
}

describe('IndexingService', () => {
  let m: ReturnType<typeof mocks>;
  let service: IndexingService;

  beforeEach(() => {
    decodeMock.mockReset();
    m = mocks();
    service = new IndexingService(m.prisma, m.chain, m.config);
  });

  describe('syncRange', () => {
    it('decodes known-address logs, stringifies BigInt args, and writes rows', async () => {
      m.chain.public.getLogs.mockResolvedValue([log({ logIndex: 1 }), log({ logIndex: 2 })]);
      decodeMock.mockReturnValue({ eventName: 'ExecutionCompleted', args: { amountOut: 42n } });
      m.prisma.indexedEvent.createMany.mockResolvedValue({ count: 2 });

      const n = await service.syncRange(0n, 20n);
      expect(n).toBe(2);
      const { data } = m.prisma.indexedEvent.createMany.mock.calls[0][0];
      expect(data).toHaveLength(2);
      expect(data[0]).toMatchObject({
        contractName: 'RouterContract',
        eventName: 'ExecutionCompleted',
        blockNumber: 10n,
        args: { amountOut: '42' }, // BigInt -> string
      });
    });

    it('skips logs at unknown addresses and logs that fail to decode', async () => {
      m.chain.public.getLogs.mockResolvedValue([
        log({ address: '0xdeadbeef00000000000000000000000000000000' }), // unknown addr
        log({ logIndex: 3 }), // known addr but decode throws
      ]);
      decodeMock.mockImplementation(() => {
        throw new Error('no matching event');
      });
      const n = await service.syncRange(0n, 20n);
      expect(n).toBe(0);
      expect(m.prisma.indexedEvent.createMany).not.toHaveBeenCalled();
    });

    it('returns 0 when no addresses are configured', async () => {
      m.chain.hasAddress.mockReturnValue(false);
      const n = await service.syncRange(0n, 20n);
      expect(n).toBe(0);
      expect(m.chain.public.getLogs).not.toHaveBeenCalled();
    });
  });

  describe('syncOnce', () => {
    it('starts from block 0 on a fresh cursor and advances it to head', async () => {
      m.prisma.indexCursor.findUnique.mockResolvedValue(null);
      m.chain.public.getBlockNumber.mockResolvedValue(5n);
      m.chain.public.getLogs.mockResolvedValue([]);
      m.prisma.indexedEvent.createMany.mockResolvedValue({ count: 0 });

      const res = await service.syncOnce();
      expect(res).toEqual({ from: 0n, to: 5n, indexed: 0 });
      expect(m.prisma.indexCursor.upsert).toHaveBeenCalledWith(
        expect.objectContaining({ update: { lastBlock: 5n } }),
      );
    });

    it('does nothing when the cursor is already at head', async () => {
      m.prisma.indexCursor.findUnique.mockResolvedValue({ chainId: 31337, lastBlock: 5n });
      m.chain.public.getBlockNumber.mockResolvedValue(5n);
      const res = await service.syncOnce();
      expect(res.indexed).toBe(0);
      expect(m.prisma.indexCursor.upsert).not.toHaveBeenCalled();
    });
  });

  describe('getEvents', () => {
    it('applies filters, caps the limit, and stringifies blockNumber', async () => {
      m.prisma.indexedEvent.findMany.mockResolvedValue([
        { id: 'e1', blockNumber: 10n, eventName: 'ExecutionCompleted' },
      ]);
      const res = await service.getEvents({ contractName: 'RouterContract', limit: 1000 });
      expect(res[0].blockNumber).toBe('10');
      const arg = m.prisma.indexedEvent.findMany.mock.calls[0][0];
      expect(arg.where).toMatchObject({ contractName: 'RouterContract', chainId: 31337 });
      expect(arg.take).toBe(500); // capped
    });
  });

  it('stringifies BigInt inside array args and re-reads the address index after reset', async () => {
    m.chain.public.getLogs.mockResolvedValue([log()]);
    decodeMock.mockReturnValue({ eventName: 'Trade', args: [1n, ['0xabc', 2n]] });
    m.prisma.indexedEvent.createMany.mockResolvedValue({ count: 1 });
    await service.syncRange(0n, 1n);
    expect(m.prisma.indexedEvent.createMany.mock.calls[0][0].data[0].args).toEqual([
      '1',
      ['0xabc', '2'],
    ]);
    service.resetAddressIndex();
    await service.syncRange(0n, 1n); // rebuilds the index
    expect(m.chain.hasAddress).toHaveBeenCalled();
  });

  it('filters by eventName and address together', async () => {
    m.prisma.indexedEvent.findMany.mockResolvedValue([]);
    await service.getEvents({ eventName: 'Trade', address: '0xABC' });
    const arg = m.prisma.indexedEvent.findMany.mock.calls[0][0];
    expect(arg.where).toMatchObject({ eventName: 'Trade', address: '0xabc' });
    expect(arg.take).toBe(50); // default
  });

  describe('status', () => {
    it('reports cursor and total', async () => {
      m.prisma.indexCursor.findUnique.mockResolvedValue({ lastBlock: 7n });
      m.prisma.indexedEvent.count.mockResolvedValue(3);
      expect(await service.status()).toEqual({ chainId: 31337, lastBlock: '7', totalEvents: 3 });
    });

    it('reports null lastBlock before any sync', async () => {
      m.prisma.indexCursor.findUnique.mockResolvedValue(null);
      m.prisma.indexedEvent.count.mockResolvedValue(0);
      expect(await service.status()).toEqual({ chainId: 31337, lastBlock: null, totalEvents: 0 });
    });
  });
});
