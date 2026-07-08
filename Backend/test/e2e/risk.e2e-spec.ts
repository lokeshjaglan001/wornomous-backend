import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import {
  startAnvil,
  deployStage1,
  deployMockAdapter,
  registerAdapter,
  setAdapterRiskScore,
  AnvilInstance,
} from '../anvil';
import { truncateAuth } from '../db-utils';

const PID = '0x' + '00'.repeat(31) + '01';

// Real Anvil: protocol risk read from a real adapter's on-chain getRiskScore(). Concentration is
// pure math over supplied values. (Liquidation checks need Stage 3 keeper — covered in unit +
// exercised in the full-system workflow where DeployFullSystem runs.)
describe('Risk (e2e, real Anvil protocol risk)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;

  beforeAll(async () => {
    anvil = await startAnvil(8550);
    const addresses = deployStage1(anvil.rpcUrl);
    const mock = deployMockAdapter(anvil.rpcUrl, 10n ** 18n);
    setAdapterRiskScore(anvil.rpcUrl, mock, 90n);
    registerAdapter(anvil.rpcUrl, addresses.Registry, PID, mock);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify(addresses);
    process.env.INDEXER_ENABLED = 'false';

    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    const prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'risk@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'risk' });
    apiKey = keyRes.body.key;
  }, 90000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
  });

  it('sets and reads a risk profile', async () => {
    await request(app.getHttpServer())
      .put('/v1/risk/profile')
      .set('x-api-key', apiKey)
      .send({ maxProtocolRiskScore: 50 })
      .expect(200);
    const res = await request(app.getHttpServer())
      .get('/v1/risk/profile')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body.maxProtocolRiskScore).toBe(50);
  });

  it('flags a high-risk protocol from its real on-chain risk score and alerts', async () => {
    const res = await request(app.getHttpServer())
      .get('/v1/risk/protocols')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body.protocols[0].riskScore).toBe(90);
    expect(res.body.breaches).toHaveLength(1);

    const alerts = await request(app.getHttpServer())
      .get('/v1/risk/alerts')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(alerts.body.some((a: any) => a.type === 'PROTOCOL')).toBe(true);
  });

  it('detects concentration breach', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/risk/concentration')
      .set('x-api-key', apiKey)
      .send({ holdings: [{ asset: 'A', value: '9000' }, { asset: 'B', value: '1000' }] })
      .expect(201);
    expect(res.body.breach).toBe(true);
    expect(res.body.maxWeightBps).toBe(9000);
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/risk/protocols').expect(401);
  });
});
