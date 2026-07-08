import { Body, Controller, Get, Post, Query, Req, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import { ApiKeyContext } from '../auth/auth.service';
import { BillingService } from './billing.service';
import { SubscribeDto, VerifyPaymentDto } from './billing.dto';

type ApiKeyReq = Request & { auth: ApiKeyContext };
type JwtReq = Request & { user: { developerId: string; email: string } };

@ApiTags('billing')
@Controller('billing')
export class BillingController {
  constructor(private readonly billing: BillingService) {}

  @Get('plans')
  @ApiOperation({ summary: 'List available plans (public)' })
  plans() {
    return this.billing.plans();
  }

  @Get('usage')
  @ApiSecurity('api-key')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Current-period usage, tier, quota, remaining, overage' })
  usage(@Req() req: ApiKeyReq) {
    return this.billing.usage(req.auth.organizationId, req.auth.tier);
  }

  @Get('usage/history')
  @ApiSecurity('api-key')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Historical usage counters' })
  history(@Req() req: ApiKeyReq, @Query('months') months?: string) {
    return this.billing.history(req.auth.organizationId, months ? Number(months) : undefined);
  }

  @Get('subscription')
  @ApiSecurity('api-key')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Current subscription + usage + overage owed' })
  subscription(@Req() req: ApiKeyReq) {
    return this.billing.subscription(req.auth.organizationId, req.auth.tier);
  }

  @Get('keys-usage')
  @UseGuards(JwtAuthGuard)
  @ApiOperation({ summary: 'Org usage + per-API-key breakdown (dashboard, JWT session)' })
  keysUsage(@Req() req: JwtReq, @Query('organizationId') organizationId: string) {
    return this.billing.keysUsage(req.user.developerId, organizationId);
  }

  @Post('subscribe')
  @ApiSecurity('api-key')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Create a Razorpay order for a plan (FREE activates directly)' })
  subscribe(@Req() req: ApiKeyReq, @Body() dto: SubscribeDto) {
    return this.billing.createSubscriptionOrder(req.auth.organizationId, dto.tier);
  }

  @Post('verify')
  @ApiSecurity('api-key')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Verify Razorpay payment signature and activate the subscription' })
  verify(@Req() req: ApiKeyReq, @Body() dto: VerifyPaymentDto) {
    return this.billing.verifyAndActivate(req.auth.organizationId, dto.orderId, dto.paymentId, dto.signature);
  }
}
