import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { PredictionService } from './prediction.service';

/**
 * Market phase keeper. Ticks on an interval and advances each active market through its lifecycle
 * (Funding -> Open -> Closed -> Resolved) as time windows elapse, and auto-resolves at resolveTime.
 * ponytail: setInterval, not BullMQ — no Redis dependency for a single keeper. Upgrade path: move
 * syncPhases() into a BullMQ repeatable job if we need durable retries or multiple keepers.
 */
@Injectable()
export class PredictionPoller implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(PredictionPoller.name);
  private timer?: NodeJS.Timeout;
  private running = false;
  private readonly intervalMs: number;
  private readonly enabled: boolean;

  constructor(
    private readonly prediction: PredictionService,
    config: ConfigService,
  ) {
    this.intervalMs = Number(config.get<string>('MARKET_KEEPER_INTERVAL_MS', '5000'));
    this.enabled =
      process.env.NODE_ENV !== 'test' && config.get<string>('MARKET_KEEPER_ENABLED', 'true') === 'true';
  }

  onModuleInit() {
    if (!this.enabled) return;
    this.timer = setInterval(() => this.tick(), this.intervalMs);
  }

  onModuleDestroy() {
    if (this.timer) clearInterval(this.timer);
  }

  private async tick() {
    if (this.running) return; // skip overlap if a tick runs long
    this.running = true;
    try {
      await this.prediction.syncPhases();
    } catch (err) {
      this.logger.warn(`keeper tick failed: ${(err as Error).message.split('\n')[0]}`);
    } finally {
      this.running = false;
    }
  }
}
