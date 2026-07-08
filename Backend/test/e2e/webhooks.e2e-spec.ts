import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import * as http from 'http';
import { createHmac } from 'crypto';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { truncateAuth } from '../db-utils';

interface Captured {
  body: string;
  signature?: string;
  event?: string;
}

function receiver(handler: (req: http.IncomingMessage, body: string) => number) {
  const captured: Captured[] = [];
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      captured.push({
        body,
        signature: req.headers['x-WORNOMOUS-signature'] as string,
        event: req.headers['x-WORNOMOUS-event'] as string,
      });
      res.writeHead(handler(req, body));
      res.end();
    });
  });
  return { server, captured };
}

const wait = async (fn: () => Promise<boolean>, ms = 8000) => {
  const start = Date.now();
  while (Date.now() - start < ms) {
    if (await fn()) return true;
    await new Promise((r) => setTimeout(r, 100));
  }
  return false;
};

// Real Redis + BullMQ worker + a live local HTTP receiver.
describe('Webhooks (e2e, real BullMQ delivery)', () => {
  let app: INestApplication;
  let prisma: PrismaService;
  let apiKey: string;
  const ok = receiver(() => 200);
  const bad = receiver(() => 500);
  let okPort: number;
  let badPort: number;

  beforeAll(async () => {
    process.env.WEBHOOK_MAX_ATTEMPTS = '3';
    process.env.WEBHOOK_BACKOFF_MS = '100';
    await new Promise<void>((r) => ok.server.listen(0, r));
    await new Promise<void>((r) => bad.server.listen(0, r));
    okPort = (ok.server.address() as any).port;
    badPort = (bad.server.address() as any).port;

    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    await prisma.$executeRawUnsafe('TRUNCATE TABLE "WebhookEndpoint" RESTART IDENTITY CASCADE');

    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'wh@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'wh' });
    apiKey = keyRes.body.key;
  }, 30000);

  afterAll(async () => {
    await app?.close();
    ok.server.close();
    bad.server.close();
    delete process.env.WEBHOOK_MAX_ATTEMPTS;
    delete process.env.WEBHOOK_BACKOFF_MS;
  });

  it('delivers an event with a valid HMAC signature', async () => {
    const ep = await request(app.getHttpServer())
      .post('/v1/webhooks/endpoints')
      .set('x-api-key', apiKey)
      .send({ url: `http://127.0.0.1:${okPort}/hook`, events: ['execution.completed'] })
      .expect(201);
    const secret = ep.body.secret;

    const emit = await request(app.getHttpServer())
      .post('/v1/webhooks/emit')
      .set('x-api-key', apiKey)
      .send({ eventType: 'execution.completed', payload: { id: 'x', amountOut: '42' } })
      .expect(201);
    expect(emit.body.queued).toBe(1);

    const got = await wait(async () => ok.captured.length > 0);
    expect(got).toBe(true);
    const req = ok.captured[0];
    expect(req.event).toBe('execution.completed');
    const expectedSig = 'sha256=' + createHmac('sha256', secret).update(req.body).digest('hex');
    expect(req.signature).toBe(expectedSig); // signature verifies against the returned secret

    const delivered = await wait(async () => {
      const rows = await prisma.webhookDelivery.findMany({ where: { status: 'DELIVERED' } });
      return rows.length > 0;
    });
    expect(delivered).toBe(true);
  });

  it('retries then marks FAILED after max attempts on a 5xx endpoint', async () => {
    const ep = await request(app.getHttpServer())
      .post('/v1/webhooks/endpoints')
      .set('x-api-key', apiKey)
      .send({ url: `http://127.0.0.1:${badPort}/hook`, events: ['market.resolved'] })
      .expect(201);

    await request(app.getHttpServer())
      .post('/v1/webhooks/emit')
      .set('x-api-key', apiKey)
      .send({ eventType: 'market.resolved', payload: { marketId: 'm1' } })
      .expect(201);

    const failed = await wait(async () => {
      const d = await prisma.webhookDelivery.findFirst({
        where: { endpointId: ep.body.id, status: 'FAILED' },
      });
      return !!d && d.attempts === 3;
    });
    expect(failed).toBe(true);
    expect(bad.captured.length).toBe(3); // 3 delivery attempts made
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/webhooks/endpoints').expect(401);
  });
});
