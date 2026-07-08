import { Body, Controller, Get, Param, Post, Put, Query, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { RiskService } from './risk.service';
import { ConcentrationDto, RiskProfileDto } from './dto/risk.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('risk')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('risk')
export class RiskController {
  constructor(private readonly risk: RiskService) {}

  @Get('profile')
  @ApiOperation({ summary: 'Get risk thresholds' })
  getProfile(@Req() req: ApiKeyReq) {
    return this.risk.getProfile(req.auth.organizationId);
  }

  @Put('profile')
  @ApiOperation({ summary: 'Set risk thresholds' })
  setProfile(@Req() req: ApiKeyReq, @Body() dto: RiskProfileDto) {
    return this.risk.setProfile(req.auth.organizationId, dto);
  }

  @Post('concentration')
  @ApiOperation({ summary: 'Assess portfolio concentration risk' })
  concentration(@Req() req: ApiKeyReq, @Body() dto: ConcentrationDto) {
    return this.risk.assessConcentration(req.auth.organizationId, dto.holdings);
  }

  @Get('protocols')
  @ApiOperation({ summary: 'Assess protocol/contract risk across registered adapters' })
  protocols(@Req() req: ApiKeyReq) {
    return this.risk.assessProtocols(req.auth.organizationId);
  }

  @Get('position/:type/:positionId')
  @ApiOperation({ summary: 'On-chain liquidation check for a position (LENDING|PERP|VAULT)' })
  position(@Req() req: ApiKeyReq, @Param('type') type: string, @Param('positionId') positionId: string) {
    return this.risk.checkPositionLiquidatable(req.auth.organizationId, type, positionId);
  }

  @Get('alerts')
  @ApiOperation({ summary: 'List triggered risk alerts' })
  alerts(@Req() req: ApiKeyReq, @Query('limit') limit?: string) {
    return this.risk.listAlerts(req.auth.organizationId, limit ? Number(limit) : undefined);
  }
}
