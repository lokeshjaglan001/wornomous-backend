import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import * as http from 'http';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { IndexingService } from 'src/modules/indexing/indexing.service';
import {
  startAnvil,
  deployFullSystem,
  deployMockAdapter,
  deployMockERC20,
  deployPriceFeed,
  deployAggregator,
  setPriceFeed,
  registerAdapter,
  mintERC20,
  forgeCreate,
  increaseTime,
  ANVIL_ACCOUNT0_PK,
  ANVIL_ACCOUNT0_ADDR,
  AnvilInstance,
} from '../anvil';
import { truncateAuth, truncateIndexing } from '../db-utils';

const PID = '0x' + '00'.repeat(31) + '07';
const WALLET = ANVIL_ACCOUNT0_ADDR;

// Local HTTP receiver for the webhook fan-out.
function receiver() {
  const captured: Array<{ event?: string; body: string }> = [];
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      captured.push({ event: req.headers['x-WORNOMOUS-event'] as string, body });
      res.writeHead(200);
      res.end();
    });
  });
  return { server, captured };
}

const wait = async (fn: () => Promise<boolean>, ms = 10000) => {
  const start = Date.now();
  while (Date.now() - start < ms) {
    if (await fn()) return true;
    await new Promise((r) => setTimeout(r, 100));
  }
  return false;
};

/**
 * FULL-SYSTEM WORKFLOW (Section 4). Real Anvil + full Stage1+2+3 stack, real Redis/BullMQ, all 12
 * modules booted together. Every step goes through the HTTP API exactly as an external developer
 * would — no internal function calls. Exercises the cross-module seams (shared DB, queue delivery,
 * auth propagation, event indexing) that unit/module tests can't reach.
 */
