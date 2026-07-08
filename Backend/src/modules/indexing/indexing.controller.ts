import { Controller, Get, Post, Query, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { IndexingService } from './indexing.service';
import { QueryEventsDto } from './dto/query-events.dto';

@ApiTags('indexing')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('indexing')
export class IndexingController {
  constructor(private readonly indexing: IndexingService) {}

  @Get('events')
  @ApiOperation({ summary: 'Query decoded on-chain events' })
  events(@Query() query: QueryEventsDto) {
    return this.indexing.getEvents(query);
  }

  @Get('status')
  @ApiOperation({ summary: 'Indexer cursor + total indexed events' })
  status() {
    return this.indexing.status();
  }

  @Post('sync')
  @ApiOperation({ summary: 'Force a cursor-to-head sync (ops/testing)' })
  async sync() {
    const res = await this.indexing.syncOnce();
    return { from: res.from.toString(), to: res.to.toString(), indexed: res.indexed };
  }
}
