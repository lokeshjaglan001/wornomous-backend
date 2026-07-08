import { Module } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { AuthModule } from '../auth/auth.module';
import { BillingService } from './billing.service';
import { BillingController } from './billing.controller';
import { BillingInterceptor } from './billing.interceptor';
import { RazorpayService } from './razorpay.service';

@Module({
  imports: [AuthModule],
  providers: [BillingService, RazorpayService, { provide: APP_INTERCEPTOR, useClass: BillingInterceptor }],
  controllers: [BillingController],
  exports: [BillingService],
})
export class BillingModule {}
