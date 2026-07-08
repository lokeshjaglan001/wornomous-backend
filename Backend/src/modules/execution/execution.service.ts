import { BadRequestException, Injectable, Logger, NotFoundException } from '@nestjs/common';
import { encodeAbiParameters, parseAbiParameters, type Abi } from 'viem';
import { PrismaService } from '../../common/prisma/prisma.service';
import { ChainService } from '../../common/contracts/chain.service';
import { RoutingService } from '../routing/routing.service';
import { WebhooksService } from '../webhooks/webhooks.service';
import { WORNOMOUS_ABIS } from '../../common/contracts/abis.generated';

const ERC20_ABI = [
  { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ name: 's', type: 'address' }, { name: 'a', type: 'uint256' }], outputs: [{ type: 'bool' }] },
  { type: 'function', name: 'allowance', stateMutability: 'view', inputs: [{ name: 'o', type: 'address' }, { name: 's', type: 'address' }], outputs: [{ type: 'uint256' }] },
] as const satisfies Abi;

export interface SwapIntent {
  tokenIn: `0x${string}`;
  tokenOut: `0x${string}`;
  amountIn: string;
  minAmountOut?: string;
  protocolId?: string;
  deadlineSeconds?: number;
}

@Injectable()
export class ExecutionService {
  private readonly logger = new Logger(ExecutionService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
    private readonly routing: RoutingService,
    private readonly webhooks: WebhooksService,
  ) {}

  /** Route an intent, execute it on-chain via RouterContract, track status. Synchronous:
   *  ponytail — no BullMQ/Redis until we need durable retries or throughput; upgrade path is to
   *  move the on-chain send + receipt-wait into a queued job and return PENDING immediately. */
  async submitSwap(organizationId: string, intent: SwapIntent) {
    const { best } = await this.routing.quote({
      tokenIn: intent.tokenIn,
      tokenOut: intent.tokenOut,
      amountIn: intent.amountIn,
      protocolId: intent.protocolId,
    });
    if (!best) throw new BadRequestException('No viable route for this swap');

    const minAmountOut = intent.minAmountOut ?? '0';
    const record = await this.prisma.execution.create({
      data: {
        organizationId,
        protocolId: best.protocolId,
        tokenIn: intent.tokenIn,
        tokenOut: intent.tokenOut,
        amountIn: intent.amountIn,
        minAmountOut,
        estimatedOut: best.estimatedOut,
        status: 'PENDING',
      },
    });

    try {
      const { txHash } = await this.executeOnChain(intent, best.protocolId, minAmountOut);
      await this.routing.recordOutcome(best.protocolId, true);
      const confirmed = await this.prisma.execution.update({
        where: { id: record.id },
        data: { status: 'CONFIRMED', txHash },
      });
      // Platform event → webhook fan-out. Fire-and-forget: a webhook failure must never fail the swap.
      this.webhooks
        .emit(organizationId, 'execution.completed', {
          id: confirmed.id,
          protocolId: confirmed.protocolId,
          tokenIn: confirmed.tokenIn,
          tokenOut: confirmed.tokenOut,
          amountIn: confirmed.amountIn,
          estimatedOut: confirmed.estimatedOut,
          txHash,
        })
        .catch((e) => this.logger.warn(`webhook emit failed: ${(e as Error).message}`));
      return confirmed;
    } catch (err) {
      const reason = (err as Error).message.slice(0, 500);
      await this.routing.recordOutcome(best.protocolId, false);
      return this.prisma.execution.update({
        where: { id: record.id },
        data: { status: 'FAILED', failureReason: reason },
      });
    }
  }

  private async executeOnChain(intent: SwapIntent, protocolId: string, minAmountOut: string) {
    const wallet = this.chain.wallet;
    if (!wallet?.account) throw new Error('Backend signer not configured (BACKEND_PRIVATE_KEY)');
    const account = wallet.account;
    const router = this.chain.address('RouterContract');
    const amountIn = BigInt(intent.amountIn);

    await this.ensureAllowance(intent.tokenIn, account.address, router, amountIn);

    // adapterCalldata for the canonical adapter ABI: abi.encode(tokenIn, tokenOut, amountIn).
    // ponytail: canonical encoding covers MockAdapter + any adapter using the same shape; real
    // heterogeneous adapters (Uniswap/Aave) need per-adapter encoders — add when those land.
    const adapterCalldata = encodeAbiParameters(parseAbiParameters('address, address, uint256'), [
      intent.tokenIn,
      intent.tokenOut,
      amountIn,
    ]);
    const params = {
      protocolId: protocolId as `0x${string}`,
      tokenIn: intent.tokenIn,
      tokenOut: intent.tokenOut,
      amountIn,
      minAmountOut: BigInt(minAmountOut),
      deadline: BigInt(Math.floor(Date.now() / 1000) + (intent.deadlineSeconds ?? 300)),
      adapterCalldata,
    };

    // Simulate first — surfaces the revert reason (deadline/slippage/no-adapter) without spending gas.
    const { request } = await this.chain.public.simulateContract({
      address: router,
      abi: WORNOMOUS_ABIS.RouterContract as Abi,
      functionName: 'executeSwap',
      args: [params],
      account,
    });
    const txHash = await wallet.writeContract(request as any);
    const receipt = await this.chain.public.waitForTransactionReceipt({ hash: txHash });
    if (receipt.status !== 'success') throw new Error(`Transaction reverted: ${txHash}`);
    return { txHash };
  }

  private async ensureAllowance(
    token: `0x${string}`,
    owner: `0x${string}`,
    spender: `0x${string}`,
    amount: bigint,
  ) {
    const current = (await this.chain.public.readContract({
      address: token,
      abi: ERC20_ABI,
      functionName: 'allowance',
      args: [owner, spender],
    })) as bigint;
    if (current >= amount) return;

    const hash = await this.chain.wallet!.writeContract({
      address: token,
      abi: ERC20_ABI,
      functionName: 'approve',
      args: [spender, amount],
      account: this.chain.wallet!.account!,
      chain: this.chain.wallet!.chain,
    });
    await this.chain.public.waitForTransactionReceipt({ hash });
  }

  async getById(organizationId: string, id: string) {
    const row = await this.prisma.execution.findUnique({ where: { id } });
    if (!row || row.organizationId !== organizationId) throw new NotFoundException('Execution not found');
    return row;
  }

  async list(organizationId: string, limit = 50) {
    return this.prisma.execution.findMany({
      where: { organizationId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }
}
