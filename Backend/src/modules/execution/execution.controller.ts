import { Body, Controller, Get, Param, Query, Req, UseGuards } from '@nestjs/common';
import { Post } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { ExecutionService } from './execution.service';
import { SwapDto } from './dto/swap.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('execution')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('execution')
export class ExecutionController {
  constructor(private readonly execution: ExecutionService) {}

  @Post('swap')
  @ApiOperation({ summary: 'Submit a swap intent — routes and executes on-chain' })
  swap(@Req() req: ApiKeyReq, @Body() dto: SwapDto) {
    return this.execution.submitSwap(req.auth.organizationId, dto);
  }

  @Get(':id')
  @ApiOperation({ summary: 'Get an execution by id' })
  get(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.execution.getById(req.auth.organizationId, id);
  }

  @Get()
  @ApiOperation({ summary: 'List executions for the calling organization' })
  list(@Req() req: ApiKeyReq, @Query('limit') limit?: string) {
    return this.execution.list(req.auth.organizationId, limit ? Number(limit) : undefined);
  }
}