describe('Full-system workflow (e2e, all modules, real chain + queue)', () => {
  let anvil: AnvilInstance;
  let app: INestApplication;
  let prisma: PrismaService;
  let apiKey: string;
  let tokenIn: string;
  let tokenOut: string;
  let collateral: string;
  const hook = receiver();
  let hookPort: number;

  beforeAll(async () => {
    process.env.BILLING_QUOTA_FREE = '100000';
    process.env.WEBHOOK_MAX_ATTEMPTS = '3';
    process.env.WEBHOOK_BACKOFF_MS = '100';

    anvil = await startAnvil(8554);
    const addresses = deployFullSystem(anvil.rpcUrl);

    // Swap venue: a mock adapter at a 2:1 rate, registered in the on-chain Registry.
    const adapter = deployMockAdapter(anvil.rpcUrl, 2n * 10n ** 18n);
    tokenIn = deployMockERC20(anvil.rpcUrl, 'USDC');
    tokenOut = deployMockERC20(anvil.rpcUrl, 'WETH');
    registerAdapter(anvil.rpcUrl, addresses.Registry, PID, adapter);
    mintERC20(anvil.rpcUrl, tokenIn, WALLET, 10n ** 24n);

    // Price feeds so Analytics can value holdings ($1 each, 8-decimal aggregator).
    const feed = deployPriceFeed(anvil.rpcUrl, addresses.AccessControlContract);
    const agg = deployAggregator(anvil.rpcUrl, 8, 10n ** 8n);
    setPriceFeed(anvil.rpcUrl, feed, tokenIn, agg);
    setPriceFeed(anvil.rpcUrl, feed, tokenOut, agg);
    addresses.ChainlinkPriceFeed = feed; // override with our configured feed

    // Prediction market plumbing.
    const oracleProvider = forgeCreate(anvil.rpcUrl, 'test/mocks/MockOracleProvider.sol:MockOracleProvider', [
      addresses.OracleAdapterContract,
    ]);
    collateral = deployMockERC20(anvil.rpcUrl, 'PMUSD');
    mintERC20(anvil.rpcUrl, collateral, WALLET, 10n ** 30n);

    process.env.RPC_URL_ETHEREUM = anvil.rpcUrl;
    process.env.CHAIN_ID = '31337';
    process.env.WORNOMOUS_ADDRESSES_JSON = JSON.stringify(addresses);
    process.env.BACKEND_PRIVATE_KEY = ANVIL_ACCOUNT0_PK;
    process.env.INDEXER_ENABLED = 'false'; // drive syncOnce() explicitly
    process.env.__ORACLE_PROVIDER = oracleProvider;

    await new Promise<void>((r) => hook.server.listen(0, r));
    hookPort = (hook.server.address() as any).port;

    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();

    prisma = app.get(PrismaService);
    await truncateAuth(prisma);
    await truncateIndexing(prisma);
    await prisma.$executeRawUnsafe(
      'TRUNCATE TABLE "Execution","TrackedAsset","PortfolioSnapshot","WebhookEndpoint","WebhookDelivery","AiStrategy","UsageCounter","PredictionMarket" RESTART IDENTITY CASCADE',
    );

    const reg = await request(app.getHttpServer())
      .post('/v1/auth/register')
      .send({ email: 'flow@acme.com', password: 'password1', orgName: 'Acme' });
    const keyRes = await request(app.getHttpServer())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${reg.body.token}`)
      .send({ organizationId: reg.body.organizationId, name: 'flow' });
    apiKey = keyRes.body.key;
  }, 240000);

  afterAll(async () => {
    await app?.close();
    anvil?.stop();
    hook.server.close();
    delete process.env.BACKEND_PRIVATE_KEY;
    delete process.env.__ORACLE_PROVIDER;
    delete process.env.BILLING_QUOTA_FREE;
    delete process.env.WEBHOOK_MAX_ATTEMPTS;
    delete process.env.WEBHOOK_BACKOFF_MS;
  });

  const api = () => request(app.getHttpServer());
  const auth = (r: request.Test) => r.set('x-api-key', apiKey);

  let swapTxHash: string;
  let swapId: string;
  let marketId: string;

  it('1. issued an API key through Auth Service', () => {
    expect(apiKey).toMatch(/^wor_/);
  });

  it('2. sets a permissive risk profile', async () => {
    await auth(api().put('/v1/risk/profile'))
      .send({ maxConcentrationBps: 10000, maxProtocolRiskScore: 100 })
      .expect(200);
  });

  it('3. registers a webhook endpoint + tracks the two swap tokens', async () => {
    await auth(api().post('/v1/webhooks/endpoints'))
      .send({ url: `http://127.0.0.1:${hookPort}/hook`, events: ['execution.completed'] })
      .expect(201);
    await auth(api().post('/v1/portfolio/assets')).send({ address: tokenIn, kind: 'TOKEN' }).expect(201);
    await auth(api().post('/v1/portfolio/assets')).send({ address: tokenOut, kind: 'TOKEN' }).expect(201);
  });

  it('4. executes a swap on-chain through Execution + Routing', async () => {
    const res = await auth(api().post('/v1/execution/swap'))
      .send({ tokenIn, tokenOut, amountIn: '1000' })
      .expect(201);
    expect(res.body.status).toBe('CONFIRMED');
    expect(res.body.estimatedOut).toBe('2000');
    swapTxHash = res.body.txHash;
    swapId = res.body.id;
  });

  it('5. Indexing Service picks up the resulting on-chain event', async () => {
    const idx = app.get(IndexingService);
    idx.resetAddressIndex();
    const synced = await idx.syncOnce();
    expect(synced.indexed).toBeGreaterThan(0);

    const events = await idx.getEvents({ contractName: 'RouterContract' });
    const found = events.some((e: any) => e.txHash.toLowerCase() === swapTxHash.toLowerCase());
    expect(found).toBe(true);
  });

  it('6. Portfolio Service reflects the new tokenOut position', async () => {
    const res = await auth(api().get(`/v1/portfolio/${WALLET}`)).expect(200);
    const out = res.body.find((h: any) => h.address.toLowerCase() === tokenOut.toLowerCase());
    expect(out).toBeDefined();
    expect(BigInt(out.balance)).toBe(2000n); // 1000 in @ 2:1
  });

  it('7. Analytics Service values holdings and computes a positive PnL after a second swap', async () => {
    // baseline snapshot, another swap, then a second snapshot → PnL reflects the position growth.
    await auth(api().post(`/v1/portfolio/${WALLET}/snapshot`)).expect(201);
    await auth(api().post('/v1/execution/swap')).send({ tokenIn, tokenOut, amountIn: '1000' }).expect(201);
    await auth(api().post(`/v1/portfolio/${WALLET}/snapshot`)).expect(201);

    const value = await auth(api().get(`/v1/analytics/portfolio/${WALLET}/value`)).expect(200);
    expect(BigInt(value.body.total)).toBeGreaterThan(0n);

    const pnl = await auth(api().get(`/v1/analytics/portfolio/${WALLET}/pnl`)).expect(200);
    expect(BigInt(pnl.body.pnl)).toBeGreaterThan(0n);
  });

  it('8. a webhook fired with the execution payload', async () => {
    const got = await wait(async () =>
      hook.captured.some((c) => c.event === 'execution.completed' && c.body.includes(swapId)),
    );
    expect(got).toBe(true);
    const delivered = await prisma.webhookDelivery.count({ where: { status: 'DELIVERED' } });
    expect(delivered).toBeGreaterThan(0);
  });

  it('9. AI Orchestration parses an intent, risk-validates, and hands off to Execution', async () => {
    const strat = await auth(api().post('/v1/ai/strategy'))
      .send({ intent: `Swap 1000 from ${tokenIn} to ${tokenOut}, moderate risk, long term hold` })
      .expect(201);
    expect(strat.body.status).toBe('APPROVED');
    expect(strat.body.action).toBe('swap');

    const exec = await auth(api().post(`/v1/ai/strategy/${strat.body.id}/execute`)).expect(201);
    expect(exec.body.strategy.status).toBe('EXECUTED');
    expect(exec.body.execution.status).toBe('CONFIRMED');
  });

  it('10. Prediction Engine: create → buy → resolve → claim through the API', async () => {
    const create = await auth(api().post('/v1/prediction/markets'))
      .send({
        numOutcomes: 2,
        liquidityParam: '10000000000000000000',
        tradingDeadlineSec: 60,
        resolutionTimeoutSec: 7200,
        collateralToken: collateral,
        oracleProvider: process.env.__ORACLE_PROVIDER,
      })
      .expect(201);
    marketId = create.body.marketId;

    await auth(api().post(`/v1/prediction/markets/${marketId}/buy`))
      .send({ outcome: 0, amount: '5000000000000000000' })
      .expect(201);

    increaseTime(anvil.rpcUrl, 120);
    const resolve = await auth(api().post(`/v1/prediction/markets/${marketId}/resolve`))
      .send({ winningOutcome: 0 })
      .expect(201);
    expect(resolve.body.status).toBe('RESOLVED');

    const claim = await auth(api().post(`/v1/prediction/markets/${marketId}/claim`)).expect(201);
    expect(claim.body.txHash).toMatch(/^0x/);
  });

  it('11. Billing Service metered every API call and execution', async () => {
    const usage = await auth(api().get('/v1/billing/usage')).expect(200);
    expect(usage.body.apiCalls).toBeGreaterThan(0);
    expect(usage.body.executions).toBeGreaterThan(0);
  });

  it('12. a deliberately invalid swap returns a clean 400, not a raw 500', async () => {
    const res = await auth(api().post('/v1/execution/swap'))
      .send({ tokenIn: 'not-an-address', tokenOut, amountIn: 'xyz' })
      .expect(400);
    expect(res.body.message).toBeDefined();
    expect(res.body.statusCode).toBe(400);
  });
});
