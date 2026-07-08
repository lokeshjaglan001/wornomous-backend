import { Module } from '@nestjs/common';
import { AuthModule } from '../auth/auth.module';
import { IndexingService } from './indexing.service';
import { IndexingPoller } from './indexing.poller';
import { IndexingController } from './indexing.controller';

@Module({
  imports: [AuthModule], // ApiKeyGuard
  providers: [IndexingService, IndexingPoller],
  controllers: [IndexingController],
  exports: [IndexingService],
})
export class IndexingModule {}
