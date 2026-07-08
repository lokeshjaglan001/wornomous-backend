import { Module } from '@nestjs/common';
import { AuthModule } from '../auth/auth.module';
import { PredictionService } from './prediction.service';
import { PredictionController } from './prediction.controller';
import { PredictionPoller } from './prediction.poller';

@Module({
  imports: [AuthModule],
  providers: [PredictionService, PredictionPoller],
  controllers: [PredictionController],
  exports: [PredictionService],
})
export class PredictionModule {}
