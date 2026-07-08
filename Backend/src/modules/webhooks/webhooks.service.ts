import { Injectable, NotFoundException } from '@nestjs/common';
import { InjectQueue } from '@nestjs/bullmq';
import { Queue } from 'bullmq';
import { ConfigService } from '@nestjs/config';
import { randomBytes } from 'crypto';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';

export const WEBHOOK_QUEUE = 'webhooks';

export interface CreateEndpointInput {
  url: string;
  events?: string[];
  secret?: string;
}

@Injectable()
export class WebhooksService {
  private readonly maxAttempts: number;
  private readonly backoffMs: number;

  constructor(
    private readonly prisma: PrismaService,
    @InjectQueue(WEBHOOK_QUEUE) private readonly queue: Queue,
    config: ConfigService,
  ) {
    this.maxAttempts = Number(config.get<string>('WEBHOOK_MAX_ATTEMPTS', '5'));
    this.backoffMs = Number(config.get<string>('WEBHOOK_BACKOFF_MS', '1000'));
  }

  async createEndpoint(organizationId: string, input: CreateEndpointInput) {
    const endpoint = await this.prisma.webhookEndpoint.create({
      data: {
        organizationId,
        url: input.url,
        events: input.events ?? [],
        secret: input.secret ?? randomBytes(24).toString('hex'),
      },
    });
    return endpoint; // secret returned so the app can verify signatures
  }

  listEndpoints(organizationId: string) {
    return this.prisma.webhookEndpoint.findMany({ where: { organizationId } });
  }

  async deleteEndpoint(organizationId: string, id: string) {
    const ep = await this.prisma.webhookEndpoint.findUnique({ where: { id } });
    if (!ep || ep.organizationId !== organizationId) throw new NotFoundException('Endpoint not found');
    await this.prisma.webhookEndpoint.delete({ where: { id } });
    return { id, deleted: true };
  }

  /** Fan a platform event out to every subscribed active endpoint; enqueue a delivery per endpoint. */
  async emit(organizationId: string, eventType: string, payload: unknown) {
    const endpoints = await this.prisma.webhookEndpoint.findMany({
      where: { organizationId, active: true },
    });
    const targets = endpoints.filter((e) => e.events.length === 0 || e.events.includes(eventType));

    for (const ep of targets) {
      const delivery = await this.prisma.webhookDelivery.create({
        data: {
          endpointId: ep.id,
          organizationId,
          eventType,
          payload: payload as Prisma.InputJsonValue,
          status: 'PENDING',
        },
      });
      await this.queue.add(
        'deliver',
        { deliveryId: delivery.id },
        {
          attempts: this.maxAttempts,
          backoff: { type: 'fixed', delay: this.backoffMs },
          removeOnComplete: true,
          removeOnFail: true,
        },
      );
    }
    return { eventType, queued: targets.length };
  }

  getDelivery(organizationId: string, id: string) {
    return this.prisma.webhookDelivery.findFirst({ where: { id, organizationId } });
  }

  listDeliveries(organizationId: string, limit = 50) {
    return this.prisma.webhookDelivery.findMany({
      where: { organizationId },
      orderBy: { createdAt: 'desc' },
      take: Math.min(limit, 200),
    });
  }

  get maxDeliveryAttempts() {
    return this.maxAttempts;
  }
}
