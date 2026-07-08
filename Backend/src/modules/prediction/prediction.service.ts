import { BadGatewayException, BadRequestException, Injectable, Logger, NotFoundException } from '@nestjs/common';
import { pad, getAddress } from 'viem';
import { randomBytes } from 'crypto';
import { MarketStatus } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';

const PUSH_RESULT_ABI = [
  {
    type: 'function',
    name: 'pushResult',
    stateMutability: 'nonpayable',
    inputs: [
      { name: 'marketId', type: 'bytes32' },
      { name: 'outcome', type: 'uint8' },
    ],
    outputs: [],
  },
] as const;

// On-chain Status enum: None=0, Funding=1, Open=2, Closed=3, PendingResolution=4, Resolved=5, Disputed=6.
const STATUS_BY_CODE: Record<number, MarketStatus> = {
  0: 'OPEN', // None — treated as not-yet-open
  1: 'FUNDING',
  2: 'OPEN',
  3: 'CLOSED',
  4: 'PENDING',
  5: 'RESOLVED',
  6: 'DISPUTED',
};

export interface CreateMarketInput {
  marketId?: string;
  question?: string;
  description?: string;
  numOutcomes: number;
  liquidityParam: string;
  fundingDelaySec?: number;
  openDelaySec?: number;
  tradingDeadlineSec: number;
  resolveDelaySec?: number;
  resolutionTimeoutSec: number;
  collateralToken: `0x${string}`;
  oracleProvider?: `0x${string}`;
}

@Injectable()
export class PredictionService {
  private readonly logger = new Logger(PredictionService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
  ) {}

  async createMarket(organizationId: string, input: CreateMarketInput) {
    if (input.numOutcomes < 2) throw new BadRequestException('numOutcomes must be >= 2');
    if (input.marketId && !/^0x[0-9a-fA-F]{64}$/.test(input.marketId)) {
      throw new BadRequestException('marketId must be a 0x-prefixed 32-byte hex string (or omitted)');
    }
    const marketId = (input.marketId || `0x${randomBytes(32).toString('hex')}`) as `0x${string}`;
    const collateralToken = getAddress(input.collateralToken);
    const oracleProvider = input.oracleProvider ? getAddress(input.oracleProvider) : undefined;
    const now = Math.floor(Date.now() / 1000);

    // Phase timeline (absolute unix seconds). Contract requires open <= close <= resolve.
    const fundingDelay = input.fundingDelaySec ?? 0;
    const openDelay = input.openDelaySec ?? 0;
    const closeDelay = input.tradingDeadlineSec;
    const resolveDelay = input.resolveDelaySec ?? input.tradingDeadlineSec;
    if (openDelay > closeDelay || closeDelay > resolveDelay) {
      throw new BadRequestException('require openDelaySec <= tradingDeadlineSec <= resolveDelaySec');
    }
    const fundingTime = now + fundingDelay;
    const openTime = now + openDelay;
    const closeTime = now + closeDelay;
    const resolveTime = now + resolveDelay;

    let txHash: string;
    let pricingModule: string;
    try {
      pricingModule = this.chain.address('LMSRPricingModule');

      // Creator seeds C(0) collateral into the market — approve PM to pull it.
      await this.chain.approveMax(collateralToken, this.chain.address('PredictionMarketContract'));

      if (oracleProvider) {
        await this.chain.write('OracleAdapterContract', 'setOracleSource', [marketId, oracleProvider]);
      }

      const params = {
        numOutcomes: input.numOutcomes,
        liquidityParam: BigInt(input.liquidityParam),
        fundingTime: BigInt(fundingTime),
        openTime: BigInt(openTime),
        closeTime: BigInt(closeTime),
        resolveTime: BigInt(resolveTime),
        resolutionTimeout: BigInt(input.resolutionTimeoutSec),
        collateralToken: pad(collateralToken, { size: 32 }),
      };
      txHash = await this.chain.write('PredictionMarketContract', 'createMarket', [marketId, params, pricingModule]);
    } catch (err) {
      // Chain misconfig or a revert (bad collateral/oracle, no signer, unconfigured contracts) is an
      // upstream failure — surface it as a clean 502 with the reason, never a raw 500.
      const reason = (err as Error).message.split('\n')[0].slice(0, 300);
      this.logger.warn(`createMarket on-chain failure: ${reason}`);
      throw new BadGatewayException(`On-chain market creation failed: ${reason}`);
    }

    return this.prisma.predictionMarket.create({
      data: {
        marketId,
        organizationId,
        question: input.question,
        description: input.description,
        numOutcomes: input.numOutcomes,
        liquidityParam: input.liquidityParam,
        collateralToken: collateralToken.toLowerCase(),
        pricingModule,
        oracleProvider: oracleProvider?.toLowerCase(),
        status: openDelay > 0 ? 'FUNDING' : 'OPEN',
        fundingTime: new Date(fundingTime * 1000),
        openTime: new Date(openTime * 1000),
        closeTime: new Date(closeTime * 1000),
        resolveTime: new Date(resolveTime * 1000),
        txHash,
      },
    });
  }

