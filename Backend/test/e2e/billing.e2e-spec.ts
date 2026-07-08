import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { truncateAuth } from '../db-utils';

// No chain needed — pure HTTP + DB metering and quota enforcement.
describe('Billing (e2e, metering + quota)', () => {
  let app: INestApplication;
  let prisma: PrismaService;
  let apiKey: string;

  beforeAll(async () => {
    process.env.BILLING_QUOTA_FREE = '4';
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    await prisma.$executeRawUnsafe('TRUNCATE TABLE "UsageCounter" RESTART IDENTITY CASCADE');

    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'bill@acme.com', password: 'password1', orgName: 'Acme' });
    // JWT (not api-key) → not metered
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'bill' });
    apiKey = keyRes.body.key;
  }, 30000);

  afterAll(async () => {
    await app?.close();
    delete process.env.BILLING_QUOTA_FREE;
  });

  const call = (path: string) => request(app.getHttpServer()).get(path).set('x-api-key', apiKey);

  it('meters each authenticated call and reflects it in usage', async () => {
    await call('/v1/auth/whoami').expect(200); // metered -> 1
    await call('/v1/auth/whoami').expect(200); // -> 2
    await call('/v1/auth/whoami').expect(200); // -> 3

    const usage = await call('/v1/billing/usage').expect(200); // -> 4 (this call metered before handler)
    expect(usage.body).toMatchObject({ tier: 'FREE', quota: 4, apiCalls: 4, remaining: 0 });
  });

  it('returns 429 once the tier quota is exceeded', async () => {
    await call('/v1/auth/whoami').expect(429);
  });

  it('rejects billing usage without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/billing/usage').expect(401);
  });
});
