import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { IndexingService } from 'src/modules/indexing/indexing.service';
import { startAnvil, deployStage1, AnvilInstance } from '../anvil';
import { truncateAuth, truncateIndexing } from '../db-utils';

// Real Anvil + real Stage 1 contract bytecode (deployed via the repo's own forge script).
// Verifies the indexer decodes actual on-chain events, not a hand-written mock of them.
describe('Indexing (e2e, real Anvil + Stage 1 bytecode)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let prisma: PrismaService;
  let apiKey: string;

  beforeAll(async () => {
    anvil = await startAnvil(8546);
    const addresses = deployStage1(anvil.rpcUrl);

    // Point the app at this Anvil deployment before the DI container builds ChainService.
    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify(addresses);
    process.env.INDEXER_ENABLED = 'false'; // drive syncOnce() explicitly

    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    await truncateIndexing(prisma);

    // Obtain an API key for the guarded endpoints.
    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'idx@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'idx' });
    apiKey = keyRes.body.key;
  }, 90000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
  });

  it('indexes real deploy events and decodes AccessControl RoleGranted', async () => {
    const svc = app.get(IndexingService);
    const res = await svc.syncOnce();
    expect(res.indexed).toBeGreaterThan(0);

    // ACL.initialize grants DEFAULT_ADMIN_ROLE + ADMIN_ROLE -> real RoleGranted events.
    const granted = await svc.getEvents({
      contractName: 'AccessControlContract',
      eventName: 'RoleGranted',
    });
    expect(granted.length).toBeGreaterThanOrEqual(2);
    expect(typeof granted[0].blockNumber).toBe('string'); // BigInt serialized
  });

  it('is idempotent — re-syncing the same range writes nothing new', async () => {
    const svc = app.get(IndexingService);
    const res = await svc.syncOnce();
    expect(res.indexed).toBe(0);
  });

  it('serves indexed events over HTTP with an API key', async () => {
    const res = await request(app.getHttpServer())
      .get('/v1/indexing/events')
      .query({ contractName: 'AccessControlContract', eventName: 'RoleGranted' })
      .set('x-api-key', apiKey)
      .expect(200);
    expect(Array.isArray(res.body)).toBe(true);
    expect(res.body.length).toBeGreaterThanOrEqual(2);

    const status = await request(app.getHttpServer())
      .get('/v1/indexing/status')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(status.body.lastBlock).not.toBeNull();
    expect(status.body.totalEvents).toBeGreaterThan(0);
  });

  it('rejects the events endpoint without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/indexing/events').expect(401);
  });
});