  /** Deposit collateral during the funding window to deepen the market (grows LMSR b). */
  async addLiquidity(organizationId: string, marketId: string, amount: string) {
    const market = await this.getMarketRow(organizationId, marketId);
    // Contract allows addLiquidity only in the Funding phase (before openTime). Pre-check so a
    // wrong-phase call returns a clear 400 instead of an opaque on-chain revert wrapped as 502.
    const status = await this.readStatus(marketId);
    if (status !== 'FUNDING') {
      throw new BadRequestException(
        `Liquidity can only be added during the funding window (market status: ${status}). Create the market with openDelaySec > 0.`,
      );
    }
    await this.chain.approveMax(
      market.collateralToken as `0x${string}`,
      this.chain.address('PredictionMarketContract'),
    );
    const txHash = await this.chain.write('PredictionMarketContract', 'addLiquidity', [
      marketId as `0x${string}`,
      BigInt(amount),
    ]);
    return { marketId, amount, txHash };
  }

  async buy(organizationId: string, marketId: string, outcome: number, amount: string) {
    const market = await this.getMarketRow(organizationId, marketId);
    await this.chain.approveMax(
      market.collateralToken as `0x${string}`,
      this.chain.address('PredictionMarketContract'),
    );
    const txHash = await this.chain.write('PredictionMarketContract', 'buy', [
      marketId as `0x${string}`,
      outcome,
      BigInt(amount),
    ]);
    await this.prisma.marketTrade.create({
      data: { marketId, organizationId, outcome, amount, isBuy: true, txHash },
    });
    return { marketId, outcome, amount, txHash };
  }

  /** Drive resolution: request via PM, then have the (mock) provider push the winning outcome. */
  async resolve(organizationId: string, marketId: string, winningOutcome: number) {
    const market = await this.getMarketRow(organizationId, marketId);
    return this._resolveOnchain(market.marketId, market.oracleProvider, winningOutcome);
  }

  private async _resolveOnchain(marketId: string, oracleProvider: string | null, winningOutcome: number) {
    if (!oracleProvider) throw new BadRequestException('Market has no oracle provider configured');
    await this.chain.write('PredictionMarketContract', 'requestResolution', [marketId as `0x${string}`, '0x']);
    const hash = await this.chain.wallet!.writeContract({
      address: oracleProvider as `0x${string}`,
      abi: PUSH_RESULT_ABI,
      functionName: 'pushResult',
      args: [marketId as `0x${string}`, winningOutcome],
      account: this.chain.wallet!.account!,
      chain: this.chain.wallet!.chain,
    });
    await this.chain.public.waitForTransactionReceipt({ hash });
    const status = await this.readStatus(marketId);
    return this.prisma.predictionMarket.update({
      where: { marketId },
      data: { status, winningOutcome },
    });
  }

  /**
   * Keeper tick: advance each active market's on-chain phase (Funding->Open->Closed) as its time
   * windows elapse, mirror the status into the DB, and auto-resolve at resolveTime. The winning
   * outcome is taken as the current market-consensus (highest-priced outcome) — a stand-in for a real
   * oracle data feed, which a MockOracleProvider cannot fetch. Single-process setInterval, no Redis.
   * ponytail: consensus-as-truth is a demo heuristic; swap _pickWinner for a real feed in prod.
   */
  async syncPhases() {
    if (!this.chain.wallet?.account || !this.chain.hasAddress('PredictionMarketContract')) return;
    const active = await this.prisma.predictionMarket.findMany({
      where: { status: { in: ['FUNDING', 'OPEN', 'CLOSED'] } },
    });
    const nowMs = Date.now();
    for (const m of active) {
      try {
        // Auto-resolve once past resolveTime (oracle configured); else just advance the phase.
        if (m.oracleProvider && m.resolveTime && nowMs >= m.resolveTime.getTime()) {
          const winner = await this._pickWinner(m.marketId, m.numOutcomes);
          await this._resolveOnchain(m.marketId, m.oracleProvider, winner);
          this.logger.log(`auto-resolved ${m.marketId} -> outcome ${winner}`);
          continue;
        }
        await this.chain.write('PredictionMarketContract', 'syncPhase', [m.marketId as `0x${string}`]);
        const status = await this.readStatus(m.marketId);
        if (status !== m.status) {
          await this.prisma.predictionMarket.update({ where: { marketId: m.marketId }, data: { status } });
          this.logger.log(`phase ${m.marketId} -> ${status}`);
        }
      } catch (err) {
        this.logger.warn(`syncPhases ${m.marketId}: ${(err as Error).message.split('\n')[0]}`);
      }
    }
  }

