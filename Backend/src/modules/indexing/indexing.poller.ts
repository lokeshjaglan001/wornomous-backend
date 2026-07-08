import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { IndexingService } from './indexing.service';

/**
 * Background cursor advancer. Single-process setInterval loop — fine for one indexer.
 * ponytail: setInterval, not BullMQ — no Redis dependency until we actually run multiple indexers
 * or need durable retry semantics. Upgrade path: move syncOnce() into a BullMQ repeatable job.
 */
@Injectable()
export class IndexingPoller implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(IndexingPoller.name);
  private timer?: NodeJS.Timeout;
  private running = false;
  private readonly intervalMs: number;
  private readonly enabled: boolean;

  constructor(
    private readonly indexing: IndexingService,
    config: ConfigService,
  ) {
    this.intervalMs = Number(config.get<string>('INDEXER_INTERVAL_MS', '4000'));
    // Off in tests (they drive syncOnce() explicitly) and when no addresses are configured.
    this.enabled =
      process.env.NODE_ENV !== 'test' && config.get<string>('INDEXER_ENABLED', 'true') === 'true';
  }

  onModuleInit() {
    if (!this.enabled) return;
    this.timer = setInterval(() => this.tick(), this.intervalMs);
  }

  onModuleDestroy() {
    if (this.timer) clearInterval(this.timer);
  }

  private async tick() {
    if (this.running) return; // skip overlap if a sync runs long
    this.running = true;
    try {
      const res = await this.indexing.syncOnce();
      if (res.indexed > 0) {
        this.logger.log(`indexed ${res.indexed} events in blocks ${res.from}..${res.to}`);
      }
    } catch (err) {
      this.logger.error(`sync failed: ${(err as Error).message}`);
    } finally {
      this.running = false;
    }
  }
}
