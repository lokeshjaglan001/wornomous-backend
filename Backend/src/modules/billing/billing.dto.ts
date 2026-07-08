import { ApiProperty } from '@nestjs/swagger';
import { IsIn, IsString } from 'class-validator';
import { OrgTier } from '@prisma/client';

export class SubscribeDto {
  @ApiProperty({ enum: ['FREE', 'GROWTH', 'ENTERPRISE'], description: 'Plan tier to subscribe to' })
  @IsIn(['FREE', 'GROWTH', 'ENTERPRISE'])
  tier!: OrgTier;
}

export class VerifyPaymentDto {
  @ApiProperty({ example: 'order_XXXX', description: 'razorpay_order_id from checkout' })
  @IsString()
  orderId!: string;

  @ApiProperty({ example: 'pay_XXXX', description: 'razorpay_payment_id from checkout' })
  @IsString()
  paymentId!: string;

  @ApiProperty({ example: 'hexsig', description: 'razorpay_signature from checkout' })
  @IsString()
  signature!: string;
}
