import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';

// No chain, no Redis — pure HTTP metrics scrape.
describe('Monitoring (e2e, Prometheus /metrics)', () => {
  let app: INestApplication;

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();
  }, 30000);

  afterAll(async () => {
    await app?.close();
  });

  it('exposes metrics in Prometheus text format', async () => {
    const res = await request(app.getHttpServer()).get('/v1/metrics').expect(200);
    expect(res.headers['content-type']).toContain('text/plain');
    expect(res.text).toContain('process_cpu_user_seconds_total');
  });

  it('counts an authenticated-less request against the matched route label', async () => {
    // 401 on a guarded route still flows through the interceptor and is counted.
    await request(app.getHttpServer()).get('/v1/ai/strategy').expect(401);
    const res = await request(app.getHttpServer()).get('/v1/metrics').expect(200);
    expect(res.text).toMatch(/http_requests_total\{method="GET",route="\/v1\/ai\/strategy",status="401"\}/);
  });
});
