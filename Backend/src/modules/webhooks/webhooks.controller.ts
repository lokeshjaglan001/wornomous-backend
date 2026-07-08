import { Body, Controller, Delete, Get, Param, Post, Query, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { WebhooksService } from './webhooks.service';
import { CreateEndpointDto, EmitDto } from './dto/webhooks.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };

@ApiTags('webhooks')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('webhooks')
export class WebhooksController {
  constructor(private readonly webhooks: WebhooksService) {}

  @Post('endpoints')
  @ApiOperation({ summary: 'Register a webhook endpoint (returns the HMAC secret once)' })
  create(@Req() req: ApiKeyReq, @Body() dto: CreateEndpointDto) {
    return this.webhooks.createEndpoint(req.auth.organizationId, dto);
  }

  @Get('endpoints')
  @ApiOperation({ summary: 'List webhook endpoints' })
  list(@Req() req: ApiKeyReq) {
    return this.webhooks.listEndpoints(req.auth.organizationId);
  }

  @Delete('endpoints/:id')
  @ApiOperation({ summary: 'Delete a webhook endpoint' })
  remove(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.webhooks.deleteEndpoint(req.auth.organizationId, id);
  }

  @Post('emit')
  @ApiOperation({ summary: 'Fan an event out to subscribed endpoints' })
  emit(@Req() req: ApiKeyReq, @Body() dto: EmitDto) {
    return this.webhooks.emit(req.auth.organizationId, dto.eventType, dto.payload);
  }

  @Get('deliveries')
  @ApiOperation({ summary: 'List recent webhook deliveries' })
  deliveries(@Req() req: ApiKeyReq, @Query('limit') limit?: string) {
    return this.webhooks.listDeliveries(req.auth.organizationId, limit ? Number(limit) : undefined);
  }

  @Get('deliveries/:id')
  @ApiOperation({ summary: 'Get a delivery record' })
  delivery(@Req() req: ApiKeyReq, @Param('id') id: string) {
    return this.webhooks.getDelivery(req.auth.organizationId, id);
  }
}
