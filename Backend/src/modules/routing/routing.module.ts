import { Module } from '@nestjs/common';
import { AuthModule } from '../auth/auth.module';
import { RoutingService } from './routing.service';
import { RoutingController } from './routing.controller';

@Module({
  imports: [AuthModule], // ApiKeyGuard
  providers: [RoutingService],
  controllers: [RoutingController],
  exports: [RoutingService], // Execution Service records outcomes + picks routes
})
export class RoutingModule {}
