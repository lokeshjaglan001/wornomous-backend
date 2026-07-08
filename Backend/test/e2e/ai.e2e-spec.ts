import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { truncateAuth } from '../db-utils';

// No chain, no LLM key → HeuristicIntentParser drives the whole strategy path offline.
describe('AI Orchestration (e2e, offline heuristic parser)', () => {
  let app: INestApplication;
  let prisma: PrismaService;
  let apiKey: string;

  beforeAll(async () => {
    delete process.env.ANTHROPIC_API_KEY; // force the offline parser
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    await prisma.$executeRawUnsafe('TRUNCATE TABLE "AiStrategy" RESTART IDENTITY CASCADE');

    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'ai@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'ai' });
    apiKey = keyRes.body.key;
  }, 30000);

  afterAll(async () => {
    await app?.close();
  });

  const post = (path: string, body: unknown) =>
    request(app.getHttpServer()).post(path).set('x-api-key', apiKey).send(body);

  it('parses an NL intent into an APPROVED strategy (default risk profile, diversified)', async () => {
    const res = await post('/v1/ai/strategy', {
      intent: 'Invest 50% ETH and 50% USDC, conservative, long term',
    }).expect(201);
    expect(res.body).toMatchObject({ status: 'APPROVED', action: 'invest', riskTolerance: 'low' });
  });

  it('rejects an over-concentrated strategy against the risk profile', async () => {
    const res = await post('/v1/ai/strategy', {
      intent: 'Put 100% WBTC, aggressive',
    }).expect(201);
    expect(res.body.status).toBe('REJECTED');
    expect(res.body.reason).toMatch(/exceeds risk profile/);
  });

  it('400s a malformed intent (allocations do not sum to 100%)', async () => {
    // "30% ETH and 30% USDC" sums to 6000 bps → guardrail.
    await post('/v1/ai/strategy', { intent: 'swap 30% ETH and 30% USDC' }).expect(400);
  });

  it('lists strategies for the org', async () => {
    const res = await request(app.getHttpServer())
      .get('/v1/ai/strategy')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body.length).toBeGreaterThanOrEqual(2);
  });

  it('rejects strategy creation without an API key', async () => {
    await request(app.getHttpServer()).post('/v1/ai/strategy').send({ intent: 'x y z' }).expect(401);
  });
});
