import { Body, Controller, Get, Param, Post, Query, Req, UseFilters, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ChainErrorFilter } from '../../common/filters/chain-error.filter';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { PredictionService } from './prediction.service';
import { AddLiquidityDto, BuyDto, CreateMarketDto, ResolveDto } from './dto/prediction.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('prediction')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@UseFilters(ChainErrorFilter)
@Controller('prediction/markets')
export class PredictionController {
  constructor(private readonly prediction: PredictionService) {}

  @Post()
  @ApiOperation({ summary: 'Create a prediction market (LMSR)' })
  create(@Req() req: ApiKeyReq, @Body() dto: CreateMarketDto) {
    return this.prediction.createMarket(req.auth.organizationId, dto);
  }

  @Get()
  @ApiOperation({ summary: 'List markets for the organization' })
  list(@Req() req: ApiKeyReq, @Query('limit') limit?: string) {
    return this.prediction.list(req.auth.organizationId, limit ? Number(limit) : undefined);
  }

  @Get(':marketId')
  @ApiOperation({ summary: 'Market state (DB + on-chain status/quantities/prices)' })
  get(@Req() req: ApiKeyReq, @Param('marketId') marketId: string) {
    return this.prediction.getMarket(req.auth.organizationId, marketId);
  }

  @Post(':marketId/liquidity')
  @ApiOperation({ summary: 'Add liquidity during the funding phase (grows LMSR b)' })
  addLiquidity(@Req() req: ApiKeyReq, @Param('marketId') marketId: string, @Body() dto: AddLiquidityDto) {
    return this.prediction.addLiquidity(req.auth.organizationId, marketId, dto.amount);
  }

  @Post(':marketId/buy')
  @ApiOperation({ summary: 'Buy outcome shares' })
  buy(@Req() req: ApiKeyReq, @Param('marketId') marketId: string, @Body() dto: BuyDto) {
    return this.prediction.buy(req.auth.organizationId, marketId, dto.outcome, dto.amount);
  }

  @Post(':marketId/resolve')
  @ApiOperation({ summary: 'Resolve a market via its oracle provider' })
  resolve(@Req() req: ApiKeyReq, @Param('marketId') marketId: string, @Body() dto: ResolveDto) {
    return this.prediction.resolve(req.auth.organizationId, marketId, dto.winningOutcome);
  }

  @Post(':marketId/claim')
  @ApiOperation({ summary: 'Claim a settled payout' })
  claim(@Param('marketId') marketId: string) {
    return this.prediction.claim(marketId);
  }

  @Get(':marketId/claimable/:user')
  @ApiOperation({ summary: 'Claimable payout for a user' })
  claimable(@Param('marketId') marketId: string, @Param('user') user: string) {
    return this.prediction.claimable(user, marketId);
  }
}
