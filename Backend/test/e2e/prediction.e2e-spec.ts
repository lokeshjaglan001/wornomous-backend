import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import {
  startAnvil,
  deployFullSystem,
  deployMockERC20,
  mintERC20,
  forgeCreate,
  increaseTime,
  ANVIL_ACCOUNT0_PK,
  ANVIL_ACCOUNT0_ADDR,
  AnvilInstance,
} from '../anvil';
import { truncateAuth } from '../db-utils';

// Real Anvil, FULL WORNOMOUS stack (Stage 1+2+3 via DeployFullSystem). Exercises the entire prediction
// lifecycle against actual bytecode: createMarket -> buy -> resolve (oracle) -> settle -> claim.
describe('Prediction (e2e, real full-system LMSR market)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let apiKey: string;
  let collateral: string;

  beforeAll(async () => {
    anvil = await startAnvil(8552);
    const addresses = deployFullSystem(anvil.rpcUrl);
    const oracleProvider = forgeCreate(anvil.rpcUrl, 'test/mocks/MockOracleProvider.sol:MockOracleProvider', [
      addresses.OracleAdapterContract,
    ]);
    collateral = deployMockERC20(anvil.rpcUrl, 'USDC');
    mintERC20(anvil.rpcUrl, collateral, ANVIL_ACCOUNT0_ADDR, 10n ** 30n);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify(addresses);
    process.env.BACKEND_PRIVATE_KEY = ANVIL_ACCOUNT0_PK;
    process.env.INDEXER_ENABLED = 'false';
    process.env.__ORACLE_PROVIDER = oracleProvider;

    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    const prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'pm@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'pm' });
    apiKey = keyRes.body.key;
  }, 180000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
    delete process.env.BACKEND_PRIVATE_KEY;
    delete process.env.__ORACLE_PROVIDER;
  });

  let marketId: string;

  it('creates a binary LMSR market on-chain', async () => {
    const res = await request(app.getHttpServer())
      .post('/v1/prediction/markets')
      .set('x-api-key', apiKey)
      .send({
        numOutcomes: 2,
        liquidityParam: '10000000000000000000',
        tradingDeadlineSec: 60,
        resolutionTimeoutSec: 7200,
        collateralToken: collateral,
        oracleProvider: process.env.__ORACLE_PROVIDER,
      })
      .expect(201);
    expect(res.body.status).toBe('OPEN');
    expect(res.body.txHash).toMatch(/^0x/);
    marketId = res.body.marketId;
  });

  it('buys outcome-0 shares and moves the price', async () => {
    const before = await request(app.getHttpServer())
      .get(`/v1/prediction/markets/${marketId}`)
      .set('x-api-key', apiKey)
      .expect(200);

    await request(app.getHttpServer())
      .post(`/v1/prediction/markets/${marketId}/buy`)
      .set('x-api-key', apiKey)
      .send({ outcome: 0, amount: '5000000000000000000' })
      .expect(201);

    const after = await request(app.getHttpServer())
      .get(`/v1/prediction/markets/${marketId}`)
      .set('x-api-key', apiKey)
      .expect(200);
    expect(BigInt(after.body.onchain.prices[0])).toBeGreaterThan(BigInt(before.body.onchain.prices[0]));
  });

  it('resolves the market to outcome 0 via the oracle', async () => {
    // Resolution is only allowed after the trading deadline — advance chain time past it.
    increaseTime(anvil.rpcUrl, 120);
    const res = await request(app.getHttpServer())
      .post(`/v1/prediction/markets/${marketId}/resolve`)
      .set('x-api-key', apiKey)
      .send({ winningOutcome: 0 })
      .expect(201);
    expect(res.body.status).toBe('RESOLVED');
    expect(res.body.winningOutcome).toBe(0);
  });

  it('lets the winner claim a settled payout', async () => {
    const claimable = await request(app.getHttpServer())
      .get(`/v1/prediction/markets/${marketId}/claimable/${ANVIL_ACCOUNT0_ADDR}`)
      .set('x-api-key', apiKey)
      .expect(200);
    expect(BigInt(claimable.body.claimable)).toBeGreaterThan(0n);

    const claim = await request(app.getHttpServer())
      .post(`/v1/prediction/markets/${marketId}/claim`)
      .set('x-api-key', apiKey)
      .expect(201);
    expect(claim.body.txHash).toMatch(/^0x/);
  });

  it('rejects without an API key', async () => {
    await request(app.getHttpServer()).get('/v1/prediction/markets').expect(401);
  });
});
