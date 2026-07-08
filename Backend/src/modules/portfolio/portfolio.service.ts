import { Injectable, Logger, NotFoundException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { type Abi } from 'viem';
import { AssetKind, Prisma } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';

const ERC20_ABI = [
  { type: 'function', name: 'balanceOf', stateMutability: 'view', inputs: [{ name: 'a', type: 'address' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'symbol', stateMutability: 'view', inputs: [], outputs: [{ type: 'string' }] },
] as const satisfies Abi;

export interface AddAssetInput {
  address: string;
  kind?: AssetKind;
  symbol?: string;
}

export interface Holding {
  address: string;
  kind: AssetKind;
  symbol: string | null;
  balance: string; // token balance, or vault share balance
  assets?: string; // vault: underlying assets equivalent of the shares
}

@Injectable()
export class PortfolioService {
  private readonly logger = new Logger(PortfolioService.name);
  private readonly chainId: number;

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    config: ConfigService,
  ) {
    this.chainId = Number(config.get<string>('CHAIN_ID', '31337'));
  }

  async addAsset(organizationId: string, input: AddAssetInput) {
    const address = input.address.toLowerCase();
    return this.prisma.trackedAsset.upsert({
      where: { organizationId_chainId_address: { organizationId, chainId: this.chainId, address } },
      create: {
        organizationId,
        chainId: this.chainId,
        address,
        kind: input.kind ?? 'TOKEN',
        symbol: input.symbol,
      },
      update: { kind: input.kind ?? 'TOKEN', symbol: input.symbol },
    });
  }

  listAssets(organizationId: string) {
    return this.prisma.trackedAsset.findMany({
      where: { organizationId, chainId: this.chainId },
      orderBy: { createdAt: 'asc' },
    });
  }

  async removeAsset(organizationId: string, id: string) {
    const asset = await this.prisma.trackedAsset.findUnique({ where: { id } });
    if (!asset || asset.organizationId !== organizationId) throw new NotFoundException('Asset not tracked');
    await this.prisma.trackedAsset.delete({ where: { id } });
    return { id, removed: true };
  }

  /** Current holdings of a wallet across every tracked asset (live on-chain reads). */
  async getHoldings(organizationId: string, wallet: string): Promise<Holding[]> {
    const assets = await this.listAssets(organizationId);
    const w = wallet as `0x${string}`;
    const out: Holding[] = [];
    for (const a of assets) {
      const addr = a.address as `0x${string}`;
      if (a.kind === 'VAULT') {
        const vault = this.chain.read('VaultContract', addr);
        const shares = (await vault.read.balanceOf([w])) as bigint;
        const underlying = (await vault.read.convertToAssets([shares])) as bigint;
        out.push({ address: a.address, kind: a.kind, symbol: a.symbol, balance: shares.toString(), assets: underlying.toString() });
      } else {
        const balance = (await this.chain.public.readContract({
          address: addr,
          abi: ERC20_ABI,
          functionName: 'balanceOf',
          args: [w],
        })) as bigint;
        out.push({ address: a.address, kind: a.kind, symbol: a.symbol, balance: balance.toString() });
      }
    }
    return out;
  }

  async snapshot(organizationId: string, wallet: string) {
    const holdings = await this.getHoldings(organizationId, wallet);
    return this.prisma.portfolioSnapshot.create({
      data: {
        organizationId,
        wallet: wallet.toLowerCase(),
        chainId: this.chainId,
        holdings: holdings as unknown as Prisma.InputJsonValue,
      },
    });
  }

  history(organizationId: string, wallet: string, limit = 50) {
    return this.prisma.portfolioSnapshot.findMany({
      where: { organizationId, wallet: wallet.toLowerCase(), chainId: this.chainId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }
}
