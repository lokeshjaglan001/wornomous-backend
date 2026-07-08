import { Body, Controller, Get, Param, Post, Query, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { AiService } from './ai.service';
import { CreateStrategyDto } from './dto/ai.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('ai')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('ai')
export class AiController {
  constructor(private readonly ai: AiService) {}

  @Post('strategy')
  @ApiOperation({ summary: 'Parse an NL intent into a risk-validated strategy (APPROVED | REJECTED)' })
  create(@Req() req: ApiKeyReq, @Body() dto: CreateStrategyDto) {
    return this.ai.createStrategy(req.auth.organizationId, dto.intent);
  }

  @Post('strategy/:id/execute')
  @ApiOperation({ summary: 'Execute an APPROVED swap strategy on-chain via Execution' })
  execute(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.ai.execute(req.auth.organizationId, id);
  }

  @Get('strategy/:id')
  @ApiOperation({ summary: 'Fetch a single strategy' })
  get(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.ai.getById(req.auth.organizationId, id);
  }

  @Get('strategy')
  @ApiOperation({ summary: 'List strategies for the org' })
  list(@Req() req: ApiKeyReq, @Query('limit') limit?: string) {
    return this.ai.list(req.auth.organizationId, limit ? Number(limit) : undefined);
  }
}
