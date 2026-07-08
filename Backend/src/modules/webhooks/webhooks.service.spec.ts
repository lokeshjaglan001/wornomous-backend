import { NotFoundException } from '@nestjs/common';
import { WebhooksService } from './webhooks.service';

function prismaMock() {
  return {
    webhookEndpoint: {
      create: jest.fn((a: any) => Promise.resolve({ id: 'ep1', ...a.data })),
      findMany: jest.fn(),
      findUnique: jest.fn(),
      delete: jest.fn(),
    },
    webhookDelivery: {
      create: jest.fn((a: any) => Promise.resolve({ id: 'd1', ...a.data })),
      findFirst: jest.fn(),
      findMany: jest.fn().mockResolvedValue([]),
    },
  } as any;
}

const queue = () => ({ add: jest.fn().mockResolvedValue({}) });
const config = { get: (k: string, d: string) => d } as any;

describe('WebhooksService', () => {
  it('generates a secret when none is supplied', async () => {
    const prisma = prismaMock();
    const svc = new WebhooksService(prisma, queue() as any, config);
    const ep = await svc.createEndpoint('org1', { url: 'https://x.test' });
    expect(prisma.webhookEndpoint.create.mock.calls[0][0].data.secret).toHaveLength(48);
    expect(ep.id).toBe('ep1');
  });

  describe('emit', () => {
    it('fans out only to subscribed active endpoints and enqueues a delivery each', async () => {
      const prisma = prismaMock();
      prisma.webhookEndpoint.findMany.mockResolvedValue([
        { id: 'a', organizationId: 'org1', events: ['execution.completed'], secret: 's', url: 'u' },
        { id: 'b', organizationId: 'org1', events: ['market.resolved'], secret: 's', url: 'u' }, // not subscribed
        { id: 'c', organizationId: 'org1', events: [], secret: 's', url: 'u' }, // subscribes to all
      ]);
      const q = queue();
      const svc = new WebhooksService(prisma, q as any, config);
      const res = await svc.emit('org1', 'execution.completed', { ok: true });
      expect(res.queued).toBe(2); // a + c
      expect(q.add).toHaveBeenCalledTimes(2);
      expect(prisma.webhookDelivery.create).toHaveBeenCalledTimes(2);
      // retry/backoff config passed
      expect(q.add.mock.calls[0][2]).toMatchObject({ attempts: 5, backoff: { type: 'fixed', delay: 1000 } });
    });

    it('queues nothing when no endpoint matches', async () => {
      const prisma = prismaMock();
      prisma.webhookEndpoint.findMany.mockResolvedValue([]);
      const q = queue();
      const svc = new WebhooksService(prisma, q as any, config);
      const res = await svc.emit('org1', 'x', {});
      expect(res.queued).toBe(0);
      expect(q.add).not.toHaveBeenCalled();
    });
  });

  describe('deleteEndpoint', () => {
    it('deletes an owned endpoint', async () => {
      const prisma = prismaMock();
      prisma.webhookEndpoint.findUnique.mockResolvedValue({ id: 'ep1', organizationId: 'org1' });
      const svc = new WebhooksService(prisma, queue() as any, config);
      expect(await svc.deleteEndpoint('org1', 'ep1')).toEqual({ id: 'ep1', deleted: true });
    });

    it('404s another org', async () => {
      const prisma = prismaMock();
      prisma.webhookEndpoint.findUnique.mockResolvedValue({ id: 'ep1', organizationId: 'other' });
      const svc = new WebhooksService(prisma, queue() as any, config);
      await expect(svc.deleteEndpoint('org1', 'ep1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });

  it('lists endpoints and a single delivery for the org', async () => {
    const prisma = prismaMock();
    prisma.webhookEndpoint.findMany.mockResolvedValue([{ id: 'ep1' }]);
    prisma.webhookDelivery.findFirst.mockResolvedValue({ id: 'd1' });
    const svc = new WebhooksService(prisma, queue() as any, config);
    expect(await svc.listEndpoints('org1')).toEqual([{ id: 'ep1' }]);
    expect(await svc.getDelivery('org1', 'd1')).toEqual({ id: 'd1' });
    expect(svc.maxDeliveryAttempts).toBe(5);
  });

  it('caps deliveries listing at 200', async () => {
    const prisma = prismaMock();
    const svc = new WebhooksService(prisma, queue() as any, config);
    await svc.listDeliveries('org1', 1000);
    expect(prisma.webhookDelivery.findMany.mock.calls[0][0].take).toBe(200);
  });
});
