import { BadRequestException, Injectable, Logger } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';
import { RoutingService } from '../routing/routing.service';

export interface HoldingValue {
  asset: string;
  value: string; // comparable value (same unit), e.g. USD in base units
}

export interface RiskProfileInput {
  maxConcentrationBps?: number;
  maxProtocolRiskScore?: number;
}

const DEFAULT_PROFILE = { maxConcentrationBps: 5000, maxProtocolRiskScore: 50 };
const POSITION_TYPES = ['LENDING', 'PERP', 'VAULT'] as const;
type PositionType = (typeof POSITION_TYPES)[number];

@Injectable()
export class RiskService {
  private readonly logger = new Logger(RiskService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    private readonly routing: RoutingService,
  ) {}

  async getProfile(organizationId: string) {
    const row = await this.prisma.riskProfile.findUnique({ where: { organizationId } });
    return row ?? { organizationId, ...DEFAULT_PROFILE };
  }

  async setProfile(organizationId: string, input: RiskProfileInput) {
    return this.prisma.riskProfile.upsert({
      where: { organizationId },
      create: { organizationId, ...DEFAULT_PROFILE, ...clean(input) },
      update: clean(input),
    });
  }

  /** Concentration risk from valued holdings. Higher max-weight / HHI = more concentrated. */
  async assessConcentration(organizationId: string, holdings: HoldingValue[]) {
    const profile = await this.getProfile(organizationId);
    const total = holdings.reduce((s, h) => s + BigInt(h.value), 0n);
    if (total === 0n) {
      return { totalValue: '0', maxWeightBps: 0, hhiBps: 0, breach: false, weights: [] };
    }

    const weights = holdings.map((h) => ({
      asset: h.asset,
      weightBps: Number((BigInt(h.value) * 10000n) / total),
    }));
    const maxWeightBps = Math.max(...weights.map((w) => w.weightBps));
    // Herfindahl-Hirschman Index in bps (Σ weight² normalised back to a 0..10000 scale).
    const hhiBps = Math.round(weights.reduce((s, w) => s + w.weightBps * w.weightBps, 0) / 10000);
    const breach = maxWeightBps > profile.maxConcentrationBps;

    if (breach) {
      await this.alert(organizationId, 'CONCENTRATION', `max weight ${maxWeightBps}bps`, {
        maxWeightBps,
        hhiBps,
        threshold: profile.maxConcentrationBps,
        weights,
      });
    }
    return { totalValue: total.toString(), maxWeightBps, hhiBps, breach, weights };
  }

  /** Protocol/contract risk from each registered adapter's on-chain getRiskScore(). */
  async assessProtocols(organizationId: string) {
    const profile = await this.getProfile(organizationId);
    const candidates = await this.routing.candidates();
    const protocols = candidates.map((c) => ({
      protocolId: c.protocolId,
      riskScore: Number(c.riskScore),
      breach: Number(c.riskScore) > profile.maxProtocolRiskScore,
    }));
    for (const p of protocols.filter((x) => x.breach)) {
      await this.alert(organizationId, 'PROTOCOL', `protocol ${p.protocolId} risk ${p.riskScore}`, p);
    }
    return { threshold: profile.maxProtocolRiskScore, protocols, breaches: protocols.filter((p) => p.breach) };
  }

  /** On-chain liquidation eligibility via LiquidationKeeperContract (routes to the venue's own check). */
  async checkPositionLiquidatable(organizationId: string, positionType: string, positionId: string) {
    const type = positionType.toUpperCase() as PositionType;
    if (!POSITION_TYPES.includes(type)) {
      throw new BadRequestException(`positionType must be one of ${POSITION_TYPES.join(', ')}`);
    }
    const keeper = this.chain.read('LiquidationKeeperContract');
    const typeId = (await (keeper.read as any)[type]()) as `0x${string}`;
    const liquidatable = (await keeper.read.checkLiquidatable([
      positionId as `0x${string}`,
      typeId,
    ])) as boolean;

    if (liquidatable) {
      await this.alert(organizationId, 'LIQUIDATION', `position ${positionId} liquidatable`, {
        positionId,
        positionType: type,
      });
    }
    return { positionId, positionType: type, liquidatable };
  }

  listAlerts(organizationId: string, limit = 50) {
    return this.prisma.riskAlert.findMany({
      where: { organizationId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }

  private alert(organizationId: string, type: string, subject: string, detail: unknown) {
    return this.prisma.riskAlert.create({
      data: { organizationId, type, subject, detail: detail as Prisma.InputJsonValue },
    });
  }
}

function clean(input: RiskProfileInput) {
  const out: RiskProfileInput = {};
  if (input.maxConcentrationBps !== undefined) out.maxConcentrationBps = input.maxConcentrationBps;
  if (input.maxProtocolRiskScore !== undefined) out.maxProtocolRiskScore = input.maxProtocolRiskScore;
  return out;
}
