import { Body, Controller, Delete, Get, Param, Post, Query, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { PortfolioService } from './portfolio.service';
import { AddAssetDto } from './dto/asset.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('portfolio')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('portfolio')
export class PortfolioController {
  constructor(private readonly portfolio: PortfolioService) {}

  @Post('assets')
  @ApiOperation({ summary: 'Track a token/vault asset for the organization' })
  addAsset(@Req() req: ApiKeyReq, @Body() dto: AddAssetDto) {
    return this.portfolio.addAsset(req.auth.organizationId, dto);
  }

  @Get('assets')
  @ApiOperation({ summary: 'List tracked assets' })
  listAssets(@Req() req: ApiKeyReq) {
    return this.portfolio.listAssets(req.auth.organizationId);
  }

  @Delete('assets/:id')
  @ApiOperation({ summary: 'Stop tracking an asset' })
  removeAsset(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.portfolio.removeAsset(req.auth.organizationId, id);
  }

  @Get(':wallet')
  @ApiOperation({ summary: 'Live holdings of a wallet across tracked assets' })
  holdings(@Req() req: ApiKeyReq, @Param('wallet') wallet: string) {
    return this.portfolio.getHoldings(req.auth.organizationId, wallet);
  }

  @Post(':wallet/snapshot')
  @ApiOperation({ summary: 'Persist a point-in-time holdings snapshot' })
  snapshot(@Req() req: ApiKeyReq, @Param('wallet') wallet: string) {
    return this.portfolio.snapshot(req.auth.organizationId, wallet);
  }

  @Get(':wallet/history')
  @ApiOperation({ summary: 'Historical holdings snapshots' })
  history(@Req() req: ApiKeyReq, @Param('wallet') wallet: string, @Query('limit') limit?: string) {
    return this.portfolio.history(req.auth.organizationId, wallet, limit ? Number(limit) : undefined);
  }
}