  /** Highest-priced outcome = market consensus (demo stand-in for a real oracle answer). */
  private async _pickWinner(marketId: string, numOutcomes: number): Promise<number> {
    const pm = this.chain.read('PredictionMarketContract');
    let best = 0;
    let bestPrice = -1n;
    for (let i = 0; i < numOutcomes; i++) {
      const p = (await pm.read.getPrice([marketId as `0x${string}`, i])) as bigint;
      if (p > bestPrice) {
        bestPrice = p;
        best = i;
      }
    }
    return best;
  }

  /** Claim a settled payout (SettlementContract, pull-payment). */
  async claim(marketId: string) {
    const txHash = await this.chain.write('SettlementContract', 'claim', [marketId as `0x${string}`]);
    return { marketId, txHash };
  }

  async getMarket(organizationId: string, marketId: string) {
    const row = await this.getMarketRow(organizationId, marketId);
    const pm = this.chain.read('PredictionMarketContract');
    const [statusCode, quantities, marketStruct] = await Promise.all([
      pm.read.getMarketStatus([marketId as `0x${string}`]) as Promise<number>,
      pm.read.getQuantities([marketId as `0x${string}`]) as Promise<bigint[]>,
      pm.read.markets([marketId as `0x${string}`]) as Promise<readonly bigint[]>,
    ]);
    // markets() returns the Market struct as a tuple: [1]=liquidityParam(b), [11]=pool, [12]=totalLpShares.
    const liquidityParam = marketStruct[1];
    const pool = marketStruct[11];
    const totalLpShares = marketStruct[12];
    // Status None (0) means the market isn't on this chain (e.g. DB row from a prior chain instance).
    // getPrice would revert on a b=0 market — return the DB row with no on-chain block instead of 502.
    if (Number(statusCode) === 0) {
      return { ...row, onchain: null };
    }
    const raw: bigint[] = [];
    for (let i = 0; i < row.numOutcomes; i++) {
      raw.push((await pm.read.getPrice([marketId as `0x${string}`, i])) as bigint);
    }
    // LMSR getPrice rounds each outcome down independently, so the raw sum can be up to (n-1) wei
    // short of 1e18. Absorb that remainder into the last outcome so the display sums to exactly $1.
    const ONE = 10n ** 18n;
    const display = [...raw];
    const sumHead = display.slice(0, -1).reduce((a, b) => a + b, 0n);
    display[display.length - 1] = ONE - sumHead;
    const usd = (w: bigint) => (Number(w) / 1e18).toFixed(2); // "0.55"
    const cents = (w: bigint) => Math.round(Number(w) / 1e16); // 55  (¢ per $1)
    return {
      ...row,
      onchain: {
        status: STATUS_BY_CODE[Number(statusCode)] ?? 'OPEN',
        liquidityParam: liquidityParam.toString(), // live LMSR b (grows with addLiquidity)
        pool: pool.toString(), // collateral held = C(q)
        totalLpShares: totalLpShares.toString(), // sum of LP contributions
        quantities: quantities.map((q) => q.toString()),
        prices: raw.map((p) => p.toString()), // raw 1e18-scaled
        pricesUsd: display.map(usd), // ["0.55","0.45"] — sums to exactly 1.00
        pricesCents: display.map(cents), // [55,45] — sums to 100
      },
    };
  }

  list(organizationId: string, limit = 50) {
    return this.prisma.predictionMarket.findMany({
      where: { organizationId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }

  claimable(user: string, marketId: string) {
    return this.chain
      .read('SettlementContract')
      .read.getClaimable([user as `0x${string}`, marketId as `0x${string}`])
      .then((v) => ({ marketId, user, claimable: (v as bigint).toString() }));
  }

  private async readStatus(marketId: string): Promise<MarketStatus> {
    const code = Number(
      await this.chain.read('PredictionMarketContract').read.getMarketStatus([marketId as `0x${string}`]),
    );
    return STATUS_BY_CODE[code] ?? 'OPEN';
  }

  private async getMarketRow(organizationId: string, marketId: string) {
    const row = await this.prisma.predictionMarket.findUnique({ where: { marketId } });
    if (!row || row.organizationId !== organizationId) throw new NotFoundException('Market not found');
    return row;
  }
}
