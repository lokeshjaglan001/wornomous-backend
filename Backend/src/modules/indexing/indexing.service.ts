import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Prisma } from '@prisma/client';
import { decodeEventLog, type Abi, type Log } from 'viem';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';
import { WORNOMOUS_ABIS, WORNOMOUSContractName } from '../../common/contracts/abis.generated';

interface KnownContract {
  name: WORNOMOUSContractName;
  abi: Abi;
}

export interface EventFilter {
  contractName?: string;
  eventName?: string;
  address?: string;
  limit?: number;
}

@Injectable()
export class IndexingService {
  private readonly logger = new Logger(IndexingService.name);
  private readonly chainId: number;
  private byAddress?: Map<string, KnownContract>;

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    config: ConfigService,
  ) {
    this.chainId = Number(config.get<string>('CHAIN_ID', '31337'));
  }

  /** address(lowercased) -> {name, abi} for every configured WORNOMOUS contract. */
  private addressIndex(): Map<string, KnownContract> {
    if (this.byAddress) return this.byAddress;
    const map = new Map<string, KnownContract>();
    for (const name of Object.keys(WORNOMOUS_ABIS) as WORNOMOUSContractName[]) {
      if (!this.chain.hasAddress(name)) continue;
      map.set(this.chain.address(name).toLowerCase(), { name, abi: WORNOMOUS_ABIS[name] as Abi });
    }
    this.byAddress = map;
    return map;
  }

  /** Reset the cached address index (e.g. after addresses change in a test). */
  resetAddressIndex() {
    this.byAddress = undefined;
  }

  /** Decode + persist every WORNOMOUS event in [fromBlock, toBlock]. Idempotent. Returns rows written. */
  async syncRange(fromBlock: bigint, toBlock: bigint): Promise<number> {
    const index = this.addressIndex();
    if (index.size === 0) return 0;

    const logs = await this.chain.public.getLogs({
      address: [...index.keys()] as `0x${string}`[],
      fromBlock,
      toBlock,
    });

    const rows: Prisma.IndexedEventCreateManyInput[] = [];
    for (const log of logs) {
      const known = index.get(log.address.toLowerCase());
      if (!known) continue;
      const decoded = this.tryDecode(known.abi, log);
      if (!decoded) continue;
      rows.push({
        chainId: this.chainId,
        address: log.address.toLowerCase(),
        contractName: known.name,
        eventName: decoded.eventName,
        blockNumber: log.blockNumber ?? 0n,
        txHash: log.transactionHash ?? '',
        logIndex: log.logIndex ?? 0,
        args: jsonSafe(decoded.args),
      });
    }
    if (rows.length === 0) return 0;

    // skipDuplicates makes re-syncing an already-indexed range a no-op (unique chainId,txHash,logIndex).
    const res = await this.prisma.indexedEvent.createMany({ data: rows, skipDuplicates: true });
    return res.count;
  }

  private tryDecode(abi: Abi, log: Log) {
    try {
      return decodeEventLog({ abi, data: log.data, topics: log.topics }) as {
        eventName: string;
        args: unknown;
      };
    } catch {
      // Event not in this contract's curated ABI (or anonymous) — skip.
      return null;
    }
  }

  /** Advance from the stored cursor to chain head. Returns the range synced + rows written. */
  async syncOnce(): Promise<{ from: bigint; to: bigint; indexed: number }> {
    const latest = await this.chain.public.getBlockNumber();
    const cursor = await this.prisma.indexCursor.findUnique({ where: { chainId: this.chainId } });
    const from = cursor ? cursor.lastBlock + 1n : 0n;
    if (from > latest) return { from, to: latest, indexed: 0 };

    const indexed = await this.syncRange(from, latest);
    await this.prisma.indexCursor.upsert({
      where: { chainId: this.chainId },
      create: { chainId: this.chainId, lastBlock: latest },
      update: { lastBlock: latest },
    });
    return { from, to: latest, indexed };
  }

  async getEvents(filter: EventFilter) {
    const rows = await this.prisma.indexedEvent.findMany({
      where: {
        chainId: this.chainId,
        ...(filter.contractName ? { contractName: filter.contractName } : {}),
        ...(filter.eventName ? { eventName: filter.eventName } : {}),
        ...(filter.address ? { address: filter.address.toLowerCase() } : {}),
      },
      orderBy: [{ blockNumber: 'desc' }, { logIndex: 'desc' }],
      take: Math.min(filter.limit ?? 50, 500),
    });
    // blockNumber is BigInt — stringify so the HTTP layer can JSON-serialize it.
    return rows.map((r) => ({ ...r, blockNumber: r.blockNumber.toString() }));
  }

  async status() {
    const cursor = await this.prisma.indexCursor.findUnique({ where: { chainId: this.chainId } });
    const total = await this.prisma.indexedEvent.count({ where: { chainId: this.chainId } });
    return {
      chainId: this.chainId,
      lastBlock: cursor ? cursor.lastBlock.toString() : null,
      totalEvents: total,
    };
  }
}

/** Recursively stringify BigInt so decoded args can be stored in a Prisma Json column. */
function jsonSafe(value: unknown): any {
  if (typeof value === 'bigint') return value.toString();
  if (Array.isArray(value)) return value.map(jsonSafe);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, jsonSafe(v)]));
  }
  return value;
}
