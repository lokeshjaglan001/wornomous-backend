import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { RoutingService } from 'src/modules/routing/routing.service';
import { startAnvil, deployStage1, deployMockAdapter, registerAdapter, AnvilInstance } from '../anvil';
import { truncateAuth } from '../db-utils';

const PID = '0x' + '00'.repeat(31) + '01';
const TOKEN_IN = '0x' + '33'.repeat(20);
const TOKEN_OUT = '0x' + '44'.repeat(20);

// Real Anvil: real Registry + real MockAdapter bytecode (IProtocolAdapter). Verifies routing reads
// the on-chain adapter set and calls getQuote/getRiskScore against actual deployed code.
describe('Routing (e2e, real Anvil + Registry + MockAdapter)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;

  beforeAll(async () => {
    anvil = await startAnvil(8547);
    const addresses = deployStage1(anvil.rpcUrl);
    const mock = deployMockAdapter(anvil.rpcUrl, 2n * 10n ** 18n); // 2:1 rate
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
      .send({ email: 'route@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'route' });
    apiKey = keyRes.body.key;
  }, 90000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
  });

  it('reads the registered adapter as a candidate', async () => {
    const svc = app.get(RoutingService);
    const candidates = await svc.candidates();
    expect(candidates).toHaveLength(1);
    expect(candidates[0].protocolId.toLowerCase()).toBe(PID);
  });

  it('quotes a swap through the real adapter (2:1 rate)', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/routing/quote')
      .set('x-api-key', apiKey)
      .send({ tokenIn: TOKEN_IN, tokenOut: TOKEN_OUT, amountIn: '1000' })
      .expect(201);
    expect(res.body.best).not.toBeNull();
    expect(res.body.best.estimatedOut).toBe('2000'); // 1000 * 2
    expect(res.body.best.available).toBe(true);
  });

  it('lists the protocol scored', async () => {
    const res = await request(app.getHttpServer())
      .get('/v1/routing/protocols')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body).toHaveLength(1);
    expect(res.body[0].reliability).toBe(0.5); // no history yet
  });

  it('rejects quote without an API key', async () => {
    await request(app.getHttpServer())
      .post('/v1/routing/quote')
      .send({ tokenIn: TOKEN_IN, tokenOut: TOKEN_OUT, amountIn: '1000' })
      .expect(401);
  });
});
