import { Controller, Get } from '@nestjs/common';
import { ApiTags, ApiOkResponse } from '@nestjs/swagger';
import { PrismaService } from '../common/prisma/prisma.service';
import { ChainService } from '../common/contracts/chain.service';

@ApiTags('health')
@Controller('health')
export class HealthController {
  constructor(
    private readonly prisma: PrismaService,
    private readonly chain: ChainService,
  ) {}

  @Get()
  @ApiOkResponse({ description: 'Liveness + dependency status' })
  async check() {
    const [db, chain] = await Promise.all([this.pingDb(), this.pingChain()]);
    const ok = db && chain;
    return { status: ok ? 'ok' : 'degraded', db, chain };
  }

  private async pingDb(): Promise<boolean> {
    try {
      await this.prisma.$queryRaw`SELECT 1`;
      return true;
    } catch {
      return false;
    }
  }

  private async pingChain(): Promise<boolean> {
    try {
      await this.chain.public.getBlockNumber();
      return true;
    } catch {
      return false;
    }
  }
}
