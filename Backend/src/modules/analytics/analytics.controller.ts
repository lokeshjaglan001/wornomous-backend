import { Body, Controller, Get, Param, Post, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { AnalyticsService } from './analytics.service';
import { ValueDto } from './dto/value.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('analytics')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('analytics')
export class AnalyticsController {
  constructor(private readonly analytics: AnalyticsService) {}

  @Post('value')
  @ApiOperation({ summary: 'USD value (18-dec) of a set of token amounts' })
  value(@Body() dto: ValueDto) {
    return this.analytics.valueHoldings(dto.holdings);
  }

  @Get('portfolio/:wallet/value')
  @ApiOperation({ summary: 'Current USD value of a wallet’s token holdings' })
  portfolioValue(@Req() req: ApiKeyReq, @Param('wallet') wallet: string) {
    return this.analytics.portfolioValue(req.auth.organizationId, wallet);
  }

  @Get('portfolio/:wallet/pnl')
  @ApiOperation({ summary: 'PnL between earliest and latest snapshot at current prices' })
  pnl(@Req() req: ApiKeyReq, @Param('wallet') wallet: string) {
    return this.analytics.pnl(req.auth.organizationId, wallet);
  }

  @Get('volume')
  @ApiOperation({ summary: 'Execution volume + success/failure counts' })
  volume(@Req() req: ApiKeyReq) {
    return this.analytics.volume(req.auth.organizationId);
  }

  @Get('tvl')
  @ApiOperation({ summary: 'TVL across the org’s tracked vaults' })
  tvl(@Req() req: ApiKeyReq) {
    return this.analytics.tvl(req.auth.organizationId);
  }
}
