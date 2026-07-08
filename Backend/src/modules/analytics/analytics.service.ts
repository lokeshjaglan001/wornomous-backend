import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';
import { PortfolioService } from '../portfolio/portfolio.service';

const WAD = 10n ** 18n;

export interface HoldingAmount {
  asset: string;
  amount: string; // token base units
}

@Injectable()
export class AnalyticsService {
  private readonly logger = new Logger(AnalyticsService.name);
  private readonly chainId: number;

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    private readonly portfolio: PortfolioService,
    config: ConfigService,
  ) {
    this.chainId = Number(config.get<string>('CHAIN_ID', '31337'));
  }

  /** Chainlink price for an asset, normalised to 18-decimal USD. Reverts NoFeed if unpriced. */
  async priceOf(asset: string): Promise<bigint> {
    const feed = this.chain.read('ChainlinkPriceFeed');
    return (await feed.read.getPrice([asset as `0x${string}`])) as bigint;
  }

  /** USD value (18-dec) of a set of token amounts. value = amount * price / 1e18. */
  async valueHoldings(holdings: HoldingAmount[]) {
    const breakdown: Array<{ asset: string; amount: string; price: string; value: string }> = [];
    let total = 0n;
    for (const h of holdings) {
      const price = await this.priceOf(h.asset);
      const value = (BigInt(h.amount) * price) / WAD;
      total += value;
      breakdown.push({ asset: h.asset, amount: h.amount, price: price.toString(), value: value.toString() });
    }
    return { total: total.toString(), breakdown };
  }

  /** Value a wallet's TOKEN holdings at current prices (VAULT valuation needs underlying wiring). */
  async portfolioValue(organizationId: string, wallet: string) {
    const holdings = await this.portfolio.getHoldings(organizationId, wallet);
    const priceable = holdings
      .filter((h) => h.kind === 'TOKEN')
      .map((h) => ({ asset: h.address, amount: h.balance }));
    return this.valueHoldings(priceable);
  }

  /** PnL between the earliest and current snapshot, both valued at current prices. */
  async pnl(organizationId: string, wallet: string) {
    const w = wallet.toLowerCase();
    const snapshots = await this.prisma.portfolioSnapshot.findMany({
      where: { organizationId, wallet: w, chainId: this.chainId },
      orderBy: { createdAt: 'asc' },
    });
    if (snapshots.length === 0) {
      return { baselineValue: '0', currentValue: '0', pnl: '0', pnlPct: 0 };
    }
    const baseline = await this.valueSnapshot(snapshots[0].holdings);
    const current = await this.valueSnapshot(snapshots[snapshots.length - 1].holdings);
    const pnl = current - baseline;
    const pnlPct = baseline === 0n ? 0 : Number((pnl * 10000n) / baseline) / 100;
    return { baselineValue: baseline.toString(), currentValue: current.toString(), pnl: pnl.toString(), pnlPct };
  }

  private async valueSnapshot(holdings: unknown): Promise<bigint> {
    const arr = (holdings as Array<{ address: string; kind: string; balance: string }>) ?? [];
    let total = 0n;
    for (const h of arr) {
      if (h.kind !== 'TOKEN') continue;
      total += (BigInt(h.balance) * (await this.priceOf(h.address))) / WAD;
    }
    return total;
  }

  /** Execution volume + success/failure counts for an org (off-chain source of truth). */
  async volume(organizationId: string) {
    const rows = await this.prisma.execution.findMany({
      where: { organizationId },
      select: { status: true, amountIn: true },
    });
    let confirmed = 0;
    let failed = 0;
    let totalAmountIn = 0n;
    for (const r of rows) {
      if (r.status === 'CONFIRMED') {
        confirmed++;
        totalAmountIn += BigInt(r.amountIn);
      } else if (r.status === 'FAILED') {
        failed++;
      }
    }
    return {
      totalExecutions: rows.length,
      confirmed,
      failed,
      pending: rows.length - confirmed - failed,
      totalAmountInConfirmed: totalAmountIn.toString(),
    };
  }

  /** TVL = Σ totalAssets() across the org's tracked VAULT assets. */
  async tvl(organizationId: string) {
    const assets = await this.prisma.trackedAsset.findMany({
      where: { organizationId, chainId: this.chainId, kind: 'VAULT' },
    });
    const vaults: Array<{ address: string; totalAssets: string }> = [];
    let total = 0n;
    for (const a of assets) {
      const totalAssets = (await this.chain
        .read('VaultContract', a.address as `0x${string}`)
        .read.totalAssets()) as bigint;
      total += totalAssets;
      vaults.push({ address: a.address, totalAssets: totalAssets.toString() });
    }
    return { totalAssets: total.toString(), vaults };
  }
}
