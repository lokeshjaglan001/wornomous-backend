import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import {
  startAnvil,
  deployStage1,
  deployMockAdapter,
  deployMockERC20,
  registerAdapter,
  mintERC20,
  ANVIL_ACCOUNT0_PK,
  ANVIL_ACCOUNT0_ADDR,
  AnvilInstance,
} from '../anvil';
import { truncateAuth } from '../db-utils';

const PID = '0x' + '00'.repeat(31) + '01';

// Real Anvil, real RouterContract + MockAdapter + two MockERC20s. A full swap: approve -> executeSwap
// -> receipt, tokenOut credited at the 2:1 mock rate.
describe('Execution (e2e, real on-chain swap)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;
  let tokenIn: string;
  let tokenOut: string;

  beforeAll(async () => {
    anvil = await startAnvil(8548);
    const addresses = deployStage1(anvil.rpcUrl);
    const mock = deployMockAdapter(anvil.rpcUrl, 2n * 10n ** 18n);
    tokenIn = deployMockERC20(anvil.rpcUrl, 'TIN');
    tokenOut = deployMockERC20(anvil.rpcUrl, 'TOUT');
    registerAdapter(anvil.rpcUrl, addresses.Registry, PID, mock);
    mintERC20(anvil.rpcUrl, tokenIn, ANVIL_ACCOUNT0_ADDR, 10n ** 24n);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify(addresses);
    process.env.BACKEND_PRIVATE_KEY = ANVIL_ACCOUNT0_PK;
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
      .send({ email: 'exec@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'exec' });
    apiKey = keyRes.body.key;
  }, 120000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
    delete process.env.BACKEND_PRIVATE_KEY;
  });

  it('executes a swap on-chain and confirms it', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/execution/swap')
      .set('x-api-key', apiKey)
      .send({ tokenIn, tokenOut, amountIn: '1000' })
      .expect(201);
    expect(res.body.status).toBe('CONFIRMED');
    expect(res.body.txHash).toMatch(/^0x/);
    expect(res.body.estimatedOut).toBe('2000');

    const got = await request(app.getHttpServer())
      .get(`/v1/execution/${res.body.id}`)
      .set('x-api-key', apiKey)
      .expect(200);
    expect(got.body.status).toBe('CONFIRMED');
  });

  it('surfaces a deliberate failure (impossible minAmountOut) as FAILED, not a 500', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/execution/swap')
      .set('x-api-key', apiKey)
      .send({ tokenIn, tokenOut, amountIn: '1000', minAmountOut: '999999999999999999999999' })
      .expect(201);
    expect(res.body.status).toBe('FAILED');
    expect(res.body.failureReason).toBeTruthy();
  });

  it('rejects an invalid body (validation 400)', async () => {
    await request(app.getHttpServer())
      .post('/v1/execution/swap')
      .set('x-api-key', apiKey)
      .send({ tokenIn: 'nope', tokenOut, amountIn: 'x' })
      .expect(400);
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer())
      .post('/v1/execution/swap')
      .send({ tokenIn, tokenOut, amountIn: '1000' })
      .expect(401);
  });
});
