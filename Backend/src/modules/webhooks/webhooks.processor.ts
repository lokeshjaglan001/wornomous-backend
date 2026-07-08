import { Processor, WorkerHost } from '@nestjs/bullmq';
import { Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Job } from 'bullmq';
import { createHmac } from 'crypto';
import { PrismaService } from '../../common/prisma/prisma.service';
import { WEBHOOK_QUEUE } from './webhooks.service';

@Processor(WEBHOOK_QUEUE)
export class WebhooksProcessor extends WorkerHost {
  private readonly logger = new Logger(WebhooksProcessor.name);
  private readonly timeoutMs: number;

  constructor(
    private readonly prisma: PrismaService,
    config: ConfigService,
  ) {
    super();
    this.timeoutMs = Number(config.get<string>('WEBHOOK_TIMEOUT_MS', '5000'));
  }

  async process(job: Job<{ deliveryId: string }>): Promise<void> {
    const delivery = await this.prisma.webhookDelivery.findUnique({
      where: { id: job.data.deliveryId },
      include: { endpoint: true },
    });
    if (!delivery || !delivery.endpoint) return; // endpoint deleted — drop silently

    const body = JSON.stringify({ eventType: delivery.eventType, payload: delivery.payload });
    const signature = createHmac('sha256', delivery.endpoint.secret).update(body).digest('hex');
    const attempt = delivery.attempts + 1;
    const isLastAttempt = job.attemptsMade + 1 >= (job.opts.attempts ?? 1);

    try {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), this.timeoutMs);
      const res = await fetch(delivery.endpoint.url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-WORNOMOUS-event': delivery.eventType,
          'x-WORNOMOUS-signature': `sha256=${signature}`,
        },
        body,
        signal: controller.signal,
      }).finally(() => clearTimeout(timer));

      if (!res.ok) throw new Error(`non-2xx status ${res.status}`);

      await this.prisma.webhookDelivery.update({
        where: { id: delivery.id },
        data: { status: 'DELIVERED', attempts: attempt, responseStatus: res.status, deliveredAt: new Date() },
      });
    } catch (err) {
      const message = (err as Error).message.slice(0, 500);
      await this.prisma.webhookDelivery.update({
        where: { id: delivery.id },
        data: { attempts: attempt, lastError: message, status: isLastAttempt ? 'FAILED' : 'PENDING' },
      });
      if (!isLastAttempt) throw err; // let BullMQ retry with backoff
      this.logger.warn(`webhook ${delivery.id} failed after ${attempt} attempts: ${message}`);
    }
  }
}
