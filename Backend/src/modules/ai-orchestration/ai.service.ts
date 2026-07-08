import { BadRequestException, Inject, Injectable, Logger, NotFoundException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { RiskService } from '../risk/risk.service';
import { ExecutionService } from '../execution/execution.service';
import { INTENT_PARSER, IntentParser, ParsedIntent } from './intent-parser';

@Injectable()
export class AiService {
  private readonly logger = new Logger(AiService.name);

  constructor(
    private readonly prisma: PrismaService,
    @Inject(INTENT_PARSER) private readonly parser: IntentParser,
    private readonly risk: RiskService,
    private readonly execution: ExecutionService,
  ) {}

  /** NL intent -> structured strategy -> guardrails -> risk validation -> persist (APPROVED | REJECTED). */
  async createStrategy(organizationId: string, intentText: string) {
    const parsed = await this.parser.parse(intentText);
    this.guardrail(parsed); // structural — throws 400 on malformed strategy

    // Risk validation: reuse the concentration check, treating allocation weights as comparable value.
    const holdings = parsed.allocations.map((a) => ({ asset: a.asset, value: String(a.weightBps) }));
    const concentration = await this.risk.assessConcentration(organizationId, holdings);

    const status = concentration.breach ? 'REJECTED' : 'APPROVED';
    const reason = concentration.breach
      ? `Concentration ${concentration.maxWeightBps}bps exceeds risk profile`
      : null;

    return this.prisma.aiStrategy.create({
      data: {
        organizationId,
        intentText,
        action: parsed.action,
        amount: parsed.amount,
        riskTolerance: parsed.riskTolerance,
        timeHorizon: parsed.timeHorizon,
        allocations: parsed as unknown as Prisma.InputJsonValue,
        rationale: parsed.rationale,
        status,
        reason,
      },
    });
  }

  /** Hand an APPROVED swap strategy to Execution. Advisory "invest" plans have no on-chain step. */
  async execute(organizationId: string, id: string) {
    const strategy = await this.getById(organizationId, id);
    if (strategy.status !== 'APPROVED') {
      throw new BadRequestException(`Strategy is ${strategy.status}, only APPROVED strategies can execute`);
    }
    const parsed = strategy.allocations as unknown as ParsedIntent;
    if (strategy.action !== 'swap' || !parsed.swap) {
      throw new BadRequestException('Only swap strategies with concrete token addresses are executable on-chain');
    }

    const exec = await this.execution.submitSwap(organizationId, {
      tokenIn: parsed.swap.tokenIn,
      tokenOut: parsed.swap.tokenOut,
      amountIn: parsed.swap.amountIn,
    });
    const updated = await this.prisma.aiStrategy.update({
      where: { id },
      data: { status: 'EXECUTED' },
    });
    return { strategy: updated, execution: exec };
  }

  async getById(organizationId: string, id: string) {
    const row = await this.prisma.aiStrategy.findFirst({ where: { id, organizationId } });
    if (!row) throw new NotFoundException('Strategy not found');
    return row;
  }

  list(organizationId: string, limit = 50) {
    return this.prisma.aiStrategy.findMany({
      where: { organizationId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }

  private guardrail(p: ParsedIntent) {
    if (!(Number(p.amount) > 0)) throw new BadRequestException('Strategy amount must be a positive number');
    if (!p.allocations?.length) throw new BadRequestException('Strategy must have at least one allocation');
    const total = p.allocations.reduce((s, a) => s + a.weightBps, 0);
    if (p.allocations.some((a) => a.weightBps < 0)) {
      throw new BadRequestException('Allocation weights must be non-negative');
    }
    // Allow a small rounding band around 100% (9900–10100 bps).
    if (total < 9900 || total > 10100) {
      throw new BadRequestException(`Allocations must sum to ~10000 bps (got ${total})`);
    }
  }
}
