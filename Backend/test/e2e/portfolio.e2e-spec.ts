import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import {
  startAnvil,
  deployMockERC20,
  mintERC20,
  ANVIL_ACCOUNT0_ADDR,
  AnvilInstance,
} from '../anvil';
import { truncateAuth } from '../db-utils';

// Real Anvil + real MockERC20: portfolio holdings read from an actual on-chain balanceOf.
describe('Portfolio (e2e, real Anvil balances)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;
  let token: string;
  const wallet = ANVIL_ACCOUNT0_ADDR;

  beforeAll(async () => {
    anvil = await startAnvil(8549);
    token = deployMockERC20(anvil.rpcUrl, 'TIN');
    mintERC20(anvil.rpcUrl, token, wallet, 1234n);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = '{}';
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
      .send({ email: 'pf@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'pf' });
    apiKey = keyRes.body.key;
  }, 90000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
  });

  it('tracks a token and reports the on-chain balance as a holding', async () => {
    await request(app.getHttpServer())
      .post('/v1/portfolio/assets')
      .set('x-api-key', apiKey)
      .send({ address: token, symbol: 'TIN' })
      .expect(201);

    const res = await request(app.getHttpServer())
      .get(`/v1/portfolio/${wallet}`)
      .set('x-api-key', apiKey)
      .expect(200);
    expect(res.body).toHaveLength(1);
    expect(res.body[0]).toMatchObject({ kind: 'TOKEN', symbol: 'TIN', balance: '1234' });
  });

  it('snapshots holdings and returns history', async () => {
    await request(app.getHttpServer())
      .post(`/v1/portfolio/${wallet}/snapshot`)
      .set('x-api-key', apiKey)
      .expect(201);
    const hist = await request(app.getHttpServer())
      .get(`/v1/portfolio/${wallet}/history`)
      .set('x-api-key', apiKey)
      .expect(200);
    expect(hist.body.length).toBeGreaterThanOrEqual(1);
    expect(hist.body[0].holdings[0].balance).toBe('1234');
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer()).get(`/v1/portfolio/${wallet}`).expect(401);
  });
});
