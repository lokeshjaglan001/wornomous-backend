import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { encodeAbiParameters, parseAbiParameters } from 'viem';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';

export interface QuoteRequest {
  tokenIn: `0x${string}`;
  tokenOut: `0x${string}`;
  amountIn: string; // uint256 as decimal string
  protocolId?: string; // optional pin to one protocol
}

export interface Candidate {
  protocolId: string;
  adapter: `0x${string}`;
  riskScore: bigint;
}

export interface ScoredRoute {
  protocolId: string;
  adapter: `0x${string}`;
  estimatedOut: string;
  riskScore: string;
  reliability: number;
  score: number;
  available: boolean;
}

// riskScore is "higher = riskier" (adapter-defined units); this maps it to a 0..1 multiplier.
const RISK_DIVISOR = 100;

@Injectable()
export class RoutingService {
  private readonly logger = new Logger(RoutingService.name);
  private readonly chainId: number;

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    config: ConfigService,
  ) {
    this.chainId = Number(config.get<string>('CHAIN_ID', '31337'));
  }

  /** Active adapters from the on-chain Registry, with each adapter's self-reported risk score. */
  async candidates(filterProtocolId?: string): Promise<Candidate[]> {
    if (!this.chain.hasAddress('Registry')) return [];
    const registry = this.chain.read('Registry');
    const pids = (await registry.read.listActiveAdapters()) as `0x${string}`[];

    const out: Candidate[] = [];
    for (const pid of pids) {
      if (filterProtocolId && pid.toLowerCase() !== filterProtocolId.toLowerCase()) continue;
      const adapter = (await registry.read.getAdapter([pid])) as `0x${string}`;
      const riskScore = (await this.chain
        .read('IProtocolAdapter', adapter)
        .read.getRiskScore()) as bigint;
      out.push({ protocolId: pid, adapter, riskScore });
    }
    return out;
  }

  /** Rank candidate routes for a swap by expected output, adjusted for risk + historical reliability. */
  async quote(req: QuoteRequest): Promise<{ best: ScoredRoute | null; routes: ScoredRoute[] }> {
    const candidates = await this.candidates(req.protocolId);
    const stats = await this.reliabilityMap(candidates.map((c) => c.protocolId));
    const params = encodeAbiParameters(parseAbiParameters('address, address, uint256'), [
      req.tokenIn,
      req.tokenOut,
      BigInt(req.amountIn),
    ]);

    const routes: ScoredRoute[] = [];
    for (const c of candidates) {
      let estimatedOut = 0n;
      let available = true;
      try {
        estimatedOut = (await this.chain
          .read('IProtocolAdapter', c.adapter)
          .read.getQuote([params])) as bigint;
      } catch {
        available = false; // adapter reverted the quote (e.g. no liquidity) — keep but unranked
      }
      const reliability = stats.get(c.protocolId) ?? this.defaultReliability();
      routes.push({
        protocolId: c.protocolId,
        adapter: c.adapter,
        estimatedOut: estimatedOut.toString(),
        riskScore: c.riskScore.toString(),
        reliability,
        score: available ? this.scoreRoute(estimatedOut, c.riskScore, reliability) : 0,
        available,
      });
    }

    routes.sort((a, b) => b.score - a.score);
    const best = routes.find((r) => r.available) ?? null;
    return { best, routes };
  }

  /** Pure ranking score. Higher output, lower risk, higher reliability → higher score. */
  scoreRoute(estimatedOut: bigint, riskScore: bigint, reliability: number): number {
    const riskFactor = 1 / (1 + Number(riskScore) / RISK_DIVISOR);
    // ponytail: Number() on estimatedOut loses precision above ~9e15 wei, but only ranking order
    // matters here and all candidates use the same scale. Exact math would need bigint sort keys.
    return Number(estimatedOut) * reliability * riskFactor;
  }

  /** Scored protocol list without a specific trade (reliability + risk only). */
  async getProtocols() {
    const candidates = await this.candidates();
    const stats = await this.reliabilityMap(candidates.map((c) => c.protocolId));
    return candidates
      .map((c) => {
        const reliability = stats.get(c.protocolId) ?? this.defaultReliability();
        const riskFactor = 1 / (1 + Number(c.riskScore) / RISK_DIVISOR);
        return {
          protocolId: c.protocolId,
          adapter: c.adapter,
          riskScore: c.riskScore.toString(),
          reliability,
          score: reliability * riskFactor,
        };
      })
      .sort((a, b) => b.score - a.score);
  }

  /** Record an execution outcome so routing learns which protocols are reliable. */
  async recordOutcome(protocolId: string, success: boolean) {
    return this.prisma.protocolStats.upsert({
      where: { protocolId },
      create: {
        protocolId,
        chainId: this.chainId,
        successCount: success ? 1 : 0,
        failureCount: success ? 0 : 1,
      },
      update: success ? { successCount: { increment: 1 } } : { failureCount: { increment: 1 } },
    });
  }

  private async reliabilityMap(protocolIds: string[]): Promise<Map<string, number>> {
    const rows = await this.prisma.protocolStats.findMany({ where: { protocolId: { in: protocolIds } } });
    const map = new Map<string, number>();
    for (const r of rows) {
      // Laplace-smoothed success rate: unproven protocols sit at 0.5, not an over-optimistic 1.0.
      map.set(r.protocolId, (r.successCount + 1) / (r.successCount + r.failureCount + 2));
    }
    return map;
  }

  private defaultReliability() {
    return 0.5;
  }
}
