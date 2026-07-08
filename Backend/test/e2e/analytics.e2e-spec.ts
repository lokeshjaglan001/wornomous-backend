import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import {
  startAnvil,
  deployStage1,
  deployMockERC20,
  deployPriceFeed,
  deployAggregator,
  setPriceFeed,
  AnvilInstance,
} from '../anvil';
import { truncateAuth } from '../db-utils';

// Real Anvil: valuation from a real ChainlinkPriceFeed + MockAggregatorV3 ($2000, 8-dec feed).
describe('Analytics (e2e, real Anvil valuation)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;
  let token: string;

  beforeAll(async () => {
    anvil = await startAnvil(8551);
    const addresses = deployStage1(anvil.rpcUrl);
    token = deployMockERC20(anvil.rpcUrl, 'TIN');
    const agg = deployAggregator(anvil.rpcUrl, 8, 2000n * 10n ** 8n); // $2000
    const priceFeed = deployPriceFeed(anvil.rpcUrl, addresses.AccessControlContract);
    setPriceFeed(anvil.rpcUrl, priceFeed, token, agg);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify({ ...addresses, ChainlinkPriceFeed: priceFeed });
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
      .send({ email: 'an@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'an' });
    apiKey = keyRes.body.key;
  }, 90000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
  });

  it('values token amounts using the real price feed ($2000 normalised to 18 dec)', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/analytics/value')
      .set('x-api-key', apiKey)
      .send({ holdings: [{ asset: token, amount: '3' }] })
      .expect(201);
    // price normalised: 2000 * 1e18; value = 3 * 2000e18 / 1e18 = 6000
    expect(res.body.total).toBe('6000');
    expect(res.body.breakdown[0].price).toBe((2000n * 10n ** 18n).toString());
  });

  it('reports zero volume for a fresh org', async () => {
    const res = await request(app.getHttpServer())
      .get('/v1/analytics/volume')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body).toMatchObject({ totalExecutions: 0, confirmed: 0, failed: 0 });
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/analytics/volume').expect(401);
  });
});
